import MirrorCore
import MirrorProtocol
import UserNotifications

/// Has iOS show the VPN extension's notifications while the app itself is on screen, and opens
/// the Mac one of them is about when it is tapped. The extension posts them, and iOS shows no
/// banner for an app that is in front unless the app asks: beside Settings in split view, or
/// opened again on another screen, the pairing code was never seen.
final class PairingCodeBanner: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PairingCodeBanner()

    /// True while the Developer VPN screen has the code on it, where a banner would only repeat it.
    @MainActor static var codeOnScreen = false
    /// The app's state: which Macs are asking for the signing key on screen now, and where a
    /// tapped notification's Mac is opened.
    @MainActor static weak var model: MirrorModel?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        let (code, question) = await MainActor.run { (Self.codeOnScreen, Self.model?.signingRequests.isEmpty == false) }
        let show = PairingEvent.bannerInFront(identifier: identifier, codeOnScreen: code)
            || SigningNotice.bannerInFront(identifier: identifier, questionOnScreen: question)
        return show ? [.banner, .list, .sound] : []
    }

    /// A Mac asked for the signing key while the app was closed, and its notification was
    /// tapped: the app opens that Mac, which asks its question once it is connected.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.identifier == SigningNotice.noticeIdentifier,
              let host = request.content.userInfo[SigningNotice.hostKey] as? String else { return }
        await MainActor.run { Self.model?.wantHost(vpnHostID: host) }
    }
}
