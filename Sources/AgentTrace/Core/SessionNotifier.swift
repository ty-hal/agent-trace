import AppKit
import Foundation
import UserNotifications

@MainActor
final class SessionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SessionNotifier()

    private let categoryID = "agenttrace.session"
    private var didConfigure = false
    private var authorizationTask: Task<Bool, Never>?

    func configureIfPossible() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        guard !didConfigure else { return }
        didConfigure = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let category = UNNotificationCategory(
            identifier: categoryID,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    func requestAuthorizationIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        configureIfPossible()
        Task { _ = await authorizationGranted() }
    }

    private func authorizationGranted() async -> Bool {
        if let authorizationTask { return await authorizationTask.value }
        let task = Task {
            do {
                return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                NSLog("AgentTrace: notification authorization failed: \(error.localizedDescription)")
                return false
            }
        }
        authorizationTask = task
        let granted = await task.value
        authorizationTask = nil
        return granted
    }

    static func shouldNotify(_ session: AgentSession) -> Bool {
        !(session.isSubagent && session.state == .completed)
    }

    func notify(sessions: [AgentSession]) {
        let sessions = sessions.filter(Self.shouldNotify)
        guard !sessions.isEmpty else { return }
        guard AppSettings.shared.sessionNotificationsEnabled else { return }
        guard Bundle.main.bundleIdentifier != nil else { return }
        configureIfPossible()

        Task {
            guard await authorizationGranted(), AppSettings.shared.sessionNotificationsEnabled else { return }
            post(sessions)
        }
    }

    private func post(_ sessions: [AgentSession]) {
        for session in sessions {
            let content = UNMutableNotificationContent()
            content.title = notificationTitle(for: session)
            content.body = notificationBody(for: session)
            content.sound = .default
            content.categoryIdentifier = categoryID
            if let url = session.openURL?.absoluteString {
                content.userInfo = ["openURL": url]
            }

            let request = UNNotificationRequest(
                identifier: "agenttrace.session.\(session.id).\(session.state.rawValue).\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    NSLog("AgentTrace: failed to post notification: \(error.localizedDescription)")
                }
            }
        }
    }

    private func notificationTitle(for session: AgentSession) -> String {
        switch session.state {
        case .waitingForInput:
            return "Needs input"
        case .completed:
            return "Session completed"
        case .failed:
            return "Session failed"
        case .interrupted:
            return "Session stopped"
        case .working, .unknown:
            return "Session update"
        }
    }

    private func notificationBody(for session: AgentSession) -> String {
        let title = session.title
        let project = session.projectName
        if project.isEmpty { return title }
        return "\(title) · \(project)"
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let urlString = info["openURL"] as? String
        DispatchQueue.main.async {
            if let urlString, let url = URL(string: urlString) {
                T3CodeApp.open(url)
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
