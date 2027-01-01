import AppKit
import Foundation
import Testing
@testable import AgentTrace

@Suite("Scheduled Continuations")
struct ContinuationTests {
    private actor MockRunner: ContinuationRunner {
        var sent: [ScheduledContinuation] = []
        var shouldFail = false

        func setShouldFail(_ value: Bool) {
            shouldFail = value
        }

        func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
            if shouldFail {
                throw ContinuationRunnerError.commandFailed("mock", exitCode: 1, stderr: "boom")
            }
            sent.append(continuation)
            return ContinuationDispatchResult(threadID: ContinuationPolicy.threadIDFromTarget(continuation.target),
                                              runID: continuation.sharedCheckout == nil ? nil : continuation.id.uuidString)
        }

        func sentIDs() -> [UUID] {
            sent.map(\.id)
        }

        func sentTargets() -> [ContinuationTarget] {
            sent.map(\.target)
        }
    }

    private func tempStorageURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-trace-continuation-tests-\(UUID().uuidString)")
            .appendingPathComponent("continuations.json")
    }

    @Test
    func startsMissingSecondaryRuntimeAndReusesItWhenReady() async throws {
        let directory = tempStorageURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("t3")
        let script = directory.appendingPathComponent("serve.sh")
        try """
        #!/bin/sh
        [ "$1 $2 $3" = "mcp url --base-dir" ] || exit 2
        [ -f "$0.ready" ] && exit 0
        printf 'No running T3 Code server uses %s. Start T3 Code, then retry.\n' "$4" >&2
        exit 1
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        try """
        [ "$1" = serve ] || exit 2
        printf 'started\n' >> "$AGENT_TRACE_T3_CLI.ready"
        """.write(to: script, atomically: true, encoding: .utf8)

        for _ in 0..<2 {
            try await DefaultContinuationRunner.ensureSecondaryRuntime(
                executable: cli.path, home: directory.path, script: script, verifyIdentity: {}
            )
        }
        #expect(try String(contentsOf: cli.appendingPathExtension("ready"), encoding: .utf8) == "started\n")
    }

    @Test @MainActor
    func repeatingSchedulesOnlyRearmForConfirmedUsageLimits() async throws {
        let storage = tempStorageURL()
        let root = storage.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = root.appendingPathComponent("statev2.sqlite").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db, """
        CREATE TABLE orchestration_v2_projection_runs(run_id, status, thread_id);
        CREATE TABLE orchestration_v2_projection_subagents(thread_id, status, completion_delivery_state);
        CREATE TABLE orchestration_v2_projection_turn_items(run_id, type, ordinal, payload_json);
        INSERT INTO orchestration_v2_projection_runs VALUES
          ('success','completed','a'),('quota','failed','b'),
          ('other','failed','c'),('running','running','d');
        INSERT INTO orchestration_v2_projection_turn_items VALUES
          ('success','error',1,'{"failure":{"class":"usage_limit"}}'),
          ('quota','error',1,'{"failure":{"class":"usage_limit"}}'),
          ('other','error',1,'{"failure":{"class":"usage_limit"}}'),
          ('other','error',2,'{"failure":{"class":"provider_error"}}');
        """]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)

        let now = Date()
        let jobs = ["success", "quota", "other", "running"].map { runID in
            let target: ContinuationTarget = runID == "quota"
                ? .t3NewThread(projectID: "project", projectName: "Project")
                : .t3Thread(id: runID)
            var item = ScheduledContinuation(providerID: "codex", target: target,
                sessionTitle: runID, repeatOnReset: true, resolvedThreadID: "original-thread", sentCount: 1)
            item.checkoutRunID = runID
            return item
        }
        ContinuationStore.save(jobs, to: storage)
        let runner = MockRunner()
        let store = ContinuationStore(storageURL: storage, runner: runner, checkoutDatabase: { _ in db })
        await store.evaluateDue(now: now)
        #expect(store.items[0].status == .sent)
        #expect(store.items[1].status == .pending)
        #expect(store.items[1].quotaRetryConfirmed == true)
        #expect(store.items[1].scheduledFor > now)
        #expect(store.items[2].status == .failed("T3 run ended with status: failed."))
        #expect(store.items[3].checkoutRunID == "running")
        #expect(await runner.sentIDs().isEmpty)
        await store.evaluateDue(now: now.addingTimeInterval(6 * 60 * 60), usageProvider: { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: nil))
        })
        #expect(await runner.sentTargets() == [.t3Thread(id: "original-thread")])
    }

    @Test @MainActor
    func sharedCheckoutWaitsForExactRunAndPausesAfterBranchChange() async throws {
        let storage = tempStorageURL()
        let root = storage.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        func run(_ executable: String, _ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        let checkout = root.appendingPathComponent("feature")
        let other = root.appendingPathComponent("other")
        for folder in [checkout, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try run("/usr/bin/git", ["-C", folder.path, "init", "-q", "-b", "feature"])
        }
        try "environment-test".write(to: root.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let db = root.appendingPathComponent("statev2.sqlite").path
        let now = Date()
        func job(_ account: String, _ project: String, _ folder: URL) throws -> ScheduledContinuation {
            var item = ScheduledContinuation(providerID: account, target: .t3NewThread(projectID: project, projectName: project),
                sessionTitle: project, trigger: .atTime(now, waitForQuota: false))
            item.sharedCheckout = SharedCheckout(path: SharedCheckout.canonical(folder.path), branch: "feature",
                environmentID: "environment-test", gitDirectoryID: try #require(SharedCheckout.gitDirectoryID(at: folder.path)))
            return item
        }
        let first = try job("codex", "a", checkout)
        let second = try job("codex-secondary", "b", checkout)
        let third = try job("codex", "c", other)
        try run("/usr/bin/sqlite3", [db, """
        CREATE TABLE projection_projects(project_id, title, workspace_root, deleted_at);
        INSERT INTO projection_projects VALUES ('a','a','\(checkout.path)',NULL),('b','b','\(checkout.path)',NULL),('c','c','\(other.path)',NULL);
        CREATE TABLE orchestration_v2_projection_runs(run_id, status, thread_id);
        CREATE TABLE orchestration_v2_projection_subagents(thread_id, status, completion_delivery_state);
        INSERT INTO orchestration_v2_projection_runs VALUES ('unrelated','completed','thread');
        """])
        ContinuationStore.save([first, second, third], to: storage)
        let runner = MockRunner()
        let store = ContinuationStore(storageURL: storage, runner: runner, checkoutDatabase: { _ in db })
        await store.evaluateDue(now: now)
        #expect(await runner.sentIDs() == [first.id, third.id])
        let restarted = ContinuationStore(storageURL: storage, runner: runner, checkoutDatabase: { _ in db })
        await restarted.evaluateDue(now: now)
        #expect(await runner.sentIDs() == [first.id, third.id])
        try run("/usr/bin/sqlite3", [db, """
        INSERT INTO orchestration_v2_projection_runs VALUES ('\(first.id.uuidString)','completed','thread');
        """])
        try run("/usr/bin/git", ["-C", checkout.path, "symbolic-ref", "HEAD", "refs/heads/other"])
        await restarted.evaluateDue(now: now)
        #expect(restarted.items.first { $0.id == second.id }?.isPaused == true)
        #expect(await runner.sentIDs() == [first.id, third.id])
        try run("/usr/bin/git", ["-C", checkout.path, "symbolic-ref", "HEAD", "refs/heads/feature"])
        restarted.resume(id: second.id)
        await restarted.evaluateDue(now: now)
        #expect(await runner.sentIDs() == [first.id, third.id, second.id])
    }

    @Test @MainActor
    func scheduleSearchSelectsDisplayedSessionInScrolledWindow() throws {
        let alert = NSAlert()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 210))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 176, width: 320, height: 26))
        let search = NSSearchField(frame: NSRect(x: 0, y: 146, width: 320, height: 24))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
        let table = MenuViewController.SessionResultsTable(frame: scroll.bounds)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Target")))
        table.headerView = nil
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        for view in [popup, search, scroll] as [NSView] { container.addSubview(view) }
        alert.accessoryView = container
        let initial = MenuViewController.ResumeTargetChoice(.codexSession(id: "other", title: "Other", accountID: "codex"))
        popup.select(initial.add(to: popup, title: "Codex: Other", at: 0))
        let sessions: [MenuViewController.CodexSessionEntry] = (0..<24).map {
            ("session-\($0)", "Same title", "", "codex", "Codex")
        }
        // Keep the accessory's fixed layout while the production handler updates the alert.
        let stack = NSStackView(views: [NSView(frame: container.bounds)])
        stack.setFrameSize(container.frame.size)
        let handler = MenuViewController.PopupVisibilityHandler(
            popup: popup, tableView: table, resultsScroll: scroll, searchField: search,
            customIDField: NSTextField(), stack: stack, container: container,
            allT3: [], allCodex: sessions
        )
        table.dataSource = handler
        table.delegate = handler
        table.pickRow = { [weak handler] row in handler?.pickResult(at: row) }
        search.delegate = handler
        search.stringValue = "same"
        alert.layout()
        let window = alert.window
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.makeFirstResponder(search)
        handler.rebuildResults()
        search.stringValue = "same title"
        handler.rebuildResults()
        table.scrollRowToVisible(17)
        let row = table.rect(ofRow: 17)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        #expect(handler.pickResult(for: click))
        #expect(handler.selectedChoice?.searchKey == "codex:codex:session-17")
        #expect(popup.titleOfSelectedItem == handler.rows[17].label)
        #expect(search.stringValue.isEmpty)
    }

    @Test @MainActor
    func scheduleSearchSelectsThreadIDWhenTwoResultsHaveTheSameTitle() throws {
        let popup = NSPopUpButton()
        let table = MenuViewController.SessionResultsTable(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Target")))
        let search = NSSearchField(string: "same title")
        let handler = MenuViewController.PopupVisibilityHandler(
            popup: popup, tableView: table, resultsScroll: NSScrollView(), searchField: search,
            customIDField: NSTextField(), stack: NSStackView(), container: NSView(),
            allT3: [], allCodex: [("first", "Same title", "", "codex", "Codex"), ("second", "Same title", "", "codex-secondary", "Codex")]
        )
        let initialChoice = MenuViewController.ResumeTargetChoice(.codexSession(id: "first", title: "Same title", accountID: "codex"))
        initialChoice.add(to: popup, title: "Codex: Same title", at: 0)
        popup.selectItem(at: 0)
        table.dataSource = handler
        table.delegate = handler
        handler.rebuildResults()
        #expect(handler.rows[0].label != handler.rows[1].label)
        table.pickRow = { [weak handler] row in handler?.pickResult(at: row) }
        let secondRow = table.rect(ofRow: 1)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: table.convert(NSPoint(x: secondRow.midX, y: secondRow.midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        table.mouseDown(with: click)
        #expect(handler.selectedChoice?.searchKey == "codex:codex-secondary:second")
        #expect(search.stringValue.isEmpty)

        popup.addItem(withTitle: "Recent sessions…")
        popup.select(popup.lastItem)
        handler.targetChanged()
        #expect(handler.selectedChoice?.searchKey == "codex:codex-secondary:second")
        #expect(!handler.resultsScroll.isHidden)
        let firstRow = table.rect(ofRow: 0)
        let recentClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: table.convert(NSPoint(x: firstRow.midX, y: firstRow.midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1
        ))
        table.mouseDown(with: recentClick)
        #expect(handler.selectedChoice?.searchKey == "codex:codex:first")
        #expect(handler.resultsScroll.isHidden)
    }

    @Test @MainActor
    func editingPreservesDependenciesAndBatchItemsDispatchSeparately() async throws {
        let storage = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let runner = MockRunner()
        let store = ContinuationStore(storageURL: storage, runner: runner)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let target = ContinuationTarget.t3NewThread(projectID: "project", projectName: "Project")
        let first = ScheduledContinuation(providerID: "codex", target: target, sessionTitle: "First",
                                          trigger: .atTime(now.addingTimeInterval(3600)))
        let second = ScheduledContinuation(providerID: "codex-secondary", target: target, sessionTitle: "Second",
                                           trigger: .atTime(now))
        let child = ScheduledContinuation(providerID: "codex", target: target, sessionTitle: "Child",
                                          trigger: .afterItem(parentID: first.id, condition: .sent))
        try store.saveScheduledMessages([first, second, child], editing: nil)
        var edit = first
        edit.trigger = .afterItem(parentID: child.id, condition: .sent)
        #expect(throws: (any Error).self) { try store.saveScheduledMessages([edit], editing: first.id) }
        edit.trigger = .atTime(now)
        edit.scheduledFor = now
        edit.prompt = "Edited"
        try store.saveScheduledMessages([edit], editing: first.id)
        let reloaded = ContinuationStore.load(from: storage)
        #expect(reloaded.map(\.id) == [first.id, second.id, child.id])
        #expect(reloaded.first?.prompt == "Edited")
        #expect(reloaded.last?.parentID == first.id)
        await store.evaluateDue(now: now)
        #expect(Set(await runner.sentIDs()) == Set([first.id, second.id]))
        #expect(throws: (any Error).self) { try store.saveScheduledMessages([edit], editing: first.id) }
    }

    @Test func secondaryCodexAcceptsUnrelatedT3Providers() throws {
        let directory = tempStorageURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settingsURL = directory.appendingPathComponent("settings.json")

        func routes(instances: [String: Any]) throws -> [String] {
            let data = try JSONSerialization.data(withJSONObject: ["providerInstances": instances])
            try data.write(to: settingsURL)
            return CodexAccountSelection.t3Instances(for: "codex-secondary", settingsURL: settingsURL)
        }

        let standard = ["driver": "codex", "config": ["homePath": "~/.codex_secondary"]] as [String: Any]
        let other = ["driver": "opencode"]
        #expect(try routes(instances: ["codex": standard, "opencode": other]) == ["codex"])
        #expect(try routes(instances: ["codex": standard, "other-codex": standard]).isEmpty)

        let custom = [
            "driver": "codex",
            "config": ["homePath": "~/.codex_secondary", "binaryPath": "/custom/codex"]
        ] as [String: Any]
        #expect(try routes(instances: ["codex": custom, "opencode": other]).isEmpty)
    }

    @Test
    func codexThreadStartSelectsAccountWithoutExplicitModel() async throws {
        let directory = tempStorageURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("t3")
        let script = """
        #!/bin/sh
        [ "$1 $2 $3 $4 $5 $6 $8" = 'thread start project - --json --provider --model' ] || exit 1
        [ -n "$9" ] || exit 1
        cat > "$0.$7"
        printf '{"threadId":"%s"}' "$7"
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let instances: [String: Any] = [
            "codex": ["driver": "codex", "config": ["homePath": CodexAuth.homeURL().path]],
            "codex-disabled": ["driver": "codex", "enabled": false, "config": ["homePath": "~/.codex_secondary"]],
            "work-instance": ["driver": "codex", "config": ["shadowHomePath": "~/.codex_secondary"]]
        ]
        let routes = [
            "codex": CodexAccountSelection.t3Instances(for: "codex", settingsInstances: instances),
            "codex-secondary": CodexAccountSelection.t3Instances(for: "codex-secondary", settingsInstances: instances)
        ]
        let runner = DefaultContinuationRunner(t3Executable: { cli.path }, codexT3Instances: { routes[$0] ?? [] },
                                               secondaryT3Binding: { _, _ in nil })
        for (provider, instance) in [("codex", "codex"), ("codex-secondary", "work-instance")] {
            let item = ScheduledContinuation(providerID: provider,
                target: .t3NewThread(projectID: "project", projectName: "Project"),
                sessionTitle: "New thread", prompt: provider)
            let result = try await runner.send(item)
            #expect(result.threadID == instance)
            #expect(try String(contentsOf: cli.appendingPathExtension(instance), encoding: .utf8) == provider)
        }
    }

    @Test
    func secondaryT3RoutesStartAndSendAndRejectsChangedBinding() async throws {
        let directory = tempStorageURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("t3")
        let script = """
        #!/bin/sh
        command=$2
        while [ "$#" -gt 0 ] && [ "$1" != '--base-dir' ]; do shift; done
        [ "$2" = "$HOME/.t3-secondary" ] || exit 11
        case "$command" in
            start) cat > "$0.start"; printf '{"threadId":"thread-b"}' ;;
            configure) printf '{"instanceId":"codex","model":"gpt-6.2-sol"}' ;;
            send) cat > "$0.send" ;;
            *) exit 12 ;;
        esac
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let runner = DefaultContinuationRunner(t3Executable: { cli.path }, t3Token: { "primary-token" },
            codexT3Instances: { _ in ["codex"] }, secondaryT3Binding: { _, _ in ("env-b", "login-b") }, questionState: { _, _ in false })
        func job(_ target: ContinuationTarget, environment: String?) -> ScheduledContinuation {
            ScheduledContinuation(providerID: "codex-secondary", codexIdentity: "login-b",
                t3EnvironmentID: environment, target: target, sessionTitle: "Secondary", prompt: "Hello")
        }
        let start = job(.t3NewThread(projectID: "project-b", projectName: "Project"), environment: "env-b")
        let restored = try JSONDecoder().decode(ScheduledContinuation.self, from: JSONEncoder().encode(start))
        #expect(try await runner.send(restored).threadID == "thread-b")
        #expect(try await runner.send(job(.t3Thread(id: "thread-b"), environment: "env-b")).threadID == "thread-b")
        for command in ["start", "send"] {
            #expect(try String(contentsOf: cli.appendingPathExtension(command), encoding: .utf8) == "Hello")
        }
        await #expect(throws: ContinuationRunnerError.self) {
            try await runner.send(job(.t3Thread(id: "thread-b"), environment: "different-environment"))
        }
    }

    @Test("ContinuationPolicy fires onQuotaReset as soon as usage is unblocked, while repeating waits for next reset+buffer")
    func policyReadiness() {
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)
        let item = ScheduledContinuation(
            providerID: "codex",
            target: .t3Thread(id: "t-1"),
            sessionTitle: "Fix tests",
            scheduledFor: resetAt,
            bufferSeconds: 60
        )

        let blocked = ProviderUsage(fiveHour: UsageWindow(usedPercent: 100, resetsAt: resetAt))
        let nearlyExhausted = ProviderUsage(fiveHour: UsageWindow(usedPercent: 99, resetsAt: resetAt))
        let unblocked = ProviderUsage(fiveHour: UsageWindow(usedPercent: 12, resetsAt: resetAt.addingTimeInterval(18_000)))

        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(-600), usage: unblocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(-600), usage: nearlyExhausted))
        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(60), usage: nearlyExhausted))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: blocked))
        #expect(!ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(120), usage: nil))
        #expect(ContinuationPolicy.isReady(item, now: resetAt.addingTimeInterval(60), usage: unblocked))

        var repeating = item
        repeating.repeatOnReset = true
        repeating.sentCount = 1
        #expect(!ContinuationPolicy.isReady(repeating, now: resetAt, usage: unblocked))
        #expect(!ContinuationPolicy.isReady(repeating, now: resetAt.addingTimeInterval(59), usage: unblocked))
        #expect(ContinuationPolicy.isReady(repeating, now: resetAt.addingTimeInterval(60), usage: unblocked))

        var cancelled = item
        cancelled.status = .cancelled
        #expect(!ContinuationPolicy.isReady(cancelled, now: resetAt.addingTimeInterval(120), usage: unblocked))
    }

    @Test("ContinuationStore persists, replaces pending items, cancels, and fires when ready")
    @MainActor
    func storeLifecycleAndDispatch() async {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let runner = MockRunner()
        let store = ContinuationStore(storageURL: url, runner: runner)
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)

        let first = store.schedule(
            providerID: "codex",
            target: .codexSession(id: "s-1"),
            sessionTitle: "Session 1",
            prompt: "Old prompt",
            resetsAt: resetAt
        )
        let replacement = store.schedule(
            providerID: "codex",
            target: .codexSession(id: "s-1"),
            sessionTitle: "Session 1",
            prompt: "New prompt",
            resetsAt: resetAt,
            replaceExisting: true
        )

        #expect(store.pendingItems.count == 1)
        #expect(store.pendingItems.first?.id == replacement.id)
        #expect(store.pendingItems.first?.id != first.id)
        #expect(store.pendingContinuation(for: "s-1")?.prompt == "New prompt")

        // Reload from disk to confirm persistence.
        let reloaded = ContinuationStore(storageURL: url, runner: runner)
        #expect(reloaded.pendingItems.count == 1)
        #expect(reloaded.pendingItems.first?.prompt == "New prompt")

        // Blocked usage should not fire.
        await reloaded.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 100, resetsAt: resetAt))
        }
        #expect(await runner.sentIDs().isEmpty)

        // Unblocked usage past buffer fires.
        await reloaded.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: resetAt.addingTimeInterval(18_000)))
        }
        #expect(await runner.sentIDs() == [replacement.id])
        #expect(reloaded.pendingItems.isEmpty)
        #expect(reloaded.items.first?.status == .sent)
    }

    @Test("T3 sends a due Gemini prompt through the local CLI without an MCP token")
    @MainActor
    func localT3Send() async throws {
        let url = tempStorageURL()
        let directory = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("t3")
        let script = """
        #!/bin/sh
        [ "$#" = 5 ] && [ "$5" = --json ] && [ "$1" = thread ] && [ "$2" = send ] && [ "$3" = t-3 ] && [ "$4" = - ] || exit 1
        cat > "$0.prompt"
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let runner = DefaultContinuationRunner(t3Executable: { cli.path }, t3Token: { "  " }, questionState: { _, _ in false })
        let store = ContinuationStore(storageURL: url, runner: runner)
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let prompt = "--continue\nReview 'Gemini' & $PATH"
        store.schedule(providerID: "antigravity", target: .t3Thread(id: "t-3"),
                       sessionTitle: "Gemini", prompt: prompt, resetsAt: reset)
        await store.evaluateDue(now: reset.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: reset.addingTimeInterval(18_000)))
        }
        #expect(store.items.first?.status == .sent)
        #expect(try String(contentsOf: cli.appendingPathExtension("prompt"), encoding: .utf8) == prompt)
    }

    @Test("ContinuationStore records failure when runner throws")
    @MainActor
    func runnerFailure() async {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let runner = MockRunner()
        await runner.setShouldFail(true)
        let store = ContinuationStore(storageURL: url, runner: runner)
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)

        let entry = store.schedule(
            providerID: "codex",
            target: .t3Thread(id: "t-2"),
            sessionTitle: "Thread 2",
            resetsAt: resetAt
        )

        await store.evaluateDue(now: resetAt.addingTimeInterval(120)) { _ in
            ProviderUsage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: resetAt.addingTimeInterval(18_000)))
        }
        #expect(store.pendingItems.isEmpty)
        if case let .failed(message) = store.items.first(where: { $0.id == entry.id })?.status {
            #expect(message.contains("boom"))
        } else {
            Issue.record("Expected failed status")
        }
    }

    @Test("Chained new thread + sameThreadAs + afterItem(.threadCompleted) dispatches in order")
    @MainActor
    func chainedNewThreadAndSameThread() async {
        final class RecordingRunner: ContinuationRunner, @unchecked Sendable {
            private let lock = NSLock()
            var dispatched: [ScheduledContinuation] = []

            func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
                lock.withLock { dispatched.append(continuation) }
                if case .t3NewThread = continuation.target {
                    return ContinuationDispatchResult(threadID: "new-thread-99", runID: "run-99")
                }
                return ContinuationDispatchResult(threadID: ContinuationPolicy.threadIDFromTarget(continuation.target))
            }
        }

        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let runner = RecordingRunner()
        let store = ContinuationStore(storageURL: url, runner: runner)

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let first = store.schedule(
            providerID: "codex",
            target: .t3NewThread(projectID: "proj-1", projectName: "agent-trace", title: "Step 1"),
            sessionTitle: "Step 1",
            prompt: "Run step 1",
            trigger: .atTime(t0, waitForQuota: false)
        )
        let second = store.schedule(
            providerID: "codex",
            target: .sameThreadAs(parentItemID: first.id),
            sessionTitle: "Step 2",
            prompt: "Run step 2",
            trigger: .afterItem(parentID: first.id, condition: .threadCompleted, delaySeconds: 0)
        )

        #expect(store.hasCycle(adding: second.id, for: first.id))
        #expect(!store.hasCycle(adding: first.id, for: second.id))

        // Before t0: nothing fires.
        await store.evaluateDue(now: t0.addingTimeInterval(-10), sessionsOverride: [])
        #expect(runner.dispatched.isEmpty)

        // At t0: step 1 fires and resolves thread ID.
        await store.evaluateDue(now: t0, sessionsOverride: [])
        #expect(runner.dispatched.count == 1)
        #expect(store.items.first(where: { $0.id == first.id })?.resolvedThreadID == "new-thread-99")

        // Thread still working: step 2 waits.
        let working = AgentSession(
            id: "new-thread-99", providerID: "codex", model: nil, projectID: "proj-1",
            projectName: "agent-trace", title: "Step 1", state: .working,
            startedAt: t0, updatedAt: t0.addingTimeInterval(5), openURL: nil, isSubagent: false
        )
        await store.evaluateDue(now: t0.addingTimeInterval(10), sessionsOverride: [working])
        #expect(runner.dispatched.count == 1)

        // An unrelated completion cannot release this dependency.

        let completed = AgentSession(
            id: "new-thread-99", providerID: "codex", model: nil, projectID: "proj-1",
            projectName: "agent-trace", title: "Step 1", state: .completed,
            startedAt: t0, updatedAt: t0.addingTimeInterval(20), openURL: nil, isSubagent: false
        )
        await store.evaluateDue(now: t0.addingTimeInterval(25), sessionsOverride: [completed])
        #expect(runner.dispatched.count == 1)
        var saved = store.items
        guard saved.first?.attempts.first?.runID == "run-99" else {
            Issue.record("Expected exact receipt")
            return
        }
        saved[0].attempts[0].outcome = "completed"
        saved[0].attempts[0].endedAt = t0.addingTimeInterval(20)
        saved[0].checkoutRunID = nil
        ContinuationStore.save(saved, to: url)
        store.reloadFromDisk()
        await store.evaluateDue(now: t0.addingTimeInterval(31), sessionsOverride: [])
        #expect(runner.dispatched.count == 2)
        if case let .t3Thread(id) = runner.dispatched.last?.target {
            #expect(id == "new-thread-99")
        } else {
            Issue.record("Expected resolved .t3Thread target for step 2")
        }
    }

    @Test("A retried chat submission returns the saved schedule")
    func cliChatRetry() throws {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let requestID = UUID()
        let spec = ScheduleCLI.BatchItemSpec(
            requestID: requestID,
            targetType: "t3Thread",
            threadID: "chat-thread",
            prompt: "Review deployment logs",
            triggerType: "atTime",
            at: "2027-01-05T09:00:00-06:00"
        )
        let first = try ScheduleCLI.applyBatch(specs: [spec], storageURL: url)
        let retry = try ScheduleCLI.applyBatch(specs: [spec], storageURL: url)
        #expect(first.map(\.id) == [requestID])
        #expect(retry.map(\.id) == [requestID])
        #expect(ContinuationStore.load(from: url).map(\.id) == [requestID])
    }

    @Test("ScheduleCLI.applyBatch links aliases atomically")
    func cliBatchAliases() throws {
        let url = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let specs = [
            ScheduleCLI.BatchItemSpec(
                alias: "a",
                providerID: "codex",
                targetType: "t3NewThread",
                projectID: "proj-1",
                projectName: "agent-trace",
                title: "First",
                prompt: "Do A",
                triggerType: "atTime",
                at: "2026-12-26T06:00:00Z"
            ),
            ScheduleCLI.BatchItemSpec(
                alias: "b",
                providerID: "codex",
                targetType: "sameThreadAs",
                title: "Second",
                sameThreadAs: "$a",
                prompt: "Do B",
                triggerType: "afterItem",
                afterItem: "$a",
                condition: "threadCompleted"
            ),
        ]
        let created = try ScheduleCLI.applyBatch(specs: specs, storageURL: url)
        #expect(created.count == 2)
        #expect(created[1].parentID == created[0].id)
        if case let .sameThreadAs(parentID) = created[1].target {
            #expect(parentID == created[0].id)
        } else {
            Issue.record("Expected sameThreadAs target")
        }
    }
}
