import Foundation

enum T3ThreadHandoff {
    private struct Runtime: Decodable {
        let origin: URL
    }

    private struct Ticket: Decodable {
        let ticket: String
    }

    struct Options: Decodable {
        struct Destination: Decodable {
            let environmentId: String
            let projectId: String?
            let projectSelectionRequired: Bool?
            let reason: String?
        }

        let options: [Destination]

        func destination(_ environment: String, matchingProject: String? = nil) throws -> Destination {
            guard let destination = options.first(where: { $0.environmentId == environment }) else {
                throw ScheduleCLI.invalid("The destination is not linked from this T3 environment.")
            }
            if destination.projectSelectionRequired == true, let matchingProject {
                return Destination(environmentId: environment, projectId: matchingProject,
                                   projectSelectionRequired: false, reason: nil)
            }
            if let reason = destination.reason { throw ScheduleCLI.invalid(reason) }
            guard destination.projectSelectionRequired != true else {
                throw ScheduleCLI.invalid("T3 could not identify a unique destination project.")
            }
            return destination
        }
    }

    private struct Move: Decodable {
        let state: String
        let environmentId: String
        let threadId: String?
        let lastError: String?
    }

    private struct Reply<Value: Decodable>: Decodable {
        struct Exit: Decodable {
            struct Cause: Decodable {
                struct Failure: Decodable {
                    let message: String?
                }

                let error: Failure?
            }

            let value: Value?
            let cause: [Cause]?
        }

        let requestId: String?
        let exit: Exit?
    }

    @MainActor
    static func move(provider: String, thread: String) async throws -> URL {
        let secondary = CodexAccountSelection.secondaryID
        guard provider == "codex" || provider == secondary else {
            throw ScheduleCLI.invalid("Select a Codex thread to move.")
        }
        let destination = provider == secondary ? "codex" : secondary
        guard let environment = T3CodeSessionSource.loadEnvironmentID(
            forDatabasePath: SharedCheckout.database(for: destination)
        ) else {
            throw ScheduleCLI.invalid("The destination T3 environment could not be identified.")
        }

        let runner = DefaultContinuationRunner()
        guard let executable = runner.t3Executable() else {
            throw ContinuationRunnerError.executableNotFound("t3")
        }
        _ = try CodexAccountSelection.secondaryT3Identity()
        try await runner.prepareSecondaryRuntime()
        let home = provider == secondary ? CodexAccountSelection.secondaryT3Home : CodexAccountSelection.primaryT3Home()
        let runtimeURL = home.appendingPathComponent("userdata/server-runtime.json")
        let runtime = try JSONDecoder().decode(Runtime.self, from: Data(contentsOf: runtimeURL))
        guard runtime.origin.scheme == "http", let host = runtime.origin.host,
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host), runtime.origin.port != nil,
              runtime.origin.user == nil, runtime.origin.password == nil else {
            throw ScheduleCLI.invalid("T3 handoff requires a loopback server.")
        }

        let token = try await DefaultContinuationRunner.runProcess(
            executablePath: executable,
            arguments: ["auth", "session", "issue", "--base-dir", home.path,
                        "--scope", "orchestration:read", "--scope", "orchestration:operate",
                        "--ttl", "5m", "--label", "Agent Trace handoff", "--token-only"],
            name: "t3"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: runtime.origin.appendingPathComponent("api/auth/websocket-ticket/rpc"))
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ScheduleCLI.invalid("T3 declined the handoff connection.")
        }
        let ticket = try JSONDecoder().decode(Ticket.self, from: data)
        var url = URLComponents(url: runtime.origin, resolvingAgainstBaseURL: false)
        url?.scheme = "ws"
        url?.path = "/ws"
        url?.queryItems = [URLQueryItem(name: "orchestrationProtocol", value: "2"),
                           URLQueryItem(name: "wsTicket", value: ticket.ticket)]
        guard let socketURL = url?.url else { throw ScheduleCLI.invalid("Invalid T3 connection URL.") }
        let socket = session.webSocketTask(with: socketURL)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        let options: Options = try await call("threadHandoff.options", payload: ["threadId": thread], on: socket)
        let sourceDB = SharedCheckout.database(for: provider)
        let destinationDB = SharedCheckout.database(for: destination)
        let workspace = T3CodeSessionSource.threadCheckout(dbPath: sourceDB, threadID: thread)
        let project = workspace.flatMap { workspace in
            try? RecoveryPreview.uniqueProject(
                path: SharedCheckout.canonical(workspace),
                projects: T3CodeSessionSource.fetchProjects(dbPath: destinationDB)
            )
        }
        let option = try options.destination(environment, matchingProject: project?.id)
        var payload = ["threadId": thread, "environmentId": environment]
        payload["projectId"] = option.projectId
        try ContinuationStore.shared.pauseSourceItemsForHandoff(provider: provider, thread: thread)
        let move: Move = try await call("threadHandoff.start", payload: payload, on: socket)
        return try destinationURL(move, environment: environment)
    }

    private static func destinationURL(_ move: Move, environment: String) throws -> URL {
        guard move.state == "departed", move.environmentId == environment, let thread = move.threadId else {
            throw ScheduleCLI.invalid(move.lastError ?? "T3 reports that the move is \(move.state). Check the source thread before retrying.")
        }
        return URL(string: "https://app.t3.codes")!.appendingPathComponent("threads")
            .appendingPathComponent(environment).appendingPathComponent(thread)
    }

    private static func call<Value: Decodable>(
        _ method: String, payload: [String: String], on socket: URLSessionWebSocketTask
    ) async throws -> Value {
        let id = String(UInt64.random(in: 1...UInt64.max))
        let data = try JSONSerialization.data(withJSONObject: [
            "_tag": "Request", "id": id, "tag": method, "payload": payload, "headers": []
        ])
        let timeout = Task {
            try await Task.sleep(for: .seconds(120))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { timeout.cancel() }
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        while true {
            let message = try await socket.receive()
            let bytes: Data
            switch message {
            case .data(let data): bytes = data
            case .string(let string): bytes = Data(string.utf8)
            @unknown default: throw ScheduleCLI.invalid("Unsupported T3 handoff response.")
            }
            let reply = try JSONDecoder().decode(Reply<Value>.self, from: bytes)
            guard reply.requestId == id, let exit = reply.exit else { continue }
            if let value = exit.value { return value }
            throw ScheduleCLI.invalid(exit.cause?.compactMap { $0.error?.message }.first ?? "T3 handoff failed.")
        }
    }
}
