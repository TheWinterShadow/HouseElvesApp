import Foundation
import UIKit
import UserNotifications

/// Local notifications for approvals and finished work.
/// In demo mode these stand in for the APNs push the homelab will send later;
/// the categories and actions are the same ones the real push will use.
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    nonisolated enum Category {
        static let approval = "APPROVAL"
        static let approvalFaceID = "APPROVAL_FACEID"
        static let newAgent = "NEW_AGENT"
        static let result = "RESULT"
    }

    nonisolated enum Action {
        static let approve = "APPROVE"
        static let deny = "DENY"
    }

    private let center = UNUserNotificationCenter.current()
    private weak var store: AppStore?

    func configure(store: AppStore) {
        self.store = store
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        Task {
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            // Local alerts work without this; pushes from the server while the app is closed need it.
            if allowed { PushRegistration.register(store: store) }
        }
    }

    // MARK: Posting

    /// Only when you're not looking at the app and the server isn't already pushing: with push
    /// on, the server notifies you, and holds it while the app is open on any of your devices.
    private var shouldPostItself: Bool {
        guard let store else { return false }
        return !store.isAppActive && !store.pushIsOn
    }

    func notify(_ approval: Approval, from agentName: String) {
        guard shouldPostItself else { return }
        let content = UNMutableNotificationContent()
        if let proposed = approval.proposedAgent {
            content.title = "\(agentName) wants to create a new agent"
            content.body = "\(proposed.persona.name), \(proposed.role.title). Tools: \(proposed.role.toolSummary)"
            content.categoryIdentifier = Category.newAgent
        } else {
            content.title = "\(agentName) needs your approval"
            content.body = "\(approval.action): \(approval.detail)"
            content.categoryIdentifier = approval.requiresFaceID ? Category.approvalFaceID : Category.approval
        }
        content.sound = .default
        content.threadIdentifier = approval.threadID.uuidString
        content.userInfo = ["approvalID": approval.id.uuidString, "threadID": approval.threadID.uuidString]
        post(id: approval.id.uuidString, content: content)
    }

    /// A reply came in. Only shown when the app is in the background;
    /// on screen the chat already shows it. Tapping it opens that chat.
    func notifyResult(from agentName: String, finishedTask taskTitle: String?, text: String, threadID: UUID) {
        guard shouldPostItself else { return }
        let content = UNMutableNotificationContent()
        if let taskTitle {
            content.title = "\(agentName) is done"
            content.subtitle = taskTitle
        } else {
            content.title = agentName
        }
        content.body = MarkdownText.plain(text)
        content.sound = .default
        content.categoryIdentifier = Category.result
        content.threadIdentifier = threadID.uuidString
        content.userInfo = ["threadID": threadID.uuidString]
        post(id: UUID().uuidString, content: content)
    }

    /// Approving anywhere clears the notification everywhere.
    func clear(approvalID: UUID) {
        center.removeDeliveredNotifications(withIdentifiers: [approvalID.uuidString])
        center.removePendingNotificationRequests(withIdentifiers: [approvalID.uuidString])
    }

    private func post(id: String, content: UNNotificationContent) {
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private static var categories: Set<UNNotificationCategory> {
        let approve = UNNotificationAction(identifier: Action.approve, title: "Approve")
        let approveFaceID = UNNotificationAction(identifier: Action.approve, title: "Approve with Face ID",
                                                 options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Action.deny, title: "Deny", options: [.destructive])
        let create = UNNotificationAction(identifier: Action.approve, title: "Create")
        let notNow = UNNotificationAction(identifier: Action.deny, title: "Not now", options: [.destructive])
        return [
            UNNotificationCategory(identifier: Category.approval, actions: [approve, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.approvalFaceID, actions: [approveFaceID, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.newAgent, actions: [create, notNow], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.result, actions: [], intentIdentifiers: []),
        ]
    }

    // MARK: UNUserNotificationCenterDelegate
    // Completion-handler variants on purpose: the async variants finish off the main
    // thread, and UserNotifications throws "Call must be made on main thread".

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                            @escaping (UNNotificationPresentationOptions) -> Void) {
        // With the app open in front of you, the chat already shows it: no banner, no sound.
        // UserNotifications' handler isn't marked Sendable, though it's fine to call on the main
        // thread, so it's carried across as such.
        nonisolated(unsafe) let completionHandler = completionHandler
        DispatchQueue.main.async {
            let open = MainActor.assumeIsolated { UIApplication.shared.applicationState == .active }
            completionHandler(open ? [] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let raw = info["approvalID"] as? String
        let threadID = (info["threadID"] as? String).flatMap(UUID.init(uuidString:))
        let decision: Bool? = switch action {
        case Action.approve: true
        case Action.deny: false
        default: nil // Tapped the notification itself: the app opens and shows the card.
        }
        nonisolated(unsafe) let completionHandler = completionHandler  // As in willPresent above.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let decision, let raw, let approvalID = UUID(uuidString: raw) {
                    self.store?.resolve(approvalID: approvalID, approved: decision)
                } else if action == UNNotificationDefaultActionIdentifier, let threadID {
                    // Tapped the notification itself: open the chat it belongs to.
                    self.store?.openThreadRequest = threadID
                }
            }
            completionHandler()
        }
    }
}
