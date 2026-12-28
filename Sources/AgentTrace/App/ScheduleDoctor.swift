import Foundation

enum ScheduleDoctor {
    struct Report: Encodable {
        let providerID: String
        let environmentSuffix: String?
        let accountSuffix: String?
        let instances: [String]
        let threadInstance: String?
        let pendingQuestion: Bool?
        let model: String
        let modelSource: String
        let checkoutMatches: Bool?
        var runtimeAvailable: Bool? = nil
        var quotaAgeSeconds: Int? = nil
        let blockers: [String]
    }

    static func question(db: String, thread: String) -> Bool? {
        T3CodeSessionSource.lookup(dbPath: db, sql: """
            SELECT EXISTS(SELECT 1 FROM orchestration_v2_projection_runtime_requests r
                WHERE r.thread_id=t.thread_id AND r.status='pending')
            FROM orchestration_v2_projection_threads t
            WHERE t.thread_id=? AND t.deleted_at IS NULL AND t.archived_at IS NULL
            """, id: thread).map { $0 == "1" }
    }

    static func inspect(provider: String, thread: String?) -> Report {
        let db = SharedCheckout.database(for: provider)
        let environment = T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db)
        let account = CodexAccountSelection.home(for: provider).flatMap { CodexAuth.identity(in: $0)?.accountID }
        let instances = CodexAccountSelection.t3Instances(for: provider)
        let instance = thread.flatMap { T3CodeSessionSource.lookup(dbPath: db, sql: """
            SELECT COALESCE(provider_instance_id, default_provider)
            FROM orchestration_v2_projection_threads WHERE thread_id=? AND deleted_at IS NULL
            """, id: $0) }
        let pending = thread.flatMap { question(db: db, thread: $0) }
        let model = thread.flatMap { T3CodeSessionSource.lookup(dbPath: db, sql: """
            SELECT json_extract(payload_json,'$.modelSelection.model')
            FROM orchestration_v2_projection_threads WHERE thread_id=?
            """, id: $0) }
        let checkout = thread.flatMap { T3CodeSessionSource.threadCheckout(dbPath: db, threadID: $0) }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let matches = checkout.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == cwd.path }
        var blockers = [String]()
        if environment == nil { blockers.append("Environment unavailable") }
        if account == nil { blockers.append("Account unavailable") }
        if provider == "codex-secondary", (try? CodexAccountSelection.secondaryT3Identity()) == nil {
            blockers.append("Secondary login unavailable or duplicated")
        }
        if let instance {
            if !instances.contains(instance) { blockers.append("Thread account mismatch") }
        } else if thread != nil { blockers.append("Thread unavailable") }
        else if instances.count != 1 { blockers.append("Expected one enabled provider instance") }
        if thread != nil && pending == nil { blockers.append("Question state unknown") }
        if pending == true { blockers.append("Waiting for input") }
        return Report(providerID: provider, environmentSuffix: environment.map { String($0.suffix(6)) },
                      accountSuffix: account.map { String($0.suffix(4)) }, instances: instances,
                      threadInstance: instance, pendingQuestion: pending,
                      model: model ?? CodexAccountSelection.defaultT3Model(for: provider),
                      modelSource: model == nil ? "default" : "thread", checkoutMatches: matches,
                      blockers: blockers)
    }

    private struct Observation: Codable {
        let accountSuffix: String?
        let observedAt: Date
    }

    private static func observationURL(_ provider: String) -> URL {
        UsageCLI.cachedSummaryURL.deletingLastPathComponent().appendingPathComponent(provider + "-observed.json")
    }

    static func recordObservation(provider: String, at date: Date) {
        guard let home = CodexAccountSelection.home(for: provider),
              let account = CodexAuth.identity(in: home)?.accountID else { return }
        let url = observationURL(provider)
        let value = Observation(accountSuffix: String(account.suffix(4)), observedAt: date)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private static func runtimeAvailable(directory: URL) -> Bool? {
        guard let executable = DefaultContinuationRunner().t3Executable() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["mcp", "url", "--base-dir", directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        guard exited.wait(timeout: .now() + 3) == .success else {
            if process.isRunning { process.terminate() }
            return nil
        }
        return process.terminationStatus == 0
    }

    static func run(arguments: [String]) -> Int32 {
        let thread = arguments.contains("--here") ? ProcessInfo.processInfo.environment["T3CODE_THREAD_ID"] : nil
        let reports = ["codex", "codex-secondary"].map { provider in
            var report = inspect(provider: provider, thread: thread)
            let directory = URL(fileURLWithPath: SharedCheckout.database(for: provider))
                .deletingLastPathComponent().deletingLastPathComponent()
            report.runtimeAvailable = runtimeAvailable(directory: directory)
            if let stamp = try? Data(contentsOf: observationURL(provider)),
               let value = try? JSONDecoder().decode(Observation.self, from: stamp),
               value.accountSuffix == report.accountSuffix, value.accountSuffix != nil {
                report.quotaAgeSeconds = max(0, Int(Date().timeIntervalSince(value.observedAt)))
            }
            return report
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(reports), as: UTF8.self))
            return 0
        } catch { return 1 }
    }
}
