import Foundation
import IrohLib
import MirrorProtocol
import Observation
import Security

/// A Mac this device has been paired with.
public struct PairedHost: Codable, Identifiable, Equatable {
    public var id: String              // the Mac's iroh endpoint ID
    public var name: String
    public var homeRelay: String       // where the Mac listened when it was paired; empty for iroh's public relays
    public var relays: [String]
    public var paired: Date
    public var vpnHostID: String?
    /// What the Mac's `axe` said it is and can do, when it was paired or last connected to. An
    /// `axe` from before 2.4 says nothing.
    public var hello: MirrorHello?
    /// The Mac has been paired with or connected to by an app that asks what it runs (AXe Mirror
    /// 1.3 or later). Only then does a Mac that said nothing mean an older `axe`: a record from
    /// before that says nothing either, whatever the Mac runs now.
    public var asked: Bool?
    /// Whether this Mac signs builds with the key this device keeps. Nil until someone chooses,
    /// which means it does: a Mac paired before the key was added gets it with no pairing again.
    public var signs: Bool?
    /// The ID of the signing key this device last sent this Mac and the Mac kept. It is what
    /// this device may take back, and all it may.
    public var sentKeyID: String?

    public init(id: String, name: String, homeRelay: String, relays: [String], paired: Date, vpnHostID: String? = nil,
                hello: MirrorHello? = nil, asked: Bool? = nil) {
        self.id = id
        self.name = name
        self.homeRelay = homeRelay
        self.relays = relays
        self.paired = paired
        self.vpnHostID = vpnHostID
        self.hello = hello
        self.asked = asked
    }

    /// Why this Mac has no Developer VPN to connect to, and what to do about it: what its AXe
    /// said it is decides between updating it, installing AXe for Mac, and only pairing again.
    public var developerVPNNotSetUp: String {
        // Not reached since this app had the Developer VPN: nothing is known of the Mac's AXe.
        // The two set it up between them the next time this device connects.
        if hello == nil, asked != true { return "The Developer VPN is set up the next time this device reaches \(name)." }
        guard let gap = MirrorGap.find(.developerVPN, in: hello, of: name, expected: .axe) else {
            return "The Developer VPN could not be set up with \(name). Pair again to set it up."
        }
        let fix = gap.needsUpdate ? "Update AXe on that Mac, or install AXe for Mac." : "Install AXe from Homebrew, or AXe for Mac, on it."
        return "\(gap.text) \(fix) Mirror works as it is."
    }

    /// Pairing again is the way out only when the Mac has the Developer VPN and it still is not
    /// set up; otherwise it is the Mac that needs something, or only a connection.
    public var developerVPNNeedsPairing: Bool {
        vpnHostID == nil && hello?.has(.developerVPN) == true
    }
}

/// What a stream connects to: one of the user's Macs, or the public demo.
public struct StreamDestination: Identifiable, Equatable {
    public var id: String { target.hostID }
    public var title: String
    public var target: MirrorClient.Target
    public var isDemo: Bool

    public init(title: String, target: MirrorClient.Target, isDemo: Bool) {
        self.title = title
        self.target = target
        self.isDemo = isDemo
    }
}

/// The app's state: this device's identity, the Macs it is paired with, and the settings read from
/// DNS when the app starts (the relay list and the configuration record).
@MainActor
@Observable
public final class MirrorModel {
    /// What went wrong removing a Mac's Developer VPN profile, for the screen to say.
    public var vpnRemovalError: String?
    /// This device's Developer VPN identity, once read (`developerVPNID`): it is read as the app
    /// opens, long before a Mac is connected to.
    @ObservationIgnored public private(set) var vpnDeviceID: String?
    private var vpn: (any MirrorVPN)? { MirrorPlatform.current.vpn }
    public private(set) var hosts: [PairedHost] = []
    public private(set) var config = MirrorConfig.builtIn
    /// Our relays in order of preference; empty means iroh's public relays.
    public private(set) var relays: [String] = MirrorRelays.builtIn.own
    /// Every relay a Mac showing a pairing code may be on: all of ours, then the public ones. The
    /// Mac's own choice among equally near relays need not be this device's.
    private var pairingRelays: [String] = MirrorRelays.builtIn.own + MirrorModel.publicRelays
    public private(set) var settingsLoaded = false

    public let identity: Data
    public let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    public let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    /// True when the published settings say this build is too old to connect.
    public var needsUpdate: Bool { config.minimumBuild > build }

    public var demo: StreamDestination? {
        guard let host = config.demoHost else { return nil }
        let candidates = ([config.demoRelay].compactMap { $0 } + relays + Self.publicRelays).uniqued()
        return StreamDestination(title: "Demo simulator", target: .init(hostID: host, relays: candidates), isDemo: true)
    }

    private static let publicRelays = RelayMode.defaultMode().relayMap().urls()
    private let store: URL

    public init() {
        identity = MirrorPlatform.current.identity()
        let folder = MirrorPlatform.current.storage()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = folder.appendingPathComponent("hosts.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: store), let saved = try? decoder.decode([PairedHost].self, from: data) { hosts = saved }
        applyLaunchArguments()
        if let kept = MirrorPlatform.current.signingKeys?.load() {
            signingKey = SigningKeySummary(kept)
        }
        Task { await developerVPNID() }
    }

    /// Reads the relay list and the configuration record. Both fall back to built-in values, so the
    /// app works when DNS does not.
    public func loadSettings() async {
        let now = ProcessInfo.processInfo.systemUptime
        guard MirrorConfig.shouldRead(loaded: settingsLoaded, wasRead: settingsRead, sinceLastTry: now - lastSettingsTry) else { return }
        lastSettingsTry = now
        let seed = MirrorRelays.seed(for: identity)
        async let chosen = MirrorRelays.choose(explicit: nil, seed: seed)
        async let published = Task.detached { MirrorConfig.published() }.value
        let (choice, loaded) = await (chosen, published)
        relays = choice.relays
        pairingRelays = choice.pairingRelays(public: Self.publicRelays)
        if overrides.config == nil, let loaded { config = loaded }
        settingsRead = loaded != nil
        settingsLoaded = true
    }
    /// Whether the published settings could be read, and when that was last tried.
    private var settingsRead = false
    private var lastSettingsTry = -Double.infinity

    public func destination(for host: PairedHost) -> StreamDestination {
        let candidates = ([host.homeRelay].filter { !$0.isEmpty } + host.relays + relays + Self.publicRelays).uniqued()
        return StreamDestination(title: host.name, target: .init(hostID: host.id, relays: candidates), isDemo: false)
    }

    public enum PairFailure: Error, Equatable { case badCode, notFound, refused, badReply, cancelled }

    /// Presents a typed code or a scanned link to the Mac showing it, and stores the Mac on success.
    /// When the task it runs in is cancelled, which is what Cancel on the pairing screen does, it
    /// asks no Mac if it has not yet, and stores none either way: a person who cancelled must not
    /// find a Mac in their list afterwards.
    public func pair(code: String) async -> Result<PairedHost, PairFailure> {
        await loadSettings()
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let name = MirrorPlatform.current.deviceName()
        // A missing VPN entitlement or locked Keychain must not block ordinary Mirror pairing.
        let vpnID = try? await vpn?.publicDeviceID()
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let result = await MirrorPairClient.pair(code: code, name: name, viewerSecret: identity,
                                                 relays: pairingRelays, vpnDeviceID: vpnID, hello: MirrorPlatform.current.hello)
        guard !Task.isCancelled else { return .failure(.cancelled) }
        switch result {
        case .success(let reply):
            var host = PairedHost(id: reply.hostId, name: reply.name, homeRelay: reply.homeRelay,
                                  relays: reply.relays, paired: Date(), vpnHostID: vpnID == nil ? nil : reply.vpnHostID,
                                  hello: reply.hello, asked: true)
            if vpn != nil, let previous = hosts.first(where: { $0.id == host.id }), previous.vpnHostID != host.vpnHostID {
                _ = await removeVPN(for: previous)
                guard !Task.isCancelled else { return .failure(.cancelled) }
            }
            // Pairing again changes nothing about signing. A new Mac signs or not as its owner
            // chose for new Macs, which only means anything once there is a key.
            if let previous = hosts.first(where: { $0.id == host.id }) {
                host.signs = previous.signs
                host.sentKeyID = previous.sentKeyID
            } else if signingKey != nil {
                host.signs = sendsKeyToNewMacs
            }
            hosts.removeAll { $0.id == host.id }
            hosts.append(host)
            save()
            return .success(host)
        case .failure(.badCode): return .failure(.badCode)
        case .failure(.notFound): return .failure(.notFound)
        case .failure(.refused): return .failure(.refused)
        case .failure(.badReply): return .failure(.badReply)
        }
    }

    /// A paired Mac was connected to and said what it is. Its `axe` may have been updated since
    /// it was paired, so what it says now replaces what it said then.
    ///
    /// With it may come the Mac's Developer VPN identity, which was otherwise only learned when
    /// pairing: a Mac paired before this app had the VPN then has it with no pairing again.
    public func heard(_ hello: MirrorHello, vpnHostID: String? = nil, from hostID: String) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { return }
        let known = hosts[index]
        guard known.hello != hello || (vpnHostID != nil && known.vpnHostID != vpnHostID) else { return }
        hosts[index].hello = hello
        save()
        guard let vpnHostID, known.vpnHostID != vpnHostID else { return }
        Task {
            // As pairing again does: the Mac's VPN has a new identity, so the profile for its old one goes.
            guard await removeVPN(for: known), let index = hosts.firstIndex(where: { $0.id == hostID }) else { return }
            hosts[index].vpnHostID = vpnHostID
            save()
        }
    }

    /// How each connected Mac's Wireless Bridge is, by the Mac's ID, as it last said. Nothing
    /// for a Mac that is not connected or has not said: the Developer VPN is then tried as it is.
    public var bridge: [String: MirrorBridgeState] = [:]

    // MARK: Signing

    /// The key this device keeps for its Macs to sign with, without its private part. Nil when
    /// it keeps none, and always on a platform that keeps none (`MirrorPlatform.signingKeys`).
    public private(set) var signingKey: SigningKeySummary?
    /// What each connected Mac says it has, by the Mac's ID. Nothing for a Mac that is not
    /// connected or has not said.
    public private(set) var signing: [String: MirrorSigningState] = [:]
    /// Counts every change to what a Mac should have: a key added or removed, a Mac's switch.
    /// The screen that has a Mac's connection asks that Mac again when it moves.
    public private(set) var signingRevision = 0
    /// Whether a Mac paired from now on is sent the key.
    public var sendsKeyToNewMacs: Bool = UserDefaults.standard.object(forKey: MirrorModel.newMacsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(sendsKeyToNewMacs, forKey: Self.newMacsKey) }
    }
    private static let newMacsKey = "signing.newMacs"
    /// The Macs sent a key on this connection that they did not keep, and the key's ID.
    @ObservationIgnored private var signingTried: [String: String] = [:]
    private var signingKeys: (any SigningKeyBox)? { MirrorPlatform.current.signingKeys }

    public struct SigningKeySummary: Equatable, Sendable {
        public var keyID: String
        public var issuerID: String
        public var added: Date
        /// The team it was made for by signing in here; nil for a key added by hand.
        public var madeFor: String?

        init(_ kept: KeptSigningKey) {
            keyID = kept.key.keyID
            issuerID = kept.key.issuerID
            added = kept.added
            madeFor = kept.madeFor
        }
    }

    /// Keeps `key`. `madeFor` names the team of a key made by signing in to Apple here.
    public func addSigningKey(_ key: MirrorSigningKey, madeFor team: String? = nil) throws {
        guard let signingKeys else { return }
        let kept = KeptSigningKey(key: key, madeFor: team)
        try signingKeys.save(kept)
        signingKey = SigningKeySummary(kept)
        signingTried = [:]
        signingRevision += 1
    }

    /// Stops keeping the key. Each Mac that was sent it gives it up the next time this device
    /// connects to it; Apple goes on taking it until it is revoked in App Store Connect.
    public func removeSigningKey() {
        signingKeys?.remove()
        signingKey = nil
        signingRevision += 1
    }

    public func signs(_ host: PairedHost) -> Bool { host.signs ?? true }

    public func setSigns(_ on: Bool, for hostID: String) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }), signs(hosts[index]) != on else { return }
        hosts[index].signs = on
        signingTried[hostID] = nil
        save()
        signingRevision += 1
    }

    /// A connected Mac said which signing key it has. Returns what to send it, if anything:
    /// the key when it is to sign and has not got it, or the removal of one this device sent
    /// that it is no longer to have.
    public func heardSigning(_ state: MirrorSigningState, from hostID: String) -> SigningSend? {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { return nil }
        signing[hostID] = state
        let host = hosts[index]
        let kept = signingKey?.keyID
        let step = MirrorSigningStep.decide(kept: kept, wanted: signs(host), sent: host.sentKeyID, mac: state,
                                            tried: kept != nil && signingTried[hostID] == kept)
        // What the Mac has of this device's: the key it keeps now, when the Mac has it and was
        // meant to; nothing once the Mac has another, or none.
        let has = state.keyID.flatMap { $0 == kept && signs(host) || $0 == host.sentKeyID ? $0 : nil }
        if has != host.sentKeyID {
            hosts[index].sentKeyID = has
            save()
        }
        switch step {
        case .none:
            return nil
        case .send:
            guard let key = signingKeys?.load()?.key else { return nil }
            signingTried[hostID] = key.keyID
            return .key(key)
        case .takeBack(let keyID):
            return .removal(MirrorSigningRemoval(keyID: keyID))
        }
    }

    /// The Mac is no longer connected: what it said goes, and a key it did not keep may be tried again.
    public func leftSigning(_ hostID: String) {
        signing[hostID] = nil
        signingTried[hostID] = nil
    }

    /// How signing stands with a Mac, from what is kept here and what the Mac last said.
    public func signingStanding(for hostID: String) -> SigningStanding {
        guard let host = hosts.first(where: { $0.id == hostID }) else { return .noKey }
        // Only a Mac that has been asked what it runs can be called older (`PairedHost.asked`).
        if host.hello != nil || host.asked == true,
           let gap = MirrorGap.find(.signing, in: host.hello, of: host.name, expected: .axe) {
            return .unavailable(gap.text, needsUpdate: gap.needsUpdate)
        }
        let mac = signing[hostID]
        guard let kept = signingKey?.keyID else {
            return mac?.keyID.map { .macHasOwn($0) } ?? .noKey
        }
        guard signs(host) else { return .off }
        if mac?.keyID == kept { return .ready }
        if let problem = mac?.problem { return .failed(problem) }
        return .settingUp
    }

    /// The Mac was connected to, and has said all it will about itself.
    public func reached(_ hostID: String) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }), hosts[index].asked != true else { return }
        hosts[index].asked = true
        save()
    }

    /// This device's Developer VPN identity, read once. Nil in a build without the VPN, and when
    /// the Keychain will not give it: Mirror must connect all the same.
    @discardableResult
    public func developerVPNID() async -> String? {
        if let vpnDeviceID { return vpnDeviceID }
        vpnDeviceID = try? await vpn?.publicDeviceID()
        return vpnDeviceID
    }

    public func remove(_ host: PairedHost) {
        guard vpn != nil else {
            hosts.removeAll { $0.id == host.id }
            save()
            return
        }
        Task {
            guard await removeVPN(for: host) else { return }
            hosts.removeAll { $0 == host }
            save()
        }
    }

    private func removeVPN(for host: PairedHost) async -> Bool {
        guard let id = host.vpnHostID, let vpn else { return true }
        do {
            try await vpn.removeProfile(for: id)
            return true
        } catch {
            vpnRemovalError = error.localizedDescription
            return false
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(hosts) else { return }
        try? data.write(to: store, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Launch arguments, for screenshots and tests

    private struct Overrides { var config: MirrorConfig? }
    private var overrides = Overrides()

    /// `-MirrorDemoHost <id>` and `-MirrorDemoRelay <url>` stand in for the published demo host, and
    /// `-MirrorSampleHosts YES` fills the list with example Macs. None of these is used in normal runs.
    private func applyLaunchArguments() {
        let defaults = UserDefaults.standard
        if let host = defaults.string(forKey: "MirrorDemoHost"), !host.isEmpty {
            var forced = MirrorConfig()
            forced.demoHost = host
            forced.demoRelay = defaults.string(forKey: "MirrorDemoRelay")
            overrides.config = forced
            config = forced
        }
        if defaults.bool(forKey: "MirrorSampleHosts") {
            hosts = [
                PairedHost(id: String(repeating: "a", count: 64), name: "Studio MacBook Pro", homeRelay: "", relays: [], paired: Date(timeIntervalSinceNow: -86_400 * 3)),
                PairedHost(id: String(repeating: "b", count: 64), name: "Office Mac mini", homeRelay: "", relays: [], paired: Date(timeIntervalSinceNow: -86_400 * 20)),
            ]
        }
    }
}

/// This device's lasting identity: 32 random bytes in the Keychain, readable only on this device.
/// The public half is the ID a Mac stores when it is paired with this device.
public enum Identity {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.cameroncooke.axemirror.identity",
        kSecAttrAccount as String: "viewer-key",
    ]

    public static func load() -> Data {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &found)
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let fresh = Data(bytes)
        switch MirrorViewerKey.decide(status: status, found: found as? Data, missing: errSecItemNotFound) {
        case .use(let key):
            return key
        case .temporary:
            // Not readable just now. The key that is there is left alone: replacing it would
            // unpair every Mac, for the sake of a Keychain that will answer next time.
            return fresh
        case .create:
            var item = query
            item[kSecValueData as String] = fresh
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(item as CFDictionary, nil) == errSecDuplicateItem {
                // Something is there that is not a key: put this one in its place.
                SecItemUpdate(query as CFDictionary, [kSecValueData as String: fresh] as CFDictionary)
            }
            return fresh
        }
    }
}

extension Array where Element: Hashable {
    /// The elements in order, each once.
    public func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
