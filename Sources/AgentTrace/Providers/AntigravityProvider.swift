import Foundation

struct AntigravityProvider: UsageProvider {
    let id = "antigravity"
    let displayName = "Antigravity"
    let logoResource = "antigravity"

    func fetchUsage() async throws -> ProviderUsage {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try Self.loadUsage() })
            }
        }
    }

    private static func loadUsage() throws -> ProviderUsage {
        let files = FileManager.default
        let executable = files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy")
        guard files.isExecutableFile(atPath: executable.path) else {
            throw ProviderError.message("Install the agy CLI in ~/.local/bin to see Antigravity quotas.")
        }

        let stdout = Pipe()
        let stderr = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.environment = sanitizedEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        final class DataBox: @unchecked Sendable { var data = Data() }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let drained = DispatchGroup()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()

        // Drain stdout and stderr concurrently so large output never deadlocks the pipe buffer.
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.data = readBounded(stderr.fileHandleForReading, limit: 4096)
            drained.leave()
        }

        guard finished.wait(timeout: .now() + 15) == .success else {
            if process.isRunning { process.terminate() }
            throw ProviderError.message("Antigravity usage request timed out.")
        }
        _ = drained.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else {
            throw ProviderError.message(failureMessage(stderr: stderrBox.data))
        }
        return try parseUsage(stdoutBox.data)
    }

    static func sanitizedEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        environment.filter { key, _ in
            key != "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" &&
                key != "AGY_ACP_FORCE_FILE_STORAGE" &&
                key != "GEMINI_HOME" &&
                !key.hasPrefix("ANTIGRAVITY_")
        }
    }

    static func failureMessage(stderr: Data) -> String {
        let text = String(decoding: stderr, as: UTF8.self)
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.localizedCaseInsensitiveContains("sign in") {
            return "Antigravity is signed out. Run agy in Terminal to sign in."
        }
        return "Could not read Antigravity quotas. Check agy usage in Terminal."
    }

    private static func readBounded(_ handle: FileHandle, limit: Int) -> Data {
        var result = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            if result.count < limit {
                result.append(chunk.prefix(limit - result.count))
            }
        }
        return result
    }

    static func parseUsage(_ data: Data) throws -> ProviderUsage {
        guard let result = try? NetworkClient.decoder.decode(UsageResponse.self, from: data),
              result.status == "SUCCESS", let groups = result.command?.data.groups else {
            throw ProviderError.message("Could not read Antigravity quotas. Check agy usage in Terminal.")
        }

        let buckets = groups.flatMap(\.buckets)
        func window(_ id: String) throws -> UsageWindow {
            guard let bucket = buckets.first(where: { $0.id == id }),
                  (0...1).contains(bucket.remaining_fraction) else {
                throw ProviderError.message("Antigravity returned incomplete quota data.")
            }
            return UsageWindow(usedPercent: (1 - bucket.remaining_fraction) * 100,
                               resetsAt: ISO8601Timestamp.date(from: bucket.reset_time))
        }

        // Gemini supplies the menu-bar summary. The shared Claude/GPT limits are independent.
        return try ProviderUsage(
            fiveHour: window("gemini-5h"),
            weekly: window("gemini-weekly"),
            modelWeekly: [.init(title: "Claude / GPT weekly", window: window("3p-weekly"))],
            windowLabelPrefix: "Gemini ",
            modelFiveHour: [.init(title: "Claude / GPT 5-hour", window: window("3p-5h"))]
        )
    }

    private struct UsageResponse: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String
                        let remaining_fraction: Double
                        let reset_time: String?
                    }

                    let buckets: [Bucket]
                }

                let groups: [Group]
            }

            let data: Payload
        }

        let status: String
        let command: Command?
    }
}
