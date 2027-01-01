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
    /// The last connection started here never came up: the Mac did not answer. Whoever shows it
    /// knows the Mac's name and says what to check.
    private(set) var noAnswer = false
    /// A connection started here: asked for, then seen under way. One that ends before it was
    /// ever connected got no answer.
    private var asked = false
    private var underWay = false
    private var wasConnected = false
    private var stoppedHere = false
    /// When the connection under way was asked for, and whether it is already a second try.
    private var askedAt: Date?
    private var secondTry = false
    /// The peer whose hello allowed the relay for the current connection request.
    private var pairingRelayHostID: String?
    private var deviceDiscoveryHostID: String?
    var hostID = ""

    init(profileName: String = "AXe VPN Agent") {
        self.profileName = profileName
    }

#if targetEnvironment(simulator)
    /// A simulator has no packet tunnel. With `AXE_VPN_REHEARSAL` set, the statuses are played
    /// with nothing behind them, so that these screens can be looked at and tested there.
    static let rehearsal = ProcessInfo.processInfo.environment["AXE_VPN_REHEARSAL"] != nil
#endif

    /// A start that ends within this many seconds was refused by iOS, not left unanswered by
    /// the Mac: the tunnel waits 20 seconds for a Mac before it gives up.
    static let refusedWithin: TimeInterval = 5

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
            if Self.rehearsal {
                status = .disconnected
                preferencesLoaded = true
            } else {
                problem = String(localized: "Use an iPhone or iPad to connect this VPN. Simulator cannot run the packet tunnel.")
            }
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

    /// `pairingRelay` and `deviceDiscovery` say what the Mac's hello names: first-time Xcode
    /// pairing through this device, and finding this device from its own record. Without them
    /// the VPN is as it was before either.
    func connect(pairingRelay: Bool = false, deviceDiscovery: Bool = false) async {
        await connect(again: false, pairingRelayHostID: pairingRelay ? normalizedID : nil,
                      deviceDiscoveryHostID: deviceDiscovery ? normalizedID : nil)
    }

    /// Connects as the saved profile last did: the same Mac, and the same asked of it. For a
    /// connection picked up again moments after it was put down, as around an update of this
    /// app, when the Mac is the one that was just answering. A start that leaves these out
    /// gets a tunnel that never tells the Mac where this device is, and Xcode never connects.
    func reconnect() async {
        let saved = (profile?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        let sameMac = saved?["hostID"] as? String == normalizedID
        await connect(pairingRelay: sameMac && saved?["pairAdvertise"] as? String == "1",
                      deviceDiscovery: sameMac && saved?["deviceDiscovery"] as? String == "1")
    }

    private func connect(again: Bool, pairingRelayHostID: String?, deviceDiscoveryHostID: String?) async {
        guard preferencesLoaded, canEdit, !deviceID.isEmpty, validationProblem == nil else { return }
        busy = true
        defer { busy = false }
        problem = nil
        noAnswer = false
        asked = false
        underWay = false
        stoppedHere = false
        secondTry = again
        hostID = normalizedID
        self.pairingRelayHostID = pairingRelayHostID
        self.deviceDiscoveryHostID = deviceDiscoveryHostID
#if targetEnvironment(simulator)
        if Self.rehearsal {
            // As long as saving the profile takes, then as long as the tunnel takes.
            try? await Task.sleep(for: .seconds(0.6))
            status = .connecting
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                status = .connected
            }
            return
        }
#endif
        let manager = profile ?? NETunnelProviderManager()
        let config = NETunnelProviderProtocol()
        config.providerBundleIdentifier = providerID
        var providerConfiguration: [String: Any] = ["hostID": hostID]
        // Only what the Mac's own hello names is asked of it. A retry keeps that for the same
        // Mac; a saved profile says nothing about what a Mac can do now.
        if pairingRelayHostID == hostID { providerConfiguration["pairAdvertise"] = "1" }
        if deviceDiscoveryHostID == hostID { providerConfiguration["deviceDiscovery"] = "1" }
        config.providerConfiguration = providerConfiguration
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
            asked = true
            askedAt = Date()
            refreshStatus()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Moves the VPN from the Mac it is on to another. There is one VPN, for one Mac at a time,
    /// so the tunnel to the first Mac is stopped, and started for this one once it has.
    func switchTo(_ id: String, pairingRelay: Bool, deviceDiscovery: Bool) async {
        guard preferencesLoaded, !busy else { return }
        if !canEdit {
            busy = true
            disconnect()
            // From here the VPN is this Mac's: the other Mac's screens say it is off there.
            hostID = id
            let deadline = Date().addingTimeInterval(10)
            while status != .disconnected, status != .invalid, Date() < deadline {
                try? await Task.sleep(for: .seconds(0.2))
                refreshStatus()
            }
            busy = false
        }
        guard canEdit else {
            problem = String(localized: "The VPN did not disconnect. Turn it off in Settings, then connect again.")
            return
        }
        hostID = id
        await connect(pairingRelay: pairingRelay, deviceDiscovery: deviceDiscovery)
    }

    func disconnect() {
        stoppedHere = true
        asked = false
        underWay = false
#if targetEnvironment(simulator)
        if Self.rehearsal { status = .disconnected }
#endif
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
        status = connection.status
        switch status {
        case .connecting:
            if asked { underWay = true }
        case .connected, .reasserting:
            asked = false
            underWay = false
            wasConnected = true
            noAnswer = false
        case .disconnected, .invalid:
            // The status passes through "disconnecting" on its way here, so what went before is
            // remembered, not read off the status before this one.
            if asked, underWay {
                asked = false
                underWay = false
                if !secondTry, !stoppedHere, let askedAt, Date().timeIntervalSince(askedAt) < Self.refusedWithin {
                    // Over at once: iOS would not start the tunnel, which waits far longer than
                    // this for a Mac. It refuses the first start after the app was updated,
                    // while the copy it replaced is still on its books, and takes the next. So
                    // one more try before anything is said.
                    busy = true
                    let pairingRelayHostID = self.pairingRelayHostID
                    let deviceDiscoveryHostID = self.deviceDiscoveryHostID
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        busy = false
                        await connect(again: true, pairingRelayHostID: pairingRelayHostID,
                                      deviceDiscoveryHostID: deviceDiscoveryHostID)
                    }
                } else {
                    // It never connected: the tunnel gave up waiting for the Mac.
                    noAnswer = true
                }
            } else if wasConnected, !stoppedHere {
                connection.fetchLastDisconnectError { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.status == .disconnected, !self.busy, let error else { return }
                        self.problem = error.localizedDescription
                    }
                }
            }
            wasConnected = false
        default:
            break
        }
    }
}
