import Foundation
import UserNotifications

/// Sends notifications and handles the buttons of the "restart?" one.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private static let restartCategory = "restart"
    private static let restartNow = "restartNow"
    private static let restartLater = "restartLater"
    private static let restartIdentifier = "restart-request"

    /// Called on the main actor with true for "Now", false for "Later".
    @MainActor var onRestartAnswer: ((Bool) -> Void)?

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.restartCategory,
                actions: [
                    UNNotificationAction(identifier: Self.restartNow, title: String(localized: "Now")),
                    UNNotificationAction(identifier: Self.restartLater, title: String(localized: "Later"))
                ],
                intentIdentifiers: [])
        ])
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func send(_ title: String, _ body: String, identifier: String = UUID().uuidString) {
        add(title, body, identifier: identifier, category: nil)
    }

    func askRestart(name: String, port: Int) {
        add(String(localized: "Restart \(name)?"),
            String(localized: "The VPN gave a new port (\(port)). \(name) must restart to use it."),
            identifier: Self.restartIdentifier, category: Self.restartCategory)
    }

    func withdrawRestartRequest() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.restartIdentifier])
    }

    private func add(_ title: String, _ body: String, identifier: String, category: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil),
            withCompletionHandler: nil)
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Shows notifications even while a window of the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        if action == Self.restartNow || action == Self.restartLater {
            Task { @MainActor in Notifier.shared.onRestartAnswer?(action == Self.restartNow) }
        }
        completionHandler()
    }
}
