import Foundation

enum UsageCLI {
    struct ProviderReport: Encodable {
        let id: String
        let name: String
        let fiveHourPercent: Double?
        let weeklyPercent: Double?
        let monthlyPercent: Double?
        let blocked: Bool
        let error: String?
    }

    struct JSONReport: Encodable {
        let generatedAt: String
        let providers: [ProviderReport]
    }

    static var cachedSummaryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AgentTrace/usage-latest.txt")
    }

    @MainActor
    static func summaryLine(store: UsageStore, settings: AppSettings) -> String {
        let reports = buildReports(store: store, settings: settings)
        let line = reports.map(formatSummary).joined(separator: " · ")
        return line.isEmpty ? "No visible Agent Trace providers" : line
    }

    @MainActor
    static func writeCachedSummary(store: UsageStore, settings: AppSettings) {
        let line = summaryLine(store: store, settings: settings)
        let url = cachedSummaryURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data((line + "\n").utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    @MainActor
    private static func buildReports(store: UsageStore, settings: AppSettings) -> [ProviderReport] {
        let visible = store.providers.filter { settings.isVisible($0) }
        return visible.map { provider in
            let state = store.state(for: provider)
            switch state {
            case let .loaded(usage), let .stale(usage, _, _):
                return ProviderReport(
                    id: provider.id,
                    name: provider.displayName,
                    fiveHourPercent: usage.fiveHour?.usedPercent,
                    weeklyPercent: usage.weekly?.usedPercent,
                    monthlyPercent: usage.monthly?.usedPercent,
                    blocked: usage.isBlocked,
                    error: nil
                )
            case let .failed(message):
                return ProviderReport(
                    id: provider.id,
                    name: provider.displayName,
                    fiveHourPercent: nil,
                    weeklyPercent: nil,
                    monthlyPercent: nil,
                    blocked: false,
                    error: message
                )
            case .loading:
                return ProviderReport(
                    id: provider.id,
                    name: provider.displayName,
                    fiveHourPercent: nil,
                    weeklyPercent: nil,
                    monthlyPercent: nil,
                    blocked: false,
                    error: "Unavailable"
                )
            }
        }
    }

    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        let wantsJSON = arguments.contains("--usage-json")
        let wantsSummary = arguments.contains("--usage-summary")
        guard wantsJSON || wantsSummary else { return false }

        Task { @MainActor in
            let store = UsageStore.shared
            await store.refresh(force: true)
            writeCachedSummary(store: store, settings: AppSettings.shared)

            let reports = buildReports(store: store, settings: AppSettings.shared)
            if wantsJSON {
                let payload = JSONReport(
                    generatedAt: ISO8601Timestamp.string(from: Date()),
                    providers: reports
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(payload),
                   let text = String(data: data, encoding: .utf8)
                {
                    print(text)
                }
            } else {
                for report in reports {
                    if let error = report.error {
                        let diagnostic = "AgentTrace: \(report.name): \(error)\n"
                        FileHandle.standardError.write(Data(diagnostic.utf8))
                    }
                }
                let line = reports.map(formatSummary).joined(separator: " · ")
                print(line.isEmpty ? "No visible Agent Trace providers" : line)
            }
            Foundation.exit(0)
        }

        RunLoop.main.run()
        return true
    }

    private static func formatSummary(_ report: ProviderReport) -> String {
        if report.error != nil {
            return "\(report.name): err"
        }
        var parts: [String] = []
        if let fiveHour = report.fiveHourPercent {
            parts.append("\(Int(fiveHour.rounded()))% 5h")
        }
        if let weekly = report.weeklyPercent {
            parts.append("\(Int(weekly.rounded()))% wk")
        }
        if let monthly = report.monthlyPercent {
            parts.append("\(Int(monthly.rounded()))% mo")
        }
        let body = parts.isEmpty ? "—" : parts.joined(separator: "/")
        return "\(report.name) \(body)"
    }
}
