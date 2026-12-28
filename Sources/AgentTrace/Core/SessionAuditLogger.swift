import Foundation

/// Ultra-lightweight, append-only JSONL audit logger for coding-agent sessions.
///
/// Design constraints:
/// - Zero extra timers, polling, or subprocesses: piggybacks strictly on `SessionStore` transitions.
/// - Bounded RAM: stores only active-session start snapshots (pruned on finish or after 24h).
/// - Zero private prompt capture: records only metadata, run outcomes, concurrency, and active RTK pipeline.
@MainActor
final class SessionAuditLogger {
    static let shared = SessionAuditLogger()

    struct Entry: Codable, Equatable, Sendable {
        let schemaVersion: Int?
        let environmentID: String?
        let runID: String?
        let ts: String
        let threadID: String
        let provider: String
        let model: String?
        let thinkingMode: String?
        let project: String
        let subagent: Bool
        let outcome: String
        let durationSeconds: Int?
        let concurrent: Int
        let rtkPipeline: String?
        let hasCodegraphIndex: Bool?
        let contextTokensUsed: Int?
        let contextTokensMax: Int?
        let toolCalls: Int?
        let commandCalls: Int?
        let codegraphCalls: Int?
        let rtkCalls: Int?
        let readCalls: Int?
        let editCalls: Int?
        let subagentCalls: Int?
        let compactions: Int?

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case environmentID = "environment_id"
            case runID = "run_id"
            case ts
            case threadID = "thread_id"
            case provider
            case model
            case thinkingMode = "thinking_mode"
            case project
            case subagent
            case outcome
            case durationSeconds = "duration_s"
            case concurrent
            case rtkPipeline = "rtk_pipeline"
            case hasCodegraphIndex = "has_codegraph_index"
            case contextTokensUsed = "context_tokens_used"
            case contextTokensMax = "context_tokens_max"
            case toolCalls = "tool_calls"
            case commandCalls = "command_calls"
            case codegraphCalls = "codegraph_calls"
            case rtkCalls = "rtk_calls"
            case readCalls = "read_calls"
            case editCalls = "edit_calls"
            case subagentCalls = "subagent_calls"
            case compactions
        }
    }

    private struct StartSnapshot {
        let recordedAt: Date
        let concurrent: Int
    }

    let logURL: URL
    private let rtkPipelineURL: URL
    private let runMetricsLoader: (@Sendable (String, String?) -> SessionRunMetrics?)?
    private let maxLogBytes: UInt64 = 5 * 1024 * 1024 // 5 MB rotation cap
    private let staleTTL: TimeInterval = 24 * 60 * 60
    private var starts: [String: StartSnapshot] = [:]

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return enc
    }()

    init(
        logURL: URL? = nil,
        rtkPipelineURL: URL? = nil,
        runMetricsLoader: (@Sendable (String, String?) -> SessionRunMetrics?)? = nil
    ) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let legacyDirectory = appSupport.appendingPathComponent("Runway", isDirectory: true)
        let auditDirectory = FileManager.default.fileExists(atPath: legacyDirectory.path)
            ? legacyDirectory
            : appSupport.appendingPathComponent("AgentTrace", isDirectory: true)
        self.logURL = logURL ?? auditDirectory.appendingPathComponent("session-audit.jsonl")
        self.rtkPipelineURL = rtkPipelineURL ?? appSupport
            .appendingPathComponent("rtk", isDirectory: true)
            .appendingPathComponent("pipeline.toml")
        self.runMetricsLoader = runMetricsLoader
    }

    /// Track the start of each distinct environment, thread and run.
    func observeActiveSessions(
        _ sessions: [AgentSession],
        sessionStore: SessionStore,
        usageStore: UsageStore,
        enabled: Bool? = nil,
        now: Date = Date()
    ) {
        let isEnabled = enabled ?? AppSettings.shared.sessionAuditLogEnabled
        guard isEnabled, !sessions.isEmpty else { return }
        pruneStaleStarts(now: now)

        for session in sessions where !session.isStale && (session.state == .working || session.state == .waitingForInput) {
            guard starts[session.runKey] == nil else { continue }
            let concurrent = max(1, sessionStore.activeCount(for: session.providerID))
            starts[session.runKey] = StartSnapshot(
                recordedAt: session.startedAt ?? now,
                concurrent: concurrent
            )
        }
    }

    func record(
        transitions: [AgentSession],
        sessionStore: SessionStore,
        usageStore: UsageStore,
        enabled: Bool? = nil,
        now: Date = Date()
    ) async {
        let isEnabled = enabled ?? AppSettings.shared.sessionAuditLogEnabled
        guard isEnabled, !transitions.isEmpty else { return }
        pruneStaleStarts(now: now)

        for session in transitions where !session.isStale {
            let concurrent = max(1, sessionStore.activeCount(for: session.providerID))

            switch session.state {
            case .working, .waitingForInput:
                if starts[session.runKey] == nil {
                    starts[session.runKey] = StartSnapshot(
                        recordedAt: session.startedAt ?? now,
                        concurrent: concurrent
                    )
                }
            case .completed, .failed, .interrupted:
                let start = starts.removeValue(forKey: session.runKey)
                let startTime = start?.recordedAt ?? session.startedAt
                let endTime = session.updatedAt ?? now
                let duration = startTime.map { max(0, Int(endTime.timeIntervalSince($0).rounded())) }
                let loader = runMetricsLoader
                let metrics = await Task.detached(priority: .utility) { () -> SessionRunMetrics? in
                    guard let run = session.latestRunID?.nonBlank else { return nil }
                    if let loader { return loader(session.id, run) }
                    guard let db = session.databasePath else { return nil }
                    return T3CodeSessionSource.loadRunMetrics(dbPath: db, threadID: session.id, runID: run)
                }.value
                let hasCodegraphIndex: Bool? = session.projectPath.map { path in
                    let dbPath = (path as NSString).appendingPathComponent(".codegraph/codegraph.db")
                    return FileManager.default.fileExists(atPath: dbPath)
                }
                let entry = Entry(
                    schemaVersion: 2, environmentID: session.environmentID, runID: session.latestRunID,
                    ts: ISO8601Timestamp.string(from: now),
                    threadID: session.id,
                    provider: session.providerID,
                    model: session.model,
                    thinkingMode: session.thinkingMode,
                    project: session.projectName,
                    subagent: session.isSubagent,
                    outcome: session.state.rawValue,
                    durationSeconds: duration,
                    concurrent: max(start?.concurrent ?? 1, concurrent),
                    rtkPipeline: readActiveRTKPipelineName(),
                    hasCodegraphIndex: hasCodegraphIndex,
                    contextTokensUsed: session.contextUsage?.usedTokens,
                    contextTokensMax: session.contextUsage?.maxTokens,
                    toolCalls: metrics?.toolCalls,
                    commandCalls: metrics?.commandCalls,
                    codegraphCalls: metrics?.codegraphCalls,
                    rtkCalls: metrics?.rtkCalls,
                    readCalls: metrics?.readCalls,
                    editCalls: metrics?.editCalls,
                    subagentCalls: metrics?.subagentCalls,
                    compactions: metrics?.compactions
                )
                append(entry)
            case .unknown:
                break
            }
        }
    }

    /// Parses `name = "..."` from `[pipeline]` in RTK's `pipeline.toml` without spawning a subprocess.
    func readActiveRTKPipelineName() -> String? {
        guard let content = try? String(contentsOf: rtkPipelineURL, encoding: .utf8) else {
            return "rtk:default"
        }
        var inPipelineSection = false
        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inPipelineSection = (line == "[pipeline]")
                continue
            }
            if inPipelineSection, line.hasPrefix("name") {
                guard let eq = line.firstIndex(of: "=") else { continue }
                let value = line[line.index(after: eq)...]
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !value.isEmpty { return value }
            }
        }
        return "rtk:default"
    }

    private func pruneStaleStarts(now: Date) {
        guard !starts.isEmpty else { return }
        starts = starts.filter { now.timeIntervalSince($0.value.recordedAt) < staleTTL }
    }

    private func append(_ entry: Entry) {
        guard var data = try? encoder.encode(entry) else { return }
        data.append(0x0A) // newline

        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64,
           size >= maxLogBytes
        {
            let rotated = dir.appendingPathComponent("session-audit.1.jsonl")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logURL, to: rotated)
        }

        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: data)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
