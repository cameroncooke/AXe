import Foundation
import NetworkExtension
import Observation

@MainActor
@Observable
final class VPNManager {
    private let providerID = Bundle.main.bundleIdentifier! + ".tunnel"
    private let profileName: String
    private var profile: NETunnelProviderManager?
    private(set) var deviceID = ""
    private(set) var status: NEVPNStatus = .invalid
    private(set) var busy = false
    private(set) var preferencesLoaded = false
    private(set) var problem: String?
    var hostID = ""

    init(profileName: String = "AXe VPN Agent") {
        self.profileName = profileName
    }

    static func publicDeviceID() async throws -> String {
        try await Task.detached {
            try VPNLink.publicID(secret: AgentIdentity.loadOrCreate())
        }.value
    }

    var canEdit: Bool {
        !busy && (status == .disconnected || status == .invalid)
    }

    var validationProblem: LocalizedStringResource? {
        let id = normalizedID
        guard id.utf8.count == 64, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return "Enter all 64 hexadecimal characters of the Mac ID."
        }
        guard id != deviceID else { return "Use the Mac ID here. This is the device ID." }
        return nil
    }

    private var normalizedID: String {
        hostID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        preferencesLoaded = false
        do {
            deviceID = try await Self.publicDeviceID()
#if targetEnvironment(simulator)
            problem = String(localized: "Use an iPhone or iPad to connect this VPN. Simulator cannot run the packet tunnel.")
#else
            let profiles = try await NETunnelProviderManager.loadAllFromPreferences()
            profile = profiles.first { manager in
                let config = manager.protocolConfiguration as? NETunnelProviderProtocol
                return config?.providerBundleIdentifier == providerID
            }
            let config = profile?.protocolConfiguration as? NETunnelProviderProtocol
            hostID = config?.providerConfiguration?["hostID"] as? String ?? ""
            status = profile?.connection.status ?? .invalid
            preferencesLoaded = true
#endif
        } catch {
            problem = error.localizedDescription
        }
    }

    func connect() async {
        guard preferencesLoaded, canEdit, !deviceID.isEmpty, validationProblem == nil else { return }
        busy = true
        defer { busy = false }
        problem = nil
        hostID = normalizedID
        let manager = profile ?? NETunnelProviderManager()
        let config = NETunnelProviderProtocol()
        config.providerBundleIdentifier = providerID
        config.providerConfiguration = ["hostID": hostID]
        config.serverAddress = "AXe Server"
        manager.localizedDescription = profileName
        manager.protocolConfiguration = config
        manager.isOnDemandEnabled = false
        manager.isEnabled = true
        do {
            try await manager.saveToPreferences()
            profile = manager
            try await manager.loadFromPreferences()
            try manager.connection.startVPNTunnel()
            refreshStatus()
        } catch {
            problem = error.localizedDescription
        }
    }

    func disconnect() {
        profile?.connection.stopVPNTunnel()
        refreshStatus()
    }

    private struct ProfileBusy: LocalizedError {
        var errorDescription: String? {
            String(localized: "Allow the VPN change to finish, then try again.")
        }
    }

    /// A forgotten Mac must no longer be reachable from the VPN switch in Settings.
    func removeProfile(for id: String) async throws {
        guard !busy else { throw ProfileBusy() }
        busy = true
        defer { busy = false }
        let profiles = try await NETunnelProviderManager.loadAllFromPreferences()
        for manager in profiles {
            guard let config = manager.protocolConfiguration as? NETunnelProviderProtocol,
                  config.providerBundleIdentifier == providerID,
                  config.providerConfiguration?["hostID"] as? String == id else { continue }
            manager.connection.stopVPNTunnel()
            try await manager.removeFromPreferences()
            profile = nil
            hostID = ""
            status = .invalid
        }
    }

    func refreshStatus() {
        guard let connection = profile?.connection else { return }
        let previous = status
        status = connection.status
        if status == .disconnected && [.connecting, .connected, .reasserting].contains(previous) {
            connection.fetchLastDisconnectError { [weak self] error in
                Task { @MainActor in
                    guard let self, self.status == .disconnected, !self.busy, let error else { return }
                    self.problem = error.localizedDescription
                }
            }
        }
    }
}
