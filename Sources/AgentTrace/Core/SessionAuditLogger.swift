import Foundation

/// Ultra-lightweight, append-only JSONL audit logger for coding-agent sessions.
///
/// Design constraints:
/// - Zero extra timers, polling, or subprocesses: piggybacks strictly on `SessionStore` transitions.
/// - Bounded RAM: stores only active-session start snapshots (pruned on finish or after 24h).
/// - Zero private prompt capture: records only metadata, quota deltas, concurrency, and active RTK pipeline.
@MainActor
final class SessionAuditLogger {
    static let shared = SessionAuditLogger()

    struct Entry: Codable, Equatable, Sendable {
        let ts: String
        let threadID: String
        let provider: String
        let model: String?
        let project: String
        let subagent: Bool
        let outcome: String
        let durationSeconds: Int?
        let fiveHourBefore: Double?
        let fiveHourAfter: Double?
        let fiveHourDelta: Double?
        let weeklyBefore: Double?
        let weeklyAfter: Double?
        let weeklyDelta: Double?
        let concurrent: Int
        let rtkPipeline: String?

        enum CodingKeys: String, CodingKey {
            case ts
            case threadID = "thread_id"
            case provider
            case model
            case project
            case subagent
            case outcome
            case durationSeconds = "duration_s"
            case fiveHourBefore = "five_hour_before"
            case fiveHourAfter = "five_hour_after"
            case fiveHourDelta = "five_hour_delta"
            case weeklyBefore = "weekly_before"
            case weeklyAfter = "weekly_after"
            case weeklyDelta = "weekly_delta"
            case concurrent
            case rtkPipeline = "rtk_pipeline"
        }
    }

    private struct StartSnapshot {
        let recordedAt: Date
        let fiveHour: Double?
        let weekly: Double?
        let concurrent: Int
    }

    let logURL: URL
    private let rtkPipelineURL: URL
    private let maxLogBytes: UInt64 = 5 * 1024 * 1024 // 5 MB rotation cap
    private let staleTTL: TimeInterval = 24 * 60 * 60
    private var starts: [String: StartSnapshot] = [:]

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return enc
    }()

    init(logURL: URL? = nil, rtkPipelineURL: URL? = nil) {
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
    }

    func record(
        transitions: [AgentSession],
        sessionStore: SessionStore,
        usageStore: UsageStore,
        enabled: Bool? = nil,
        now: Date = Date()
    ) {
        let isEnabled = enabled ?? AppSettings.shared.sessionAuditLogEnabled
        guard isEnabled, !transitions.isEmpty else { return }
        pruneStaleStarts(now: now)

        for session in transitions {
            let quota = currentQuota(for: session.providerID, usageStore: usageStore)
            let concurrent = max(1, sessionStore.activeCount(for: session.providerID))

            switch session.state {
            case .working:
                if starts[session.id] == nil {
                    starts[session.id] = StartSnapshot(
                        recordedAt: session.startedAt ?? now,
                        fiveHour: quota.fiveHour,
                        weekly: quota.weekly,
                        concurrent: concurrent
                    )
                }
            case .completed, .failed, .interrupted:
                let start = starts.removeValue(forKey: session.id)
                let startTime = start?.recordedAt ?? session.startedAt
                let endTime = session.updatedAt ?? now
                let duration = startTime.map { max(0, Int(endTime.timeIntervalSince($0).rounded())) }
                let entry = Entry(
                    ts: ISO8601Timestamp.string(from: now),
                    threadID: session.id,
                    provider: session.providerID,
                    model: session.model,
                    project: session.projectName,
                    subagent: session.isSubagent,
                    outcome: session.state.rawValue,
                    durationSeconds: duration,
                    fiveHourBefore: start?.fiveHour,
                    fiveHourAfter: quota.fiveHour,
                    fiveHourDelta: delta(from: start?.fiveHour, to: quota.fiveHour),
                    weeklyBefore: start?.weekly,
                    weeklyAfter: quota.weekly,
                    weeklyDelta: delta(from: start?.weekly, to: quota.weekly),
                    concurrent: max(start?.concurrent ?? 1, concurrent),
                    rtkPipeline: readActiveRTKPipelineName()
                )
                append(entry)
            case .waitingForInput, .unknown:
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

    private func currentQuota(for providerID: String, usageStore: UsageStore) -> (fiveHour: Double?, weekly: Double?) {
        guard let provider = usageStore.providers.first(where: { $0.id == providerID }),
              case let .loaded(usage) = usageStore.state(for: provider)
        else {
            return (nil, nil)
        }
        return (usage.fiveHour?.usedPercent, usage.weekly?.usedPercent)
    }

    private func delta(from before: Double?, to after: Double?) -> Double? {
        guard let before, let after else { return nil }
        let diff = after - before
        return diff >= 0 ? (diff * 100).rounded() / 100 : nil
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
