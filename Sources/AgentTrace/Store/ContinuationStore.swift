import Foundation

@MainActor
final class ContinuationStore {
    static let shared = ContinuationStore()

    static let didChangeNotification = Notification.Name("AgentTraceContinuationStoreDidChange")

    private(set) var items: [ScheduledContinuation] = []

    private let storageURL: URL
    private let runner: any ContinuationRunner
    private weak var usageStore: UsageStore?
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var isEvaluating = false

    private let pollInterval: TimeInterval = 30

    init(
        storageURL: URL = ContinuationStore.defaultStorageURL(),
        runner: any ContinuationRunner = DefaultContinuationRunner()
    ) {
        self.storageURL = storageURL
        self.runner = runner
        self.items = Self.load(from: storageURL)
    }

    nonisolated static func defaultStorageURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return appSupport
            .appendingPathComponent("AgentTrace", isDirectory: true)
            .appendingPathComponent("continuations.json")
    }

    var pendingItems: [ScheduledContinuation] {
        items.filter { $0.status == .pending }
    }

    var hasPending: Bool {
        items.contains { $0.status == .pending }
    }

    func pendingContinuation(for sessionID: String) -> ScheduledContinuation? {
        items.first { $0.status == .pending && $0.target.sessionID == sessionID }
    }

    func start(usageStore: UsageStore) {
        self.usageStore = usageStore
        guard observers.isEmpty else {
            rescheduleTimer()
            return
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: UsageStore.didChangeNotification,
            object: usageStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.evaluateDue()
            }
        })
        rescheduleTimer()
        Task { await evaluateDue() }
    }

    @discardableResult
    func schedule(
        providerID: String,
        target: ContinuationTarget,
        sessionTitle: String,
        prompt: String = ScheduledContinuation.defaultPrompt,
        model: String? = nil,
        thinkingLevel: String? = nil,
        repeatOnReset: Bool = false,
        resetsAt: Date
    ) -> ScheduledContinuation {
        // Replace any existing pending continuation for the same session.
        items.removeAll { $0.status == .pending && $0.target.sessionID == target.sessionID }
        let entry = ScheduledContinuation(
            providerID: providerID,
            target: target,
            sessionTitle: sessionTitle,
            prompt: prompt,
            model: model,
            thinkingLevel: thinkingLevel,
            repeatOnReset: repeatOnReset,
            scheduledFor: resetsAt
        )
        items.append(entry)
        persistAndNotify()
        rescheduleTimer()
        return entry
    }

    func cancel(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
        items[index].status = .cancelled
        items[index].completedAt = Date()
        persistAndNotify()
        rescheduleTimer()
    }

    func remove(id: UUID) {
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return }
        persistAndNotify()
        rescheduleTimer()
    }

    func evaluateDue(
        now: Date = Date(),
        usageProvider: ((String) -> ProviderUsage?)? = nil
    ) async {
        guard !isEvaluating else { return }
        isEvaluating = true
        defer { isEvaluating = false }

        let resolveUsage: (String) -> ProviderUsage? = usageProvider ?? { [weak self] providerID in
            guard let store = self?.usageStore,
                  let provider = store.providers.first(where: { $0.id == providerID })
            else { return nil }
            return store.state(for: provider).displayedUsage
        }

        let dueIDs = items
            .filter { ContinuationPolicy.isReady($0, now: now, usage: resolveUsage($0.providerID)) }
            .map(\.id)

        guard !dueIDs.isEmpty else { return }

        for id in dueIDs {
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { continue }
            items[index].status = .running
            let item = items[index]
            persistAndNotify()

            do {
                try await runner.send(item)
                if let doneIndex = items.firstIndex(where: { $0.id == id }) {
                    items[doneIndex].lastSentAt = now
                    items[doneIndex].sentCount += 1
                    if items[doneIndex].repeatOnReset {
                        let usage = resolveUsage(items[doneIndex].providerID)
                        let nextReset = [usage?.fiveHour?.resetsAt, usage?.weekly?.resetsAt, usage?.monthly?.resetsAt]
                            .compactMap { $0 }
                            .filter { $0 > now.addingTimeInterval(60) }
                            .min()
                            ?? now.addingTimeInterval(5 * 60 * 60)
                        items[doneIndex].scheduledFor = nextReset
                        items[doneIndex].status = .pending
                    } else {
                        items[doneIndex].status = .sent
                        items[doneIndex].completedAt = now
                    }
                }
            } catch {
                if let failIndex = items.firstIndex(where: { $0.id == id }) {
                    items[failIndex].status = .failed(error.localizedDescription)
                    items[failIndex].completedAt = Date()
                }
            }
            persistAndNotify()
        }
        rescheduleTimer()
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil
        guard let nextFire = pendingItems.map(\.fireAfter).min() else { return }

        let now = Date()
        let delay = max(1, nextFire.timeIntervalSince(now))
        let source = DispatchSource.makeTimerSource(queue: .main)
        if delay > pollInterval {
            // One-shot wakeup right at the earliest fireAfter instead of waking every 30s for hours.
            source.schedule(deadline: .now() + delay, leeway: .seconds(2))
        } else {
            // Near or past fireAfter: poll every 30s until provider unblocks.
            source.schedule(deadline: .now() + min(delay, pollInterval), repeating: pollInterval, leeway: .seconds(2))
        }
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                await self?.evaluateDue()
                self?.rescheduleTimer()
            }
        }
        source.resume()
        timer = source
    }

    private func persistAndNotify() {
        Self.save(items, to: storageURL)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private static func load(from url: URL) -> [ScheduledContinuation] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ScheduledContinuation].self, from: data)) ?? []
    }

    private static func save(_ items: [ScheduledContinuation], to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
