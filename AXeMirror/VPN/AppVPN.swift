import Foundation
import MirrorCore

/// The app's one Developer VPN, as the shared pairing code sees it.
@MainActor
final class AppVPN: MirrorVPN {
    static let shared = AppVPN()
    let manager = VPNManager(profileName: "AXe Mirror VPN")

    nonisolated func publicDeviceID() async throws -> String {
#if targetEnvironment(simulator)
        // The simulator has no packet tunnel, so there is no identity to hand over.
        throw CancellationError()
#else
        try await VPNManager.publicDeviceID()
#endif
    }

    nonisolated func removeProfile(for hostID: String) async throws {
        try await manager.removeProfile(for: hostID)
    }

    private static let pausedKey = "vpnPausedForUpdateAt"
    /// How long after an update the new copy still turns the VPN back on by itself.
    private static let resumeWithin: TimeInterval = 10 * 60

    func makeWayForUpdate() {
        guard [.connected, .connecting, .reasserting].contains(manager.status) else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.pausedKey)
        manager.disconnect()
        // iOS replaces the app within seconds of the VPN stopping. Still here after half a
        // minute means it did not, so the VPN goes back to how the person had it.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            await resumeAfterUpdate()
        }
    }

    /// Turns the VPN on again when it was turned off for an update of this app a moment ago.
    func resumeAfterUpdate() async {
        let at = UserDefaults.standard.double(forKey: Self.pausedKey)
        guard at > 0 else { return }
        UserDefaults.standard.removeObject(forKey: Self.pausedKey)
        guard Date().timeIntervalSince1970 - at < Self.resumeWithin, manager.status == .disconnected else { return }
        await manager.reconnect()
    }
}
