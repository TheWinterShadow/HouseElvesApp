import UIKit

/// Signs the phone up for push notifications from your server.
///
/// Without this the server had no address for the phone, so anything that happened while
/// the app was closed (the morning check-in, a finished task, an approval) stayed silent
/// until you opened the app. iOS hands the phone's push address to the app delegate, so this
/// is a small app delegate; the address goes to the server's /devices.
final class PushRegistration: NSObject, UIApplicationDelegate {
    static weak var store: AppStore?
    /// Kept until the store is ready, if iOS answers first.
    private static var pendingToken: String?

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Self.pendingToken = token
        Self.sendPendingToken()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Expected in the simulator and in builds without the push entitlement; the app still
        // shows alerts itself while it's running.
        print("Push registration failed: \(error.localizedDescription)")
    }

    /// Ask iOS for the phone's push address (once notifications are allowed).
    static func register(store: AppStore) {
        self.store = store
        UIApplication.shared.registerForRemoteNotifications()
        sendPendingToken()
    }

    private static func sendPendingToken() {
        guard let token = pendingToken, let store else { return }
        Task {
            if await store.registerPushToken(token) { pendingToken = nil }
        }
    }
}
