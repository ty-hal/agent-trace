import Foundation

enum ContinuationTarget: Codable, Equatable, Sendable {
    case t3Thread(id: String)
    case t3Webhook(url: String)
    case codexSession(id: String)

    var sessionID: String {
        switch self {
        case let .t3Thread(id), let .t3Webhook(id), let .codexSession(id): id
        }
    }

    var label: String {
        switch self {
        case .t3Thread: "T3 Code"
        case .t3Webhook: "T3 Webhook"
        case .codexSession: "Codex CLI"
        }
    }
}

enum ContinuationStatus: Codable, Equatable, Sendable {
    case pending
    case running
    case sent
    case failed(String)
    case cancelled
}

struct ScheduledContinuation: Identifiable, Codable, Equatable, Sendable {
    static let defaultPrompt = "Continue where we left off."
    static let defaultBufferSeconds: TimeInterval = 60

    let id: UUID
    let providerID: String
    let target: ContinuationTarget
    let sessionTitle: String
    var prompt: String
    var model: String?
    var thinkingLevel: String?
    var repeatOnReset: Bool = false
    var scheduledFor: Date
    var bufferSeconds: TimeInterval
    var status: ContinuationStatus
    let createdAt: Date
    var completedAt: Date?
    var lastSentAt: Date?
    var sentCount: Int = 0

    init(
        id: UUID = UUID(),
        providerID: String,
        target: ContinuationTarget,
        sessionTitle: String,
        prompt: String = Self.defaultPrompt,
        model: String? = nil,
        thinkingLevel: String? = nil,
        repeatOnReset: Bool = false,
        scheduledFor: Date,
        bufferSeconds: TimeInterval = Self.defaultBufferSeconds,
        status: ContinuationStatus = .pending,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        lastSentAt: Date? = nil,
        sentCount: Int = 0
    ) {
        self.id = id
        self.providerID = providerID
        self.target = target
        self.sessionTitle = sessionTitle
        self.prompt = prompt
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.repeatOnReset = repeatOnReset
        self.scheduledFor = scheduledFor
        self.bufferSeconds = bufferSeconds
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.lastSentAt = lastSentAt
        self.sentCount = sentCount
    }

    var fireAfter: Date {
        scheduledFor.addingTimeInterval(bufferSeconds)
    }
}

enum ContinuationPolicy {
    /// Returns true when a pending continuation is past its reset+buffer time
    /// and the provider reports it is no longer blocked.
    static func isReady(_ item: ScheduledContinuation, now: Date, usage: ProviderUsage?) -> Bool {
        guard item.status == .pending else { return false }
        guard now >= item.fireAfter else { return false }
        guard let usage else { return false }
        return !usage.isBlocked
    }
}

protocol ContinuationRunner: Sendable {
    func send(_ continuation: ScheduledContinuation) async throws
}

enum ContinuationRunnerError: LocalizedError {
    case executableNotFound(String)
    case commandFailed(String, exitCode: Int32, stderr: String)
    case mcpURLUnavailable(String)
    case mcpError(String)

    var errorDescription: String? {
        switch self {
        case let .executableNotFound(name):
            return "Could not find '\(name)' executable."
        case let .commandFailed(name, code, stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(name) exited with status \(code)." : "\(name) failed (\(code)): \(detail)"
        case let .mcpURLUnavailable(detail):
            return "T3 Code MCP URL unavailable: \(detail)"
        case let .mcpError(detail):
            return "T3 Code MCP error: \(detail)"
        }
    }
}

struct DefaultContinuationRunner: ContinuationRunner {
    private static let codexCandidates = [
        NSHomeDirectory() + "/.local/bin/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
    ]
    private static let t3Candidates = [
        NSHomeDirectory() + "/.local/bin/t3",
        "/opt/homebrew/bin/t3",
        "/usr/local/bin/t3",
    ]

    var t3Executable: @Sendable () -> String? = {
        Self.resolveExecutable(name: "t3", candidates: Self.t3Candidates)
    }
    var t3Token: @Sendable () -> String? = {
        UserDefaults.standard.string(forKey: AppSettings.t3MCPTokenKey)
    }

    func send(_ continuation: ScheduledContinuation) async throws {
        switch continuation.target {
        case let .codexSession(id):
            try await sendCodexQueue(threadID: id, message: continuation.prompt, model: continuation.model)
        case let .t3Thread(id):
            try await sendT3ThreadMessage(threadID: id, message: continuation.prompt)
        case let .t3Webhook(rawURL):
            try await sendT3Webhook(rawURL: rawURL, message: continuation.prompt)
        }
    }

    private func sendCodexQueue(threadID: String, message: String, model: String?) async throws {
        let executable = Self.resolveExecutable(name: "codex", candidates: Self.codexCandidates)
        guard let executable else {
            throw ContinuationRunnerError.executableNotFound("codex")
        }
        var args = ["queue", "--thread", threadID, "--message", message, "--resume"]
        if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            args.append(contentsOf: ["-c", "model=\(model)"])
        }
        _ = try await Self.runProcess(
            executablePath: executable,
            arguments: args,
            name: "codex"
        )
    }

    private func sendT3Webhook(rawURL: String, message: String) async throws {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ContinuationRunnerError.mcpURLUnavailable("Invalid webhook URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        request.httpBody = try JSONSerialization.data(withJSONObject: ["message": message])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ContinuationRunnerError.mcpError("Non-HTTP response from T3 webhook.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ContinuationRunnerError.mcpError("Webhook HTTP \(http.statusCode): \(body)")
        }
    }

    private func sendT3ThreadMessage(threadID: String, message: String) async throws {
        guard let executable = t3Executable() else {
            throw ContinuationRunnerError.executableNotFound("t3")
        }
        // Pick one transport before sending to avoid duplicating a turn on ambiguous failures.
        let token = t3Token()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if token.isEmpty {
            _ = try await Self.runProcess(
                executablePath: executable,
                arguments: ["thread", "send", threadID, "-"],
                name: "t3",
                input: message
            )
            return
        }
        let rawURL = try await Self.runProcess(
            executablePath: executable,
            arguments: ["mcp", "url"],
            name: "t3"
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: rawURL) else {
            throw ContinuationRunnerError.mcpURLUnavailable(rawURL.isEmpty ? "empty output" : rawURL)
        }

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": "t3_thread_send",
                "arguments": [
                    "threadId": threadID,
                    "message": message,
                    "mode": "auto",
                ],
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ContinuationRunnerError.mcpError("Non-HTTP response from T3 MCP server.")
        }
        if http.statusCode == 401 {
            throw ContinuationRunnerError.mcpError("T3 rejected the configured MCP token (HTTP 401).")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ContinuationRunnerError.mcpError("HTTP \(http.statusCode): \(body)")
        }
    }

    private static func resolveExecutable(name: String, candidates: [String]) -> String? {
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let path = String(dir) + "/" + name
                if fm.isExecutableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        name: String,
        input: String? = nil
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments

            let stdinPipe = input.map { _ in Pipe() }
            process.standardInput = stdinPipe
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { proc in
                let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: stdout)
                } else {
                    continuation.resume(throwing: ContinuationRunnerError.commandFailed(
                        name,
                        exitCode: proc.terminationStatus,
                        stderr: stderr
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            if let input, let writer = stdinPipe?.fileHandleForWriting {
                defer { writer.closeFile() }
                // A CLI that rejects the command can close stdin early. Report its exit error.
                try? writer.write(contentsOf: Data(input.utf8))
            }
        }
    }
}
