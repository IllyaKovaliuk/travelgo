import Foundation
import UserNotifications

/// Local notifications for live trips: the "Everything ok?" question carries its two
/// answers as buttons, so it can be answered from the lock screen.
final class LiveNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LiveNotifications()
    static let stuckCategory = "io.nomadterminal.stuck"
    private static let fine = "io.nomadterminal.stuck.fine"
    private static let help = "io.nomadterminal.stuck.help"

    /// Called at launch: become the delegate and register the answer buttons.
    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let fine = UNNotificationAction(identifier: Self.fine, title: String(localized: "I'm fine"), options: [])
        let help = UNNotificationAction(identifier: Self.help, title: String(localized: "I need help"),
                                        options: [.foreground, .destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.stuckCategory, actions: [fine, help], intentIdentifiers: [], options: []),
        ])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == Self.stuckCategory else { return }
        switch response.actionIdentifier {
        case Self.fine: await MainActor.run { LiveSession.shared.answerStuck(fine: true) }
        case Self.help: await MainActor.run { LiveSession.shared.answerStuck(fine: false) }
        default: break   // tapped the notification itself: the app opens and the question is still up
        }
    }

    /// Show live-trip banners while the app is open on another screen (the map handles its own).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
