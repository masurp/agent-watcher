import Foundation
import UserNotifications

/// Posts a notification when a session finishes or blocks on the user.
/// Clicking one opens that session.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    private var enabled = false

    func setUp() {
        // The notification centre needs a real app bundle; the debug entry points have none.
        guard Bundle.main.bundleIdentifier != nil else { return }
        enabled = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(sessionId: String, title: String, subtitle: String, body: String, needsInput: Bool) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        // A distinct sound for "blocked on you", so the two are tellable apart by ear.
        content.sound = needsInput ? UNNotificationSound(named: UNNotificationSoundName("Funk.aiff")) : .default
        content.userInfo = ["session": sessionId]
        // One notification per session: a newer one replaces the older.
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: sessionId, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let id = response.notification.request.content.userInfo["session"] as? String {
            DispatchQueue.main.async { self.onOpen?(id) }
        }
        done()
    }
}
