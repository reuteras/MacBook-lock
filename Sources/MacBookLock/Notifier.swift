import Foundation
import UserNotifications

/// Posts macOS notifications (Notification Center). A notification posted right after
/// locking is waiting on the lock screen and in Notification Center when you come back.
enum Notifier {
    /// UNUserNotificationCenter crashes in a process without a bundle (e.g. `swift run`).
    private static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    /// Asks for permission the first time; macOS remembers the answer.
    static func requestAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                AppLog.warning("Notification permission request failed: \(error.localizedDescription)")
            } else if !granted {
                AppLog.info("Notifications not allowed; enable them in System Settings › Notifications")
            }
        }
    }

    static func post(title: String, body: String, identifier: String = UUID().uuidString) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                AppLog.warning("Could not post notification: \(error.localizedDescription)")
            }
        }
    }
}
