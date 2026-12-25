import Foundation
import Network
import Observation

/// Whether this device is on a Wi-Fi network now. A hint for the wording of a step the Mac has
/// asked for ("turn Wi-Fi off" before, "waiting for Xcode" after), and never the reason a step
/// is asked: only the Mac knows whether Xcode got through.
@MainActor @Observable
final class WiFiState {
    static let shared = WiFiState()
    private(set) var on = true
    /// This device has mobile data to fall back on. Without it, Wi-Fi off is no network at
    /// all: nothing here asks for that, and a lost VPN is then a matter of turning Wi-Fi on.
    private(set) var mobileData = true
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let mobile = NWPathMonitor(requiredInterfaceType: .cellular)

    private init() {
#if targetEnvironment(simulator)
        // A simulator is on its Mac's network, whatever that is: a rehearsal says which to play.
        if VPNManager.rehearsal, let played = ProcessInfo.processInfo.environment["AXE_VPN_REHEARSAL_WIFI"] {
            on = played != "off"
            mobileData = ProcessInfo.processInfo.environment["AXE_VPN_REHEARSAL_MOBILE"] != "off"
            return
        }
#endif
        // The Developer VPN carries traffic for its Mac alone, so the path everything else takes
        // is still the Wi-Fi or the mobile network under it.
        monitor.pathUpdateHandler = { [weak self] path in
            let on = path.usesInterfaceType(.wifi)
            Task { @MainActor in self?.on = on }
        }
        monitor.start(queue: .global(qos: .utility))
        mobile.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.mobileData = available }
        }
        mobile.start(queue: .global(qos: .utility))
    }
}

/// When the wait in hand began, for the count under it. Kept here and not by the row that shows
/// it: the row is drawn afresh when the Mac drops away and comes back, as it does when Wi-Fi is
/// turned off, and a count that started again would say the wait had.
@MainActor @Observable
final class BridgeClock {
    static let shared = BridgeClock()
    private(set) var since = Date()
    @ObservationIgnored private var wait = ""

    /// A wait is named by its Mac, its step and whose move it is: only a new name starts a count.
    func follow(_ wait: String) {
        guard wait != self.wait else { return }
        self.wait = wait
        since = Date()
    }
}

/// What the Mac has asked this device's owner to do since the VPN was connected, in the order
/// asked. The Mac says only what it waits for now, so this is what lets the list keep a step
/// that was taken, ticked, and list none that never was asked for.
@MainActor @Observable
final class BridgeAsks {
    static let shared = BridgeAsks()
    private(set) var asked: [String] = []

    func note(_ ask: String?) {
        if let ask, !asked.contains(ask) { asked.append(ask) }
    }

    func clear() {
        if !asked.isEmpty { asked = [] }
    }
}
