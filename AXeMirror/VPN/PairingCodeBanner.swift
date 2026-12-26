import MirrorProtocol
import UserNotifications

/// Has iOS show the pairing code's notification while the app itself is on screen. The VPN
/// extension posts it, and iOS shows no banner for an app that is in front unless the app asks:
/// beside Settings in split view, or opened again on another screen, the code was never seen.
final class PairingCodeBanner: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PairingCodeBanner()

    /// True while the Developer VPN screen has the code on it, where a banner would only repeat it.
    @MainActor static var codeOnScreen = false

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let onScreen = await MainActor.run { Self.codeOnScreen }
        return PairingEvent.bannerInFront(identifier: notification.request.identifier, codeOnScreen: onScreen) ? [.banner, .list, .sound] : []
    }
}
