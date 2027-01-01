import Foundation
import os
import UserNotifications

/// Tells this device's owner that someone building on the Mac is waiting for their signing key,
/// while the app is closed: the Developer VPN is the connection that is still there. The
/// notification allows nothing. Opening the app from it connects to the Mac, and the Mac asks
/// its question there (`SigningNotice`). Nothing is shown unless the app was allowed notifications.
enum SigningRequestNotice {
    private static let identifier = SigningNotice.noticeIdentifier
    private static let log = Logger(subsystem: "com.cameroncooke.axe.vpn", category: "signing-notice")
    /// The request that was last shown. The Mac says it again every few seconds, as one saying
    /// can be lost, and its owner is told once.
    private static let shown = OSAllocatedUnfairLock<String?>(initialState: nil)

    static func heard(_ notice: SigningNotice, hostID: String) {
        let center = UNUserNotificationCenter.current()
        switch notice {
        case .over:
            shown.withLock { $0 = nil }
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
        case .asking(let id, let mac):
            let new = shown.withLock { now -> Bool in
                guard now != id else { return false }
                now = id
                return true
            }
            guard new else { return }
            center.getNotificationSettings { settings in
                guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                    log.notice("request not shown: notifications are not allowed (status \(settings.authorizationStatus.rawValue, privacy: .public))")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = mac.map { String(localized: "\($0) wants to sign a build") }
                    ?? String(localized: "Your Mac wants to sign a build")
                content.body = String(localized: "Open AXe Mirror to allow it.")
                content.sound = .default
                content.userInfo = [SigningNotice.hostKey: hostID]
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                    if let error {
                        log.error("request not shown: \(error.localizedDescription, privacy: .public)")
                    } else {
                        log.notice("request handed to iOS to show")
                    }
                }
            }
        }
    }
}
