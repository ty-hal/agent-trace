import Foundation

enum QuotaPolicy {
    static let freshness: TimeInterval = 120
    static let retryLimit = 4
    static let retryLifetime: TimeInterval = 14 * 86400

    static func usable(_ state: ProviderState?, observed: Date?, now: Date) -> ProviderUsage? {
        guard case let .loaded(usage) = state, let observed,
              (0...freshness).contains(now.timeIntervalSince(observed)),
              usage.fiveHour != nil || usage.weekly != nil || usage.monthly != nil else { return nil }
        return usage
    }

    static func windows(_ usage: ProviderUsage, model: String?) -> [UsageWindow] {
        var windows = [usage.fiveHour, usage.weekly, usage.monthly].compactMap { $0 }
        if let model = model?.nonBlank {
            windows += (usage.modelFiveHour + usage.modelWeekly)
                .filter { $0.title.caseInsensitiveCompare(model) == .orderedSame }.map(\.window)
        }
        return windows
    }

    static func available(_ usage: ProviderUsage, model: String?) -> Bool {
        let applicable = windows(usage, model: model)
        return !applicable.isEmpty && applicable.allSatisfy { (0..<100).contains($0.usedPercent) }
    }

    static func retryDate(_ usage: ProviderUsage?, model: String?, now: Date) -> Date {
        let exhausted = usage.map { windows($0, model: model).filter { $0.usedPercent >= 100 } } ?? []
        return exhausted.compactMap(\.resetsAt).filter { $0 > now }.max() ?? now.addingTimeInterval(300)
    }

    static func nextDelay(dates: [Date], polling: Bool, now: Date, fallback: TimeInterval) -> TimeInterval {
        let future = dates.map { $0.timeIntervalSince(now) }.filter { $0 > 0 }.min()
        if polling || dates.contains(where: { $0 <= now }) { return min(future ?? fallback, fallback) }
        return future ?? fallback
    }
}

extension ScheduleTrigger {
    var requiresQuota: Bool {
        switch self {
        case .onQuotaReset: true
        case .atTime(_, let wait): wait
        case .afterItem: false
        }
    }
}
