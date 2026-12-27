import Foundation

@MainActor
final class ContinuationStore {
    static let shared = ContinuationStore()

    static let didChangeNotification = Notification.Name("AgentTraceContinuationStoreDidChange")
    nonisolated static let distributedDidChangeNotification = Notification.Name("com.agenttrace.continuationsDidChange")

    private(set) var items: [ScheduledContinuation] = []

    private let storageURL: URL
    private let runner: any ContinuationRunner
    private let checkoutDatabase: (String) -> String
    private weak var usageStore: UsageStore?
    private weak var sessionStore: SessionStore?
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var distributedObserver: NSObjectProtocol?
    private var isEvaluating = false
    private var isDispatching = false

    private let pollInterval: TimeInterval = 30

    init(
        storageURL: URL = ContinuationStore.defaultStorageURL(),
        runner: any ContinuationRunner = DefaultContinuationRunner(),
        checkoutDatabase: @escaping (String) -> String = SharedCheckout.database(for:)
    ) {
        self.storageURL = storageURL
        self.runner = runner
        self.checkoutDatabase = checkoutDatabase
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
        orderedItems(items.filter { $0.status == .pending })
    }

    var hasPending: Bool {
        items.contains { $0.status == .pending }
    }

    func pendingContinuation(for sessionID: String) -> ScheduledContinuation? {
        items.first { $0.status == .pending && $0.target.sessionID == sessionID }
    }

    /// Returns items sorted topologically (parents before dependents) and chronologically.
    func orderedItems(_ source: [ScheduledContinuation]) -> [ScheduledContinuation] {
        let byID = Dictionary(uniqueKeysWithValues: source.map { ($0.id, $0) })
        var visited = Set<UUID>()
        var result: [ScheduledContinuation] = []

        func visit(_ item: ScheduledContinuation) {
            guard !visited.contains(item.id) else { return }
            visited.insert(item.id)
            if let parentID = item.parentID, let parent = byID[parentID] {
                visit(parent)
            }
            result.append(item)
        }

        let sorted = source.sorted { lhs, rhs in
            let lDate = lhs.trigger.fireAfter ?? lhs.createdAt
            let rDate = rhs.trigger.fireAfter ?? rhs.createdAt
            if lDate != rDate { return lDate < rDate }
            return lhs.createdAt < rhs.createdAt
        }
        for item in sorted {
            visit(item)
        }
        return result
    }

    func start(usageStore: UsageStore, sessionStore: SessionStore? = nil) {
        self.usageStore = usageStore
        if let sessionStore {
            self.sessionStore = sessionStore
        }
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
        if let sessionStore = self.sessionStore {
            observers.append(NotificationCenter.default.addObserver(
                forName: SessionStore.didChangeNotification,
                object: sessionStore,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.evaluateDue()
                }
            })
        }
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.distributedDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadFromDisk()
            }
        }
        rescheduleTimer()
        Task { await evaluateDue() }
    }

    func reloadFromDisk() {
        items = Self.load(from: storageURL)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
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
        resetsAt: Date = Date(),
        trigger: ScheduleTrigger? = nil,
        cancelOnParentFailure: Bool = true,
        isPaused: Bool = false,
        replaceExisting: Bool = false
    ) -> ScheduledContinuation {
        if replaceExisting {
            items.removeAll { $0.status == .pending && $0.target.sessionID == target.sessionID }
        }
        let resolvedTrigger = trigger ?? .onQuotaReset(resetsAt: resetsAt, bufferSeconds: ScheduledContinuation.defaultBufferSeconds)
        let binding = try? CodexAccountSelection.secondaryT3Binding(for: providerID, target: target)
        let entry = ScheduledContinuation(
            providerID: providerID,
            codexIdentity: binding?.identity ?? CodexAccountSelection.identityKey(for: providerID),
            t3EnvironmentID: binding?.id,
            target: target,
            sessionTitle: sessionTitle,
            prompt: prompt,
            model: model,
            thinkingLevel: thinkingLevel,
            repeatOnReset: repeatOnReset,
            scheduledFor: resolvedTrigger.scheduledDate ?? resetsAt,
            trigger: resolvedTrigger,
            cancelOnParentFailure: cancelOnParentFailure,
            isPaused: isPaused
        )
        items.append(entry)
        persistAndNotify()
        rescheduleTimer()
        return entry
    }

    func saveScheduledMessages(_ entries: [ScheduledContinuation], editing id: UUID?) throws {
        var updated = items
        if let id {
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }),
                  var edited = entries.first, edited.id == id else {
                throw ScheduleEditError.noLongerPending
            }
            var visited = Set<UUID>()
            func reachesEditedItem(_ candidate: UUID) -> Bool {
                if candidate == id { return true }
                guard visited.insert(candidate).inserted,
                      let item = items.first(where: { $0.id == candidate }) else { return false }
                return item.scheduleDependencies.contains(where: reachesEditedItem)
            }
            guard !edited.scheduleDependencies.contains(where: reachesEditedItem) else {
                throw ScheduleEditError.dependencyCycle
            }
            let current = items[index]
            guard current.holdsCheckout != true else { throw ScheduleEditError.checkoutInUse }
            edited.lastSentAt = current.lastSentAt
            edited.sentCount = current.sentCount
            edited.dispatchedAt = current.dispatchedAt
            edited.resolvedThreadID = edited.target == current.target && edited.providerID == current.providerID
                && edited.t3EnvironmentID == current.t3EnvironmentID && edited.codexIdentity == current.codexIdentity
                ? current.resolvedThreadID : nil
            updated[index] = edited
        } else {
            updated.append(contentsOf: entries)
        }
        try Self.write(updated, to: storageURL)
        items = updated
        notifyChange()
        rescheduleTimer()
    }

    func hasCycle(adding parentID: UUID, for childID: UUID) -> Bool {
        var current: UUID? = parentID
        var seen = Set<UUID>([childID])
        while let id = current {
            if seen.contains(id) { return true }
            seen.insert(id)
            current = items.first(where: { $0.id == id })?.parentID
        }
        return false
    }

    func pause(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
        items[index].isPaused = true
        persistAndNotify()
        rescheduleTimer()
    }

    func resume(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
        items[index].isPaused = false
        persistAndNotify()
        rescheduleTimer()
        Task { await evaluateDue() }
    }

    func cancel(id: UUID, cascade: Bool = false) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
        items[index].status = .cancelled
        items[index].completedAt = Date()
        if cascade {
            cancelDependents(of: id)
        }
        persistAndNotify()
        rescheduleTimer()
    }

    private func cancelDependents(of parentID: UUID) {
        let childIDs = items.filter { $0.status == .pending && $0.parentID == parentID }.map(\.id)
        for childID in childIDs {
            if let idx = items.firstIndex(where: { $0.id == childID }) {
                items[idx].status = .cancelled
                items[idx].completedAt = Date()
                cancelDependents(of: childID)
            }
        }
    }

    func remove(id: UUID) {
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return }
        persistAndNotify()
        rescheduleTimer()
    }

    func runNow(id: UUID, now: Date = Date()) async {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending && $0.checkoutRunID == nil }) else { return }
        await dispatchItem(at: index, now: now)
        rescheduleTimer()
    }

    func evaluateDue(
        now: Date = Date(),
        sessionsOverride: [AgentSession]? = nil,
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
        var settled = false
        for index in items.indices {
            let item = items[index]
            if let runID = item.checkoutRunID {
                let db = checkoutDatabase(item.providerID)
                let environmentID = item.sharedCheckout?.environmentID ?? item.t3EnvironmentID
                guard environmentID == nil || T3CodeSessionSource.loadEnvironmentID(forDatabasePath: db) == environmentID,
                      let outcome = T3CodeSessionSource.scheduledRunOutcome(dbPath: db, runID: runID) else { continue }
                items[index].holdsCheckout = nil
                items[index].checkoutRunID = nil
                settled = true
                guard item.repeatOnReset, item.status == .pending else { continue }
                if outcome == "usage_limit" {
                    let usage = resolveUsage(item.providerID)
                    let nextReset = [usage?.fiveHour?.resetsAt, usage?.weekly?.resetsAt, usage?.monthly?.resetsAt]
                        .compactMap { $0 }
                        .filter { $0 > now }
                        .min() ?? now.addingTimeInterval(5 * 60 * 60)
                    items[index].scheduledFor = nextReset
                    items[index].trigger = .onQuotaReset(resetsAt: nextReset, bufferSeconds: item.bufferSeconds)
                    items[index].quotaRetryConfirmed = true
                } else {
                    items[index].status = outcome == "completed" ? .sent : .failed("T3 run ended with status: \(outcome).")
                    items[index].completedAt = now
                }
            } else if item.repeatOnReset, item.status == .pending, item.sentCount > 0,
                      item.quotaRetryConfirmed != true, item.holdsCheckout != true {
                items[index].status = .failed("The previous dispatch has no run record to verify a usage-limit retry.")
                items[index].completedAt = now
                settled = true
            }
        }
        if settled { persistAndNotify() }
        propagateParentFailures(now: now)

        let sessions = sessionsOverride ?? sessionStore?.sessions ?? []

        let dueIDs = items
            .filter {
                ContinuationPolicy.isReady(
                    $0,
                    now: now,
                    usage: resolveUsage($0.providerID),
                    allItems: items,
                    sessions: sessions
                )
            }
            .map(\.id)

        guard !dueIDs.isEmpty else { return }

        for id in dueIDs {
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { continue }
            let item = items[index]
            guard ContinuationPolicy.isReady(item, now: now, usage: resolveUsage(item.providerID),
                                             allItems: items, sessions: sessions) else { continue }
            await dispatchItem(at: index, now: now)
        }
        rescheduleTimer()
    }

    private func propagateParentFailures(now: Date) {
        var changed = false
        for idx in items.indices where items[idx].status == .pending && items[idx].cancelOnParentFailure {
            guard let parentID = items[idx].parentID,
                  let parent = items.first(where: { $0.id == parentID })
            else { continue }
            switch parent.status {
            case .failed:
                items[idx].status = .failed("Parent item failed")
                items[idx].completedAt = now
                changed = true
            case .cancelled:
                items[idx].status = .cancelled
                items[idx].completedAt = now
                changed = true
            default:
                break
            }
        }
        if changed {
            persistAndNotify()
        }
    }

    private func dispatchItem(
        at index: Int,
        now: Date
    ) async {
        let id = items[index].id
        var itemToSend = items[index]

        if itemToSend.repeatOnReset, itemToSend.sentCount > 0 {
            guard let threadID = itemToSend.resolvedThreadID ?? ContinuationPolicy.threadIDFromTarget(itemToSend.target),
                  !threadID.isEmpty else {
                items[index].status = .failed("The previous dispatch has no thread ID to resume.")
                items[index].completedAt = now
                persistAndNotify()
                return
            }
            itemToSend.target = .t3Thread(id: threadID)
        } else if case let .sameThreadAs(parentID) = itemToSend.target {
            if let parent = items.first(where: { $0.id == parentID }),
               parent.providerID == CodexAccountSelection.secondaryID || itemToSend.providerID == CodexAccountSelection.secondaryID,
               parent.providerID != itemToSend.providerID || parent.t3EnvironmentID != itemToSend.t3EnvironmentID
                   || parent.codexIdentity != itemToSend.codexIdentity {
                items[index].status = .failed("The parent and follow-up must use the same Codex account and T3 environment.")
                items[index].completedAt = now
                persistAndNotify()
                return
            }
            guard let parent = items.first(where: { $0.id == parentID }),
                  let threadID = parent.resolvedThreadID ?? ContinuationPolicy.threadIDFromTarget(parent.target)
            else {
                if let failIndex = items.firstIndex(where: { $0.id == id }) {
                    items[failIndex].status = .failed("Parent item has no resolved thread ID.")
                    items[failIndex].completedAt = Date()
                    persistAndNotify()
                }
                return
            }
            itemToSend = ScheduledContinuation(
                id: itemToSend.id,
                providerID: itemToSend.providerID,
                codexIdentity: itemToSend.codexIdentity,
                t3EnvironmentID: itemToSend.t3EnvironmentID,
                target: .t3Thread(id: threadID),
                sessionTitle: itemToSend.sessionTitle,
                prompt: itemToSend.prompt,
                model: itemToSend.model,
                thinkingLevel: itemToSend.thinkingLevel,
                repeatOnReset: itemToSend.repeatOnReset,
                scheduledFor: itemToSend.scheduledFor,
                bufferSeconds: itemToSend.bufferSeconds,
                trigger: itemToSend.trigger,
                cancelOnParentFailure: itemToSend.cancelOnParentFailure,
                isPaused: itemToSend.isPaused,
                resolvedThreadID: threadID,
                dispatchedAt: itemToSend.dispatchedAt,
                status: itemToSend.status,
                createdAt: itemToSend.createdAt,
                completedAt: itemToSend.completedAt,
                lastSentAt: itemToSend.lastSentAt,
                sentCount: itemToSend.sentCount
            )
            itemToSend.sharedCheckout = parent.sharedCheckout
        }

        guard !isDispatching else { return }
        isDispatching = true
        defer { isDispatching = false }
        if let checkout = itemToSend.sharedCheckout,
           items.contains(where: { $0.holdsCheckout == true && $0.sharedCheckout?.path == checkout.path }) {
            return
        }
        do {
            try await runner.prepare(itemToSend)
        } catch {
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
            items[index].status = .failed(error.localizedDescription)
            items[index].completedAt = now
            persistAndNotify()
            return
        }
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .pending && !$0.isPaused }) else { return }

        if let checkout = itemToSend.sharedCheckout {
            guard !items.contains(where: { $0.holdsCheckout == true && $0.sharedCheckout?.path == checkout.path }) else {
                return
            }
            do {
                try checkout.validate(target: itemToSend.target, db: checkoutDatabase(itemToSend.providerID))
            } catch {
                items[index].isPaused = true
                items[index].checkoutIssue = error.localizedDescription
                persistAndNotify()
                return
            }
            items[index].sharedCheckout = checkout
            items[index].holdsCheckout = true
        }
        items[index].checkoutIssue = nil
        items[index].status = .running
        do {
            // Record the claim before calling T3 so an unknown receipt survives a restart.
            try Self.write(items, to: storageURL)
            notifyChange()
        } catch {
            items[index].holdsCheckout = nil
            items[index].status = .failed("Could not save dispatch state: \(error.localizedDescription)")
            persistAndNotify()
            return
        }

        do {
            let result = try await runner.send(itemToSend)
            if let doneIndex = items.firstIndex(where: { $0.id == id }) {
                let guarded = items[doneIndex].holdsCheckout == true
                if guarded && result.runID == nil {
                    items[doneIndex].status = .failed("T3 did not return a run ID. Verify the turn in T3 before releasing the checkout.")
                    persistAndNotify()
                    return
                }
                if guarded || items[doneIndex].repeatOnReset {
                    items[doneIndex].checkoutRunID = result.runID
                }
                items[doneIndex].dispatchedAt = now
                items[doneIndex].lastSentAt = now
                items[doneIndex].sentCount += 1
                items[doneIndex].resolvedThreadID = result.threadID
                    ?? ContinuationPolicy.threadIDFromTarget(itemToSend.target)
                if items[doneIndex].repeatOnReset, result.runID != nil {
                    items[doneIndex].quotaRetryConfirmed = nil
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

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil

        let activePending = pendingItems.filter { !$0.isPaused }
        guard !activePending.isEmpty || items.contains(where: { $0.checkoutRunID != nil }) else { return }

        let nextDates = activePending.compactMap(\.trigger.fireAfter)
        let hasDependencyWait = activePending.contains { $0.trigger.parentID != nil }
            || items.contains { $0.checkoutRunID != nil }

        let now = Date()
        let earliestDelay = nextDates.map { max(1, $0.timeIntervalSince(now)) }.min()
        let delay = earliestDelay ?? (hasDependencyWait ? pollInterval : pollInterval)

        let source = DispatchSource.makeTimerSource(queue: .main)
        if !hasDependencyWait, let earliestDelay, earliestDelay > pollInterval {
            source.schedule(deadline: .now() + earliestDelay, leeway: .seconds(2))
        } else {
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
        notifyChange()
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        DistributedNotificationCenter.default().postNotificationName(
            Self.distributedDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    nonisolated static func load(from url: URL) -> [ScheduledContinuation] {
        (try? read(from: url)) ?? []
    }

    nonisolated static func read(from url: URL) throws -> [ScheduledContinuation] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ScheduledContinuation].self, from: data)
    }

    nonisolated static func save(_ items: [ScheduledContinuation], to url: URL) {
        try? write(items, to: url)
    }

    nonisolated static func write(_ items: [ScheduledContinuation], to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: url, options: .atomic)
    }
}

private enum ScheduleEditError: LocalizedError {
    case noLongerPending
    case dependencyCycle
    case checkoutInUse

    var errorDescription: String? {
        switch self {
        case .noLongerPending: "This message is no longer pending."
        case .checkoutInUse: "Wait for the current shared-checkout turn to finish before editing this schedule."
        case .dependencyCycle: "Choose a dependency that does not depend on this message."
        }
    }
}

private extension ScheduledContinuation {
    var scheduleDependencies: [UUID] {
        var dependencies = [parentID].compactMap { $0 }
        if case let .sameThreadAs(id) = target { dependencies.append(id) }
        return dependencies
    }
}
