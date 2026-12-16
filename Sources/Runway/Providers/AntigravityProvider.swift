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
        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        final class DataBox: @unchecked Sendable { var data = Data() }
        let box = DataBox()
        let drained = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()

        // Drain stdout concurrently so large output never deadlocks the pipe buffer.
        DispatchQueue.global(qos: .utility).async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }

        guard finished.wait(timeout: .now() + 15) == .success else {
            if process.isRunning { process.terminate() }
            throw ProviderError.message("Antigravity usage request timed out.")
        }
        _ = drained.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else {
            throw ProviderError.message("Could not read Antigravity quotas. Check agy usage in Terminal.")
        }
        return try parseUsage(box.data)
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
