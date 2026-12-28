import CryptoKit
import Foundation

enum ScheduleCLI {
    struct BatchItemSpec: Codable {
        var alias: String?
        var providerID: String?
        var requestID: UUID?
        var targetType: String? // "t3Thread" | "t3NewThread" | "sameThreadAs" | "codexSession" | "t3Webhook"
        var threadID: String?
        var projectID: String?
        var projectName: String?
        var title: String?
        var sharedCheckout: Bool?
        var worktreeBase: String?
        var branch: String?
        var sameThreadAs: String? // UUID or "$alias"
        var webhookURL: String?
        var prompt: String
        var model: String?
        var thinkingLevel: String?
        var triggerType: String // "atTime" | "onQuotaReset" | "afterItem"
        var at: String? // ISO8601
        var repeatOnReset: Bool?
        var waitForQuota: Bool?
        var bufferSeconds: TimeInterval?
        var afterItem: String? // UUID or "$alias"
        var condition: String? // "sent" | "threadCompleted" | "threadSettled"
        var delaySeconds: TimeInterval?
        var cancelOnParentFailure: Bool?
        var isPaused: Bool?
    }

    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        guard let idx = arguments.firstIndex(of: "--schedule") else { return false }
        let args = Array(arguments.dropFirst(idx + 1))
        guard let subcommand = args.first else {
            printUsage()
            Foundation.exit(1)
        }
        let rest = Array(args.dropFirst())
        let wantsJSON = rest.contains("--json")
        let storageURL = flagValue("--storage", in: rest).map(URL.init(fileURLWithPath:))
            ?? ContinuationStore.defaultStorageURL()

        let threadID = ProcessInfo.processInfo.environment["T3CODE_THREAD_ID"]
        let here = rest.contains("--here")
        if here && (threadID == nil || threadID == "") {
            fputs("AgentTrace: --here requires a T3 Code chat\n", stderr)
            Foundation.exit(1)
        }
        var hereProvider = CodexAccountSelection.primaryID
        if here, subcommand != "doctor", let threadID {
            let routes = [CodexAccountSelection.primaryID, CodexAccountSelection.secondaryID]
                .map { ScheduleDoctor.inspect(provider: $0, thread: threadID) }
                .filter { $0.threadInstance != nil }
            guard routes.count == 1, let route = routes.first,
                  let instance = route.threadInstance, route.instances.contains(instance) else {
                fputs("AgentTrace: cannot uniquely match this thread to a Codex route. Run --schedule doctor --here --json.\n", stderr)
                Foundation.exit(1)
            }
            hereProvider = route.providerID
        }
        func readItems() -> [ScheduledContinuation] {
            do {
                return try ContinuationStore.read(from: storageURL)
            } catch {
                fputs("AgentTrace: could not read schedules: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        }
        func matchesChat(_ item: ScheduledContinuation) -> Bool {
            guard here, let threadID else { return true }
            return item.providerID == hereProvider
                && (item.resolvedThreadID == threadID || item.target == .t3Thread(id: threadID))
        }

        switch subcommand {
        case "migrate":
            guard rest.contains("--confirmed-quit") else {
                fputs("Quit all Agent Trace versions and pass --confirmed-quit.\n", stderr)
                Foundation.exit(1)
            }
            do {
                let count = try ScheduleDatabase.migrate(storageURL)
                printJSON(["migrated": count])
                Foundation.exit(0)
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        case "doctor": Foundation.exit(ScheduleDoctor.run(arguments: rest))
        case "projects":
            let projects = rest.contains("--secondary") ? T3CodeSessionSource.fetchSecondaryProjects()
                : T3CodeSessionSource.fetchProjects()
            if wantsJSON {
                let payload = projects.map { p in
                    ["id": p.id, "title": p.title, "workspaceRoot": p.workspaceRoot ?? ""]
                }
                printJSON(payload)
            } else {
                for p in projects {
                    print("\(p.id)\t\(p.title)\t\(p.workspaceRoot ?? "")")
                }
            }
            Foundation.exit(0)

        case "outcomes":
            printEncodableJSON(readItems().filter(matchesChat).map(RunReport.init))
            Foundation.exit(0)
        case "record-check":
            do {
                guard let raw = rest.first, let id = UUID(uuidString: raw),
                      let run = flagValue("--run", in: rest), let command = flagValue("--command", in: rest),
                      let commit = flagValue("--commit", in: rest),
                      let code = flagValue("--exit", in: rest).flatMap(Int.init),
                      let time = ISO8601Timestamp.date(from: flagValue("--at", in: rest)) else {
                    throw invalid("Supply schedule UUID, --run, --command, --commit, --exit and --at.")
                }
                let original = try QueuePersistence.read(url: storageURL)
                var items = original
                guard let index = items.firstIndex(where: { $0.id == id && matchesChat($0) }) else {
                    throw invalid("Schedule not found.")
                }
                try items[index].recordCheck(run: run, check: .init(command: command, commit: commit,
                                                                   exitStatus: code, checkedAt: time))
                try QueuePersistence.compareAndSwap(expected: original, updated: items, url: storageURL)
                notifyApp(storageURL)
                printEncodableJSON(RunReport(items[index]))
                Foundation.exit(0)
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        case "list":
            let items = readItems().filter(matchesChat)
            if wantsJSON {
                printEncodableJSON(items)
            } else {
                if items.isEmpty {
                    print("No scheduled messages.")
                } else {
                    for item in items {
                        print("\(item.id.uuidString)\t\(item.status)\t\(item.providerID)\t\(item.sessionTitle)\t\(item.prompt.prefix(60))")
                    }
                }
            }
            Foundation.exit(0)

        case "batch":
            guard let fileArg = flagValue("--file", in: rest) else {
                fputs("AgentTrace: --file <path|-> is required\n", stderr)
                Foundation.exit(1)
            }
            let data: Data
            if fileArg == "-" {
                data = FileHandle.standardInput.readDataToEndOfFile()
            } else {
                guard let loaded = try? Data(contentsOf: URL(fileURLWithPath: fileArg)) else {
                    fputs("AgentTrace: could not read \(fileArg)\n", stderr)
                    Foundation.exit(1)
                }
                data = loaded
            }
            guard var specs = try? JSONDecoder().decode([BatchItemSpec].self, from: data) else {
                fputs("AgentTrace: invalid batch JSON\n", stderr)
                Foundation.exit(1)
            }
            do {
                if here {
                    for index in specs.indices {
                        guard specs[index].providerID == nil || specs[index].providerID == hereProvider,
                              specs[index].targetType == nil || specs[index].targetType == "t3Thread",
                              specs[index].threadID == nil || specs[index].threadID == threadID else {
                            throw invalid("--here targets the current T3 thread and its account")
                        }
                        specs[index].providerID = hereProvider
                        specs[index].targetType = "t3Thread"
                        specs[index].threadID = threadID
                    }
                }
                if rest.contains("--dry-run") {
                    let entries = try applyLockedBatch(specs: specs, storageURL: storageURL, preview: true)
                    printJSON(entries.map { entry in
                        ["provider": entry.providerID, "target": entry.target.label,
                         "requiresQuota": entry.trigger.requiresQuota ? "yes" : "no",
                         "earliest": entry.trigger.fireAfter.map(ISO8601Timestamp.string(from:)) ?? "dependency",
                         "checkout": entry.sharedCheckout?.branch ?? "none"]
                    })
                    Foundation.exit(0)
                }
                let created = try applyBatch(specs: specs, storageURL: storageURL)
                if wantsJSON {
                    printEncodableJSON(created)
                } else {
                    for item in created {
                        print(item.id.uuidString)
                    }
                }
                Foundation.exit(0)
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }

        case "reconcile":
            do {
                guard let raw = rest.first, let id = UUID(uuidString: raw),
                      let run = flagValue("--run", in: rest), rest.contains("--confirmed-match") else {
                    throw invalid("Inspect T3 first, then supply the schedule ID, --run and --confirmed-match.")
                }
                let original = try QueuePersistence.read(url: storageURL)
                var items = original
                guard let index = items.firstIndex(where: { $0.id == id && matchesChat($0) }),
                      let claim = items[index].claim,
                      !items.contains(where: { $0.attempts.contains(where: { $0.runID == run }) }) else {
                    throw invalid("No unresolved claim or run already recorded.")
                }
                try claim.reconcile(&items[index], run: run, database: SharedCheckout.database(for: original[index].providerID))
                try QueuePersistence.compareAndSwap(expected: original, updated: items, url: storageURL)
                notifyApp(storageURL)
                printJSON(["schedule": id.uuidString, "run": run])
                Foundation.exit(0)
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        case "cancel":
            guard let rawID = rest.first(where: { !$0.hasPrefix("-") }), let id = UUID(uuidString: rawID) else {
                fputs("AgentTrace: valid UUID required\n", stderr)
                Foundation.exit(1)
            }
            let cascade = rest.contains("--cascade")
            let original = readItems()
            var items = original
            guard let i = items.firstIndex(where: { $0.id == id && $0.status == .pending && matchesChat($0) }) else {
                fputs("AgentTrace: pending item not found\n", stderr)
                Foundation.exit(1)
            }
            items[i].status = .cancelled
            items[i].completedAt = Date()
            if cascade {
                func cancelChildren(of parentID: UUID) {
                    for idx in items.indices where items[idx].status == .pending && items[idx].parentID == parentID {
                        items[idx].status = .cancelled
                        items[idx].completedAt = Date()
                        cancelChildren(of: items[idx].id)
                    }
                }
                cancelChildren(of: id)
            }
            do {
                try QueuePersistence.compareAndSwap(expected: original, updated: items, url: storageURL)
                notifyApp(storageURL)
                if wantsJSON { printEncodableJSON(items[i]) } else { print("Cancelled \(id.uuidString)") }
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
            Foundation.exit(0)

        case "release-checkout":
            guard rest.contains("--confirmed-idle"),
                  let rawID = rest.first(where: { !$0.hasPrefix("-") }),
                  let id = UUID(uuidString: rawID) else {
                fputs("Inspect the turn in T3 first, then pass its schedule UUID and --confirmed-idle.\n", stderr)
                Foundation.exit(1)
            }
            let original = readItems()
            var items = original
            guard let i = items.firstIndex(where: { $0.id == id && $0.holdsCheckout == true }) else {
                fputs("No shared checkout is held by that schedule.\n", stderr)
                Foundation.exit(1)
            }
            items[i].holdsCheckout = nil
            items[i].checkoutRunID = nil
            if items[i].status == .running {
                items[i].status = .failed("Dispatch outcome unknown. Checkout released manually.")
            }
            do { try QueuePersistence.compareAndSwap(expected: original, updated: items, url: storageURL) }
            catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
            notifyApp(storageURL)
            if wantsJSON { printEncodableJSON(items[i]) } else { print("Shared checkout released.") }
            Foundation.exit(0)

        case "pause", "resume", "reschedule":
            guard let rawID = rest.first(where: { !$0.hasPrefix("-") }), let id = UUID(uuidString: rawID) else {
                fputs("AgentTrace: valid UUID required\n", stderr)
                Foundation.exit(1)
            }
            let original = readItems()
            var items = original
            guard let i = items.firstIndex(where: { $0.id == id && $0.status == .pending && matchesChat($0) }) else {
                fputs("AgentTrace: pending item not found\n", stderr)
                Foundation.exit(1)
            }
            do {
                if subcommand == "reschedule" {
                    guard let raw = flagValue("--at", in: rest),
                          let date = ISO8601Timestamp.date(from: raw), date > Date() else {
                        throw invalid("reschedule requires a future ISO8601 --at date")
                    }
                    guard items[i].holdsCheckout != true else {
                        throw invalid("Wait for the shared-checkout run to finish before rescheduling")
                    }
                    let waitForQuota: Bool
                    if case let .atTime(_, previous) = items[i].trigger {
                        waitForQuota = previous
                    } else {
                        waitForQuota = false
                    }
                    items[i].scheduledFor = date
                    items[i].trigger = .atTime(date, waitForQuota: waitForQuota)
                } else {
                    items[i].isPaused = (subcommand == "pause")
                }
                try QueuePersistence.compareAndSwap(expected: original, updated: items, url: storageURL)
                notifyApp(storageURL)
                if wantsJSON {
                    printEncodableJSON(items[i])
                } else {
                    let action = ["pause": "Paused", "resume": "Resumed", "reschedule": "Rescheduled"]
                    print("\(action[subcommand] ?? subcommand) \(id.uuidString)")
                }
            } catch {
                fputs("AgentTrace: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
            Foundation.exit(0)

        default:
            printUsage()
            Foundation.exit(1)
        }
    }

    static func applyBatch(specs: [BatchItemSpec], storageURL: URL) throws -> [ScheduledContinuation] {
        try QueuePersistence.locked(storageURL) {
            try applyLockedBatch(specs: specs, storageURL: storageURL)
        }
    }

    private static func applyLockedBatch(specs: [BatchItemSpec], storageURL: URL, preview: Bool = false) throws -> [ScheduledContinuation] {
        var existing = try ContinuationStore.read(from: storageURL)
        var aliasMap: [String: UUID] = [:]
        var created: [ScheduledContinuation] = []

        // Pre-assign UUIDs so aliases can be resolved in order.
        let ids = specs.map { $0.requestID ?? UUID() }
        guard Set(ids).count == ids.count else {
            throw invalid("Duplicate requestID in batch")
        }
        for (i, spec) in specs.enumerated() {
            if let alias = spec.alias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
                guard aliasMap[alias] == nil else { throw invalid("Duplicate batch alias") }
                aliasMap[alias] = ids[i]
            }
        }

        func resolveID(_ raw: String?) -> UUID? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            if raw.hasPrefix("$") {
                return aliasMap[String(raw.dropFirst())]
            }
            return UUID(uuidString: raw)
        }

        for (i, spec) in specs.enumerated() {
            let providerID = spec.providerID ?? "codex"
            guard !spec.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw invalid("A message is required")
            }
            let target: ContinuationTarget
            let sessionTitle: String
            switch spec.targetType {
            case "t3Thread":
                guard let threadID = spec.threadID, !threadID.isEmpty else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing threadID for t3Thread"])
                }
                target = .t3Thread(id: threadID)
                sessionTitle = spec.title ?? threadID
            case "t3NewThread":
                guard let projectID = spec.projectID, !projectID.isEmpty else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing projectID for t3NewThread"])
                }
                let pName = spec.projectName ?? projectID
                target = .t3NewThread(
                    projectID: projectID,
                    projectName: pName,
                    title: spec.title,
                    worktreeBase: spec.worktreeBase,
                    branch: spec.branch
                )
                sessionTitle = spec.title ?? "New thread (\(pName))"
            case "sameThreadAs":
                guard let parentID = resolveID(spec.sameThreadAs) else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid sameThreadAs reference"])
                }
                target = .sameThreadAs(parentItemID: parentID)
                sessionTitle = spec.title ?? "Same thread"
            case "codexSession":
                guard let threadID = spec.threadID, !threadID.isEmpty else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing threadID for codexSession"])
                }
                target = .codexSession(id: threadID)
                sessionTitle = spec.title ?? threadID
            case "t3Webhook":
                guard let url = spec.webhookURL, !url.isEmpty else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing webhookURL for t3Webhook"])
                }
                target = .t3Webhook(url: url)
                sessionTitle = spec.title ?? "T3 Webhook"
            default:
                throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown targetType: \(spec.targetType ?? "")"])
            }

            var normalized = spec
            normalized.alias = nil
            normalized.providerID = providerID
            normalized.afterItem = resolveID(spec.afterItem)?.uuidString ?? spec.afterItem
            normalized.sameThreadAs = resolveID(spec.sameThreadAs)?.uuidString ?? spec.sameThreadAs
            normalized.isPaused = spec.isPaused ?? false
            normalized.repeatOnReset = spec.repeatOnReset ?? false
            normalized.sharedCheckout = spec.sharedCheckout ?? false
            normalized.waitForQuota = spec.waitForQuota ?? false
            normalized.cancelOnParentFailure = spec.cancelOnParentFailure ?? true
            normalized.bufferSeconds = spec.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds
            if let raw = spec.at {
                guard let date = ISO8601Timestamp.date(from: raw) else { throw invalid("Invalid ISO8601 date") }
                normalized.at = ISO8601Timestamp.string(from: date)
            }
            guard (spec.delaySeconds ?? 0) >= 0, (spec.bufferSeconds ?? 0) >= 0 else {
                throw invalid("Schedule delays cannot be negative")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let fingerprint = Data(SHA256.hash(data: try encoder.encode(normalized))).base64EncodedString()
            if let saved = existing.first(where: { $0.id == ids[i] }) {
                guard saved.requestFingerprint == fingerprint else {
                    throw invalid("requestID already belongs to a different message")
                }
                created.append(saved)
                continue
            }

            let trigger: ScheduleTrigger
            let scheduledDate: Date
            switch spec.triggerType {
            case "atTime":
                guard let raw = spec.at, let date = ISO8601Timestamp.date(from: raw) else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid or missing ISO8601 'at' for atTime"])
                }
                trigger = .atTime(date, waitForQuota: spec.waitForQuota ?? false)
                scheduledDate = date
            case "strictReset":
                guard let at = spec.at, let date = ISO8601Timestamp.date(from: at) else {
                    throw invalid("strictReset requires a known reset date")
                }
                scheduledDate = date.addingTimeInterval(spec.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds)
                trigger = .atTime(scheduledDate, waitForQuota: true)
            case "onQuotaReset":
                let date = spec.at.flatMap(ISO8601Timestamp.date(from:)) ?? Date()
                trigger = .onQuotaReset(resetsAt: date, bufferSeconds: spec.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds)
                scheduledDate = date
            case "afterItem":
                guard let parentID = resolveID(spec.afterItem), parentID != ids[i],
                      ids.contains(parentID) || existing.contains(where: { $0.id == parentID }) else {
                    throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid afterItem reference"])
                }
                guard let cond = DependencyCondition(rawValue: spec.condition ?? "threadCompleted") else {
                    throw invalid("Unknown dependency condition")
                }
                trigger = .afterItem(parentID: parentID, condition: cond, delaySeconds: spec.delaySeconds ?? 0)
                scheduledDate = Date()
            default:
                throw NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown triggerType: \(spec.triggerType)"])
            }

            let binding = try CodexAccountSelection.secondaryT3Binding(for: providerID, target: target)
            var item = ScheduledContinuation(
                id: ids[i],
                providerID: providerID,
                codexIdentity: binding?.identity ?? CodexAccountSelection.identityKey(for: providerID),
                t3EnvironmentID: binding?.id ?? CodexAccountSelection.primaryEnvironment(for: providerID, target: target),
                target: target,
                sessionTitle: sessionTitle,
                prompt: spec.prompt,
                model: spec.model,
                thinkingLevel: spec.thinkingLevel,
                repeatOnReset: spec.repeatOnReset ?? false,
                scheduledFor: scheduledDate,
                bufferSeconds: spec.bufferSeconds ?? ScheduledContinuation.defaultBufferSeconds,
                trigger: trigger,
                cancelOnParentFailure: spec.cancelOnParentFailure ?? true,
                isPaused: spec.isPaused ?? false
            )
            if spec.sharedCheckout == true {
                guard case let .t3NewThread(projectID, _, _, nil, nil) = target else {
                    throw ContinuationRunnerError.codexRouting("A shared checkout needs a T3 project and cannot specify worktreeBase or branch.")
                }
                item.sharedCheckout = try SharedCheckout.bind(projectID: projectID, providerID: providerID)
            }
            item.requestFingerprint = fingerprint
            created.append(item)
        }

        let newItems = created.filter { item in !existing.contains(where: { $0.id == item.id }) }
        if !newItems.isEmpty {
            existing.append(contentsOf: newItems)
            try QueuePersistence.validate(existing)
            if preview { return created }
            try ContinuationStore.write(existing, to: storageURL)
            notifyApp(storageURL)
        }
        return created
    }

    static func invalid(_ message: String) -> NSError {
        NSError(domain: "ScheduleCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func notifyApp(_ storageURL: URL) {
        guard storageURL.standardizedFileURL == ContinuationStore.defaultStorageURL().standardizedFileURL else { return }
        DistributedNotificationCenter.default().postNotificationName(
            ContinuationStore.distributedDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func printJSON(_ value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return }
        print(text)
    }

    private static func printEncodableJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8)
        else { return }
        print(text)
    }

    private static func printUsage() {
        fputs("""
        Usage: AgentTrace --schedule <command> [options]
          projects [--secondary] [--json]
          migrate --confirmed-quit
          doctor [--here] [--json]
          outcomes [--here] [--json]
          record-check <uuid> --run <id> --command <label> --commit <sha> --exit <code> --at <date>
          list [--here] [--json]
          reconcile <uuid> --run <run-id> --confirmed-match
          batch --file <path|-> [--dry-run] [--here] [--json]
          pause <uuid> [--here] [--json]
          resume <uuid> [--here] [--json]
          reschedule <uuid> --at <ISO8601> [--here] [--json]
          release-checkout <uuid> --confirmed-idle [--json]
          cancel <uuid> [--cascade] [--here] [--json]
        """, stderr)
    }
}
