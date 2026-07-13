import AppKit
import UserNotifications

/// macOS Notification Center wrapper for AI-pane alerts. Every call is a
/// no-op when running unbundled (swift test / swift run), where the
/// notification center is unavailable.
public final class NotificationPoster: NSObject, UNUserNotificationCenterDelegate {
    /// Fired on the main queue with the tab id when the user clicks a
    /// notification.
    public var onActivate: ((UUID) -> Void)?

    private var available: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    public func setUp() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                NSLog("QuikTerm: notification authorization failed: \(error)")
            }
        }
    }

    public func post(title: String, body: String, tabID: UUID?) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let tabID { content.userInfo = ["tabID": tabID.uuidString] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Banner even while QuikTerm is frontmost — the pane that needs
    /// attention may not be the focused one.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let raw = response.notification.request.content
            .userInfo["tabID"] as? String,
           let id = UUID(uuidString: raw) {
            DispatchQueue.main.async { self.onActivate?(id) }
        }
        completionHandler()
    }
}
