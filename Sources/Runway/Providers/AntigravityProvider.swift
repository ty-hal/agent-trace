import Foundation

struct AntigravityProvider: UsageProvider {
    let id = "antigravity"
    let displayName = "Antigravity"
    let shortCode = "AGY"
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

        // A file lets the subprocess finish independently of how much it writes to stdout.
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let output = directory.appendingPathComponent("usage.json")
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 15) == .success else {
            if process.isRunning { process.terminate() }
            throw ProviderError.message("Antigravity usage request timed out.")
        }
        guard process.terminationStatus == 0 else {
            throw ProviderError.message("Could not read Antigravity quotas. Check agy usage in Terminal.")
        }
        return try parseUsage(Data(contentsOf: output))
    }

    static func parseUsage(_ data: Data) throws -> ProviderUsage {
        guard let result = try? JSONDecoder().decode(UsageResponse.self, from: data),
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
