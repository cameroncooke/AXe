import Foundation
import os
import UserNotifications

/// Shows the pairing code where its reader is: over Settings, which is where it is typed. The
/// code is made by Apple's pairing service on the Mac, and on a Mac with nobody at its screen
/// this is the only place it is seen. Nothing is shown unless the app was allowed notifications.
enum PairingCodeNotice {
    private static let identifier = PairingEvent.noticeIdentifier
    private static let log = Logger(subsystem: "com.cameroncooke.axe.vpn", category: "pairing-notice")
    /// Counts what was asked for, so that a code looked up a moment ago is not shown after
    /// the word that it is over.
    private static let latest = OSAllocatedUnfairLock(initialState: 0)

    static func show(_ notice: PhonePairingRelay.Notice) {
        let center = UNUserNotificationCenter.current()
        let mine = latest.withLock { count -> Int in
            count += 1
            return count
        }
        guard case .code(let code, let mac) = notice else {
            remove(from: center)
            return
        }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                log.notice("code not shown: notifications are not allowed (status \(settings.authorizationStatus.rawValue, privacy: .public))")
                return
            }
            guard latest.withLock({ $0 }) == mine else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Pairing code: \(PairingEvent.spaced(code))")
            content.body = mac.map { String(localized: "Type it here to pair this device with Xcode on \($0).") }
                ?? String(localized: "Type it here to pair this device with Xcode on your Mac.")
            content.sound = .default
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                if let error {
                    log.error("code not shown: \(error.localizedDescription, privacy: .public)")
                } else {
                    log.notice("code handed to iOS to show")
                }
                // It was over by the time the notification was added.
                if latest.withLock({ $0 }) != mine { remove(from: center) }
            }
        }
    }

    private static func remove(from center: UNUserNotificationCenter) {
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}
