import Foundation

enum ContinuationTarget: Codable, Equatable, Sendable {
    case t3Thread(id: String)
    case t3NewThread(
        projectID: String,
        projectName: String,
        title: String? = nil,
        worktreeBase: String? = nil,
        branch: String? = nil
    )
    case sameThreadAs(parentItemID: UUID)
    case t3Webhook(url: String)
    case codexSession(id: String)

    var sessionID: String {
        switch self {
        case let .t3Thread(id), let .t3Webhook(id), let .codexSession(id):
            return id
        case let .t3NewThread(projectID, _, _, _, _):
            return "new:\(projectID)"
        case let .sameThreadAs(parentItemID):
            return "parent:\(parentItemID.uuidString)"
        }
    }

    var label: String {
        switch self {
        case .t3Thread: "T3 Code"
        case .t3NewThread: "New T3 Thread"
        case .sameThreadAs: "Same Thread"
        case .t3Webhook: "T3 Webhook"
        case .codexSession: "Codex CLI"
        }
    }
}

enum DependencyCondition: String, Codable, Equatable, Sendable, CaseIterable {
    case sent
    case threadCompleted
    case threadSettled

    var displayName: String {
        switch self {
        case .sent: "When sent"
        case .threadCompleted: "When finishes"
        case .threadSettled: "When settled"
        }
    }
}

enum ScheduleTrigger: Codable, Equatable, Sendable {
    case onQuotaReset(resetsAt: Date, bufferSeconds: TimeInterval = ScheduledContinuation.defaultBufferSeconds)
    case atTime(Date, waitForQuota: Bool = false)
    case afterItem(parentID: UUID, condition: DependencyCondition = .threadCompleted, delaySeconds: TimeInterval = 0)

    var scheduledDate: Date? {
        switch self {
        case let .onQuotaReset(resetsAt, _): resetsAt
        case let .atTime(date, _): date
        case .afterItem: nil
        }
    }

    var fireAfter: Date? {
        switch self {
        case let .onQuotaReset(resetsAt, bufferSeconds): resetsAt.addingTimeInterval(bufferSeconds)
        case let .atTime(date, _): date
        case .afterItem: nil
        }
    }

    var parentID: UUID? {
        if case let .afterItem(parentID, _, _) = self { return parentID }
        return nil
    }
}

enum ContinuationStatus: Codable, Equatable, Sendable {
    case pending
    case running
    case sent
    case failed(String)
    case cancelled
}

struct ScheduledContinuation: Identifiable, Codable, Equatable, Sendable {
    static let defaultPrompt = "Continue where we left off."
    static let defaultBufferSeconds: TimeInterval = 60

    let id: UUID
    let providerID: String
    let codexIdentity: String?
    let t3EnvironmentID: String?
    var sharedCheckout: SharedCheckout? = nil
    var holdsCheckout: Bool? = nil
    var checkoutRunID: String? = nil
    var quotaRetryConfirmed: Bool? = nil
    var checkoutIssue: String? = nil
    let target: ContinuationTarget
    let sessionTitle: String
    var prompt: String
    var model: String?
    var thinkingLevel: String?
    var repeatOnReset: Bool = false
    var scheduledFor: Date
    var bufferSeconds: TimeInterval
    var trigger: ScheduleTrigger
    var cancelOnParentFailure: Bool = true
    var isPaused: Bool = false
    var resolvedThreadID: String?
    var dispatchedAt: Date?
    var status: ContinuationStatus
    let createdAt: Date
    var completedAt: Date?
    var lastSentAt: Date?
    var sentCount: Int = 0

    init(
        id: UUID = UUID(),
        providerID: String,
        codexIdentity: String? = nil,
        t3EnvironmentID: String? = nil,
        target: ContinuationTarget,
        sessionTitle: String,
        prompt: String = Self.defaultPrompt,
        model: String? = nil,
        thinkingLevel: String? = nil,
        repeatOnReset: Bool = false,
        scheduledFor: Date = Date(),
        bufferSeconds: TimeInterval = Self.defaultBufferSeconds,
        trigger: ScheduleTrigger? = nil,
        cancelOnParentFailure: Bool = true,
        isPaused: Bool = false,
        resolvedThreadID: String? = nil,
        dispatchedAt: Date? = nil,
        status: ContinuationStatus = .pending,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        lastSentAt: Date? = nil,
        sentCount: Int = 0
    ) {
        self.id = id
        self.providerID = providerID
        self.codexIdentity = codexIdentity
        self.t3EnvironmentID = t3EnvironmentID
        self.target = target
        self.sessionTitle = sessionTitle
        self.prompt = prompt
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.repeatOnReset = repeatOnReset
        self.scheduledFor = scheduledFor
        self.bufferSeconds = bufferSeconds
        self.trigger = trigger ?? .onQuotaReset(resetsAt: scheduledFor, bufferSeconds: bufferSeconds)
        self.cancelOnParentFailure = cancelOnParentFailure
        self.isPaused = isPaused
        self.resolvedThreadID = resolvedThreadID
        self.dispatchedAt = dispatchedAt
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.lastSentAt = lastSentAt
        self.sentCount = sentCount
    }

    private enum CodingKeys: String, CodingKey {
        case sharedCheckout, holdsCheckout, checkoutRunID, checkoutIssue, quotaRetryConfirmed
        case id, providerID, codexIdentity, t3EnvironmentID, target, sessionTitle, prompt, model, thinkingLevel
        case repeatOnReset, scheduledFor, bufferSeconds, trigger
        case cancelOnParentFailure, isPaused, resolvedThreadID, dispatchedAt
        case status, createdAt, completedAt, lastSentAt, sentCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let providerID = try c.decode(String.self, forKey: .providerID)
        let target = try c.decode(ContinuationTarget.self, forKey: .target)
        let sessionTitle = try c.decode(String.self, forKey: .sessionTitle)
        let prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? Self.defaultPrompt
        let model = try c.decodeIfPresent(String.self, forKey: .model)
        let thinkingLevel = try c.decodeIfPresent(String.self, forKey: .thinkingLevel)
        let repeatOnReset = try c.decodeIfPresent(Bool.self, forKey: .repeatOnReset) ?? false
        let scheduledFor = try c.decodeIfPresent(Date.self, forKey: .scheduledFor) ?? Date()
        let bufferSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .bufferSeconds) ?? Self.defaultBufferSeconds
        let trigger = try c.decodeIfPresent(ScheduleTrigger.self, forKey: .trigger)
            ?? .onQuotaReset(resetsAt: scheduledFor, bufferSeconds: bufferSeconds)
        let cancelOnParentFailure = try c.decodeIfPresent(Bool.self, forKey: .cancelOnParentFailure) ?? true
        let isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        let resolvedThreadID = try c.decodeIfPresent(String.self, forKey: .resolvedThreadID)
        let dispatchedAt = try c.decodeIfPresent(Date.self, forKey: .dispatchedAt)
        let status = try c.decode(ContinuationStatus.self, forKey: .status)
        let createdAt = try c.decode(Date.self, forKey: .createdAt)
        let completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        let lastSentAt = try c.decodeIfPresent(Date.self, forKey: .lastSentAt)
        let sentCount = try c.decodeIfPresent(Int.self, forKey: .sentCount) ?? 0

        self.init(
            id: id,
            providerID: providerID,
            codexIdentity: try c.decodeIfPresent(String.self, forKey: .codexIdentity),
            t3EnvironmentID: try c.decodeIfPresent(String.self, forKey: .t3EnvironmentID),
            target: target,
            sessionTitle: sessionTitle,
            prompt: prompt,
            model: model,
            thinkingLevel: thinkingLevel,
            repeatOnReset: repeatOnReset,
            scheduledFor: scheduledFor,
            bufferSeconds: bufferSeconds,
            trigger: trigger,
            cancelOnParentFailure: cancelOnParentFailure,
            isPaused: isPaused,
            resolvedThreadID: resolvedThreadID,
            dispatchedAt: dispatchedAt,
            status: status,
            createdAt: createdAt,
            completedAt: completedAt,
            lastSentAt: lastSentAt,
            sentCount: sentCount
        )
        sharedCheckout = try c.decodeIfPresent(SharedCheckout.self, forKey: .sharedCheckout)
        holdsCheckout = try c.decodeIfPresent(Bool.self, forKey: .holdsCheckout)
        checkoutRunID = try c.decodeIfPresent(String.self, forKey: .checkoutRunID)
        quotaRetryConfirmed = try c.decodeIfPresent(Bool.self, forKey: .quotaRetryConfirmed)
        checkoutIssue = try c.decodeIfPresent(String.self, forKey: .checkoutIssue)
    }

    var fireAfter: Date {
        trigger.fireAfter ?? scheduledFor.addingTimeInterval(bufferSeconds)
    }

    var parentID: UUID? {
        if let triggerParent = trigger.parentID { return triggerParent }
        if case let .sameThreadAs(parentItemID) = target { return parentItemID }
        return nil
    }
}

struct ContinuationDispatchResult: Equatable, Sendable {
    var threadID: String?

    var runID: String?

    init(threadID: String? = nil, runID: String? = nil) {
        self.threadID = threadID
        self.runID = runID
    }
}

enum ContinuationPolicy {
    /// Returns true when a pending continuation satisfies its trigger (reset, time, or dependency).
    static func isReady(
        _ item: ScheduledContinuation,
        now: Date,
        usage: ProviderUsage?,
        allItems: [ScheduledContinuation] = [],
        sessions: [AgentSession] = []
    ) -> Bool {
        guard item.status == .pending, !item.isPaused, item.checkoutRunID == nil else { return false }

        switch item.trigger {
        case let .onQuotaReset(resetsAt, bufferSeconds):
            guard let usage, !usage.isBlocked else { return false }
            if now >= resetsAt.addingTimeInterval(bufferSeconds) {
                return true
            }
            if item.repeatOnReset, item.sentCount > 0 {
                return false
            }
            return !usage.isNearlyExhausted

        case let .atTime(date, waitForQuota):
            guard now >= date else { return false }
            if waitForQuota {
                guard let usage else { return false }
                return !usage.isBlocked
            }
            return true

        case let .afterItem(parentID, condition, delaySeconds):
            guard let parent = allItems.first(where: { $0.id == parentID }) else { return false }
            guard parent.status == .sent else { return false }
            switch condition {
            case .sent:
                guard let dispatchedAt = parent.dispatchedAt ?? parent.lastSentAt else { return false }
                return now >= dispatchedAt.addingTimeInterval(delaySeconds)
            case .threadCompleted, .threadSettled:
                guard let threadID = parent.resolvedThreadID ?? threadIDFromTarget(parent.target) else {
                    return false
                }
                guard let session = sessions.first(where: { $0.id == threadID }) else { return false }
                if let dispatchedAt = parent.dispatchedAt ?? parent.lastSentAt,
                   let updatedAt = session.updatedAt,
                   updatedAt < dispatchedAt.addingTimeInterval(-1) {
                    return false
                }
                let satisfied: Bool = switch condition {
                case .threadCompleted: session.state == .completed
                case .threadSettled: session.state == .completed || session.state == .failed || session.state == .interrupted
                case .sent: true
                }
                guard satisfied else { return false }
                let referenceTime = session.updatedAt ?? parent.dispatchedAt ?? parent.lastSentAt ?? now
                return now >= referenceTime.addingTimeInterval(delaySeconds)
            }
        }
    }

    static func threadIDFromTarget(_ target: ContinuationTarget) -> String? {
        switch target {
        case let .t3Thread(id), let .codexSession(id): id
        case .t3NewThread, .sameThreadAs, .t3Webhook: nil
        }
    }
}

protocol ContinuationRunner: Sendable {
    func prepare(_ continuation: ScheduledContinuation) async throws
    func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult
}

extension ContinuationRunner {
    func prepare(_ continuation: ScheduledContinuation) async throws {}
}

enum ContinuationRunnerError: LocalizedError {
    case executableNotFound(String)
    case commandFailed(String, exitCode: Int32, stderr: String)
    case mcpURLUnavailable(String)
    case mcpError(String)
    case unresolvedParentThread(UUID)
    case codexRouting(String)

    var errorDescription: String? {
        switch self {
        case let .executableNotFound(name):
            return "Could not find '\(name)' executable."
        case let .commandFailed(name, code, stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(name) exited with status \(code)." : "\(name) failed (\(code)): \(detail)"
        case let .mcpURLUnavailable(detail):
            return "T3 Code MCP URL unavailable: \(detail)"
        case let .mcpError(detail):
            return "T3 Code MCP error: \(detail)"
        case let .codexRouting(message):
            return message
        case let .unresolvedParentThread(id):
            return "Parent item \(id.uuidString.prefix(8)) has no resolved thread ID."
        }
    }
}

struct DefaultContinuationRunner: ContinuationRunner {
    private static let codexCandidates = [
        NSHomeDirectory() + "/.local/bin/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
    ]
    private static let t3Candidates = [
        NSHomeDirectory() + "/.local/bin/t3",
        "/opt/homebrew/bin/t3",
        "/usr/local/bin/t3",
    ]

    var t3Executable: @Sendable () -> String? = {
        Self.resolveExecutable(name: "t3", candidates: Self.t3Candidates)
    }
    var t3Token: @Sendable () -> String? = {
        UserDefaults.standard.string(forKey: AppSettings.t3MCPTokenKey)
    }

    var codexT3Instances: @Sendable (String) -> [String] = {
        CodexAccountSelection.t3Instances(for: $0)
    }

    var secondaryT3Binding: @Sendable (String, ContinuationTarget) throws -> (id: String, identity: String)? = {
        try CodexAccountSelection.secondaryT3Binding(for: $0, target: $1)
    }

    func prepare(_ continuation: ScheduledContinuation) async throws {
        guard continuation.providerID == CodexAccountSelection.secondaryID else { return }
        switch continuation.target {
        case .t3Thread, .t3NewThread: break
        default: return
        }
        guard let executable = t3Executable() else {
            throw ContinuationRunnerError.executableNotFound("t3")
        }
        let script = Bundle.main.url(forResource: "t3-secondary", withExtension: "sh")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Scripts/t3-secondary.sh")
        try await Self.ensureSecondaryRuntime(
            executable: executable, home: CodexAccountSelection.secondaryT3Home.path, script: script
        ) {
            _ = try CodexAccountSelection.secondaryT3Identity()
        }
    }

    static func ensureSecondaryRuntime(
        executable: String, home: String, script: URL, verifyIdentity: () throws -> Void
    ) async throws {
        let arguments = ["mcp", "url", "--base-dir", home]
        do {
            _ = try await Self.runProcess(executablePath: executable, arguments: arguments, name: "t3")
            return
        } catch ContinuationRunnerError.commandFailed(_, _, let stderr)
            where stderr.contains("No running T3 Code server uses \(home)") {
            try verifyIdentity()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, "serve"]
        process.environment = ProcessInfo.processInfo.environment.merging(["AGENT_TRACE_T3_CLI": executable]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(500))
            do {
                _ = try await Self.runProcess(executablePath: executable, arguments: arguments, name: "t3")
                return
            } catch ContinuationRunnerError.commandFailed(_, _, let stderr)
                where stderr.contains("No running T3 Code server uses \(home)") {
                if !process.isRunning { break }
            }
        }
        throw ContinuationRunnerError.codexRouting("Could not start the secondary T3 runtime. Check Scripts/t3-secondary.sh serve.")
    }

    func send(_ continuation: ScheduledContinuation) async throws -> ContinuationDispatchResult {
        let binding = try secondaryT3Binding(continuation.providerID, continuation.target)
        if let binding {
            guard binding.id == continuation.t3EnvironmentID, binding.identity == continuation.codexIdentity else {
                throw ContinuationRunnerError.codexRouting("The secondary T3 environment or login changed. Edit the schedule and choose the account and target again.")
            }
        } else if let expected = continuation.codexIdentity,
           expected != CodexAccountSelection.identityKey(for: continuation.providerID) {
            throw ContinuationRunnerError.codexRouting("The selected Codex login changed. Reopen the schedule and choose the account again.")
        }
        if let checkout = continuation.sharedCheckout {
            guard continuation.codexIdentity != nil else {
                throw ContinuationRunnerError.codexRouting("Rebind this schedule to the selected Codex login.")
            }
            try checkout.validate(target: continuation.target, db: SharedCheckout.database(for: continuation.providerID))
        }
        switch continuation.target {
        case let .codexSession(id):
            guard let home = CodexAccountSelection.home(for: continuation.providerID) else {
                throw ContinuationRunnerError.codexRouting("Select a Codex account for this Codex CLI session.")
            }
            _ = try CodexAuth.load(from: home)
            try await sendCodexQueue(threadID: id, message: continuation.prompt, model: continuation.model,
                                     thinkingLevel: continuation.thinkingLevel, home: home)
            return ContinuationDispatchResult(threadID: id)
        case let .t3Thread(id):
            let runID = try await sendT3ThreadMessage(threadID: id, continuation: continuation,
                                          route: binding == nil ? [] : ["--base-dir", CodexAccountSelection.secondaryT3Home.path])
            return ContinuationDispatchResult(threadID: id, runID: runID)
        case let .t3NewThread(projectID, _, title, worktreeBase, branch):
            return try await startT3Thread(
                projectID: projectID,
                message: continuation.prompt,
                title: title,
                providerID: continuation.providerID,
                model: continuation.model,
                thinkingLevel: continuation.thinkingLevel,
                worktreeBase: worktreeBase,
                branch: branch,
                route: binding == nil ? [] : ["--base-dir", CodexAccountSelection.secondaryT3Home.path]
            )
        case let .sameThreadAs(parentItemID):
            throw ContinuationRunnerError.unresolvedParentThread(parentItemID)
        case let .t3Webhook(rawURL):
            try await sendT3Webhook(rawURL: rawURL, message: continuation.prompt)
            return ContinuationDispatchResult(threadID: nil)
        }
    }

    private func startT3Thread(
        projectID: String,
        message: String,
        title: String?,
        providerID: String,
        model: String?,
        thinkingLevel: String?,
        worktreeBase: String?,
        branch: String?,
        route: [String]
    ) async throws -> ContinuationDispatchResult {
        guard let executable = t3Executable() else {
            throw ContinuationRunnerError.executableNotFound("t3")
        }
        var args = ["thread", "start", projectID, "-", "--json"]
        let isCodex = CodexAccountSelection.home(for: providerID) != nil
        let instance: String
        if isCodex {
            guard let route = codexT3Instances(providerID).first else {
                throw ContinuationRunnerError.codexRouting("Set up an enabled T3 Code provider for the selected Codex home.")
            }
            instance = route
        } else {
            instance = providerID
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            args.append(contentsOf: ["--title", title])
        }
        let selectedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model = selectedModel.flatMap({ $0.isEmpty ? nil : $0 })
            ?? (isCodex ? CodexAccountSelection.defaultT3Model(for: providerID) : nil) {
            args.append(contentsOf: ["--provider", instance, "--model", model])
            if let thinking = thinkingLevel?.trimmingCharacters(in: .whitespacesAndNewlines), !thinking.isEmpty {
                let optionKey = providerID == "claude" ? "effort" : "reasoningEffort"
                args.append(contentsOf: ["--option", "\(optionKey)=\(thinking)"])
            }
        }
        if let worktreeBase = worktreeBase?.trimmingCharacters(in: .whitespacesAndNewlines), !worktreeBase.isEmpty {
            args.append(contentsOf: ["--worktree", worktreeBase])
        }
        if let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty {
            args.append(contentsOf: ["--branch", branch])
        }
        let stdout = try await Self.runProcess(
            executablePath: executable,
            arguments: args + route,
            name: "t3",
            input: message
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if let data = stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return ContinuationDispatchResult(threadID: (json["threadId"] as? String) ?? (json["id"] as? String),
                                              runID: json["runId"] as? String)
        }
        return ContinuationDispatchResult(threadID: stdout.isEmpty ? nil : stdout)
    }

    private func sendCodexQueue(
        threadID: String, message: String, model: String?, thinkingLevel: String?, home: URL
    ) async throws {
        let executable = Self.resolveExecutable(name: "codex", candidates: Self.codexCandidates)
        guard let executable else {
            throw ContinuationRunnerError.executableNotFound("codex")
        }
        var args = ["queue", "--thread", threadID, "--message", message, "--resume"]
        if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            args.append(contentsOf: ["-c", "model=\(model)"])
        }
        if let thinkingLevel, !thinkingLevel.isEmpty {
            args.append(contentsOf: ["-c", "model_reasoning_effort=\(thinkingLevel)"])
        }
        _ = try await Self.runProcess(
            executablePath: executable,
            arguments: args,
            name: "codex",
            environment: ["CODEX_HOME": home.path]
        )
    }

    private func sendT3Webhook(rawURL: String, message: String) async throws {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ContinuationRunnerError.mcpURLUnavailable("Invalid webhook URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        request.httpBody = try JSONSerialization.data(withJSONObject: ["message": message])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ContinuationRunnerError.mcpError("Non-HTTP response from T3 webhook.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ContinuationRunnerError.mcpError("Webhook HTTP \(http.statusCode): \(body)")
        }
    }

    private func sendT3ThreadMessage(threadID: String, continuation: ScheduledContinuation, route: [String]) async throws -> String? {
        guard let executable = t3Executable() else {
            throw ContinuationRunnerError.executableNotFound("t3")
        }
        if CodexAccountSelection.home(for: continuation.providerID) != nil {
            let allowedInstances = codexT3Instances(continuation.providerID)
            let configuration = try await Self.runProcess(
                executablePath: executable, arguments: ["thread", "configure", threadID, "--json"] + route, name: "t3")
            guard let data = configuration.data(using: .utf8),
                  let selection = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = selection["instanceId"] as? String, allowedInstances.contains(id) else {
                throw ContinuationRunnerError.codexRouting("The T3 thread is not configured for the selected Codex account.")
            }
            if continuation.model != nil || continuation.thinkingLevel != nil {
                let model = continuation.model ?? (selection["model"] as? String) ?? CodexAccountSelection.defaultT3Model(for: continuation.providerID)
                var args = ["thread", "configure", threadID, "--provider", id, "--model", model]
                if let thinkingLevel = continuation.thinkingLevel {
                    args += ["--option", "reasoningEffort=\(thinkingLevel)"]
                }
                _ = try await Self.runProcess(executablePath: executable, arguments: args + route, name: "t3")
            }
        }
        let message = continuation.prompt
        // Pick one transport before sending to avoid duplicating a turn on ambiguous failures.
        let token = t3Token()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if continuation.sharedCheckout != nil || continuation.repeatOnReset {
            let response = try await Self.runProcess(executablePath: executable,
                arguments: ["thread", "send", threadID, "-", "--json"] + route, name: "t3", input: message)
            return (try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])?["runId"] as? String
        }
        if !route.isEmpty || token.isEmpty {
            _ = try await Self.runProcess(
                executablePath: executable,
                arguments: ["thread", "send", threadID, "-"] + route,
                name: "t3",
                input: message
            )
            return nil
        }
        let rawURL = try await Self.runProcess(
            executablePath: executable,
            arguments: ["mcp", "url"],
            name: "t3"
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: rawURL) else {
            throw ContinuationRunnerError.mcpURLUnavailable(rawURL.isEmpty ? "empty output" : rawURL)
        }

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": "t3_thread_send",
                "arguments": [
                    "threadId": threadID,
                    "message": message,
                    "mode": "auto",
                ],
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ContinuationRunnerError.mcpError("Non-HTTP response from T3 MCP server.")
        }
        if http.statusCode == 401 {
            throw ContinuationRunnerError.mcpError("T3 rejected the configured MCP token (HTTP 401).")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ContinuationRunnerError.mcpError("HTTP \(http.statusCode): \(body)")
        }
        return nil
    }

    private static func resolveExecutable(name: String, candidates: [String]) -> String? {
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let path = String(dir) + "/" + name
                if fm.isExecutableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        name: String,
        input: String? = nil,
        environment: [String: String] = [:]
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            if !environment.isEmpty {
                process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            }

            let stdinPipe = input.map { _ in Pipe() }
            process.standardInput = stdinPipe
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { proc in
                let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: stdout)
                } else {
                    continuation.resume(throwing: ContinuationRunnerError.commandFailed(
                        name,
                        exitCode: proc.terminationStatus,
                        stderr: stderr
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            if let input, let writer = stdinPipe?.fileHandleForWriting {
                defer { writer.closeFile() }
                // A CLI that rejects the command can close stdin early. Report its exit error.
                try? writer.write(contentsOf: Data(input.utf8))
            }
        }
    }
}
