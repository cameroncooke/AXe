import Foundation

/// The two things the AXe app runs. The raw values are the names `axe remote service` takes.
public enum ServiceKind: String, CaseIterable, Sendable, Codable {
    case server, bridge

    public var title: String {
        switch self {
        case .server: "AXe Server"
        case .bridge: "Wireless Bridge"
        }
    }
}

/// A service's state as `axe remote status` gives it. A state this app has not heard of is
/// `unknown`, so a newer `axe` never stops the app reading the rest.
public enum ServiceState: String, Sendable, Codable {
    case stopped, starting, running, ready, connected, waiting, offline, failed, external, unknown

    public init(from decoder: Decoder) throws {
        self = ServiceState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct ConnectedDevice: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var simulator: String?
    public var path: String?

    public init(id: String = "", name: String, simulator: String? = nil, path: String? = nil) {
        self.id = id
        self.name = name
        self.simulator = simulator
        self.path = path
    }
}

public struct ActivityItem: Codable, Hashable, Sendable {
    public var at: Date
    public var text: String

    public init(at: Date, text: String) {
        self.at = at
        self.text = text
    }
}

/// A device on this network that found this Mac and asked it for a pairing code. Asking pairs
/// nothing: the code the app then shows, typed on the device, is what pairs.
public struct PairRequest: Codable, Equatable, Sendable {
    public var name: String
    public var at: Date

    public init(name: String, at: Date) {
        self.name = name
        self.at = at
    }

    /// How long after it was made a request is still worth a window: one from before the app
    /// opened, or that the status has carried for an hour, is not somebody waiting now.
    public static let lifetime: TimeInterval = 60

    /// The request to show now, given the last one shown: a new one, made a moment ago.
    public static func toShow(_ request: PairRequest?, after shown: PairRequest?, now: Date) -> PairRequest? {
        guard let request, request != shown else { return nil }
        if let shown, request.at <= shown.at { return nil }
        let age = now.timeIntervalSince(request.at)
        return age >= -5 && age <= lifetime ? request : nil
    }
}

public struct ServiceEntry: Codable, Equatable, Sendable {
    public var state: ServiceState
    public var detail: String?
    public var pid: Int?
    public var step: String?
    public var devices: [ConnectedDevice]?
    public var activity: [ActivityItem]?
    public var busy: Bool?
    public var pairRequest: PairRequest?
    /// The device the bridge was started for, which it serves until it is stopped.
    public var forDevice: ConnectedDevice?
    /// That device is being paired with Xcode for the first time, and this is the code to type on it.
    public var xcodePairing: XcodePairing?
    /// The bridge's state in a word or two, and how it stands ("good", "busy" or "warn"), as
    /// `axe` says them. This app shows them and does not work them out.
    public var title: String?
    public var tone: String?

    public struct XcodePairing: Codable, Equatable, Sendable {
        public var code: String
        /// The code as a person reads it, and what to say beside it.
        public var shown: String?
        public var prompt: String?

        public init(code: String, shown: String? = nil, prompt: String? = nil) {
            self.code = code
            self.shown = shown
            self.prompt = prompt
        }
    }

    public init(_ state: ServiceState, detail: String? = nil, pid: Int? = nil, step: String? = nil,
                devices: [ConnectedDevice]? = nil, activity: [ActivityItem]? = nil, busy: Bool? = nil,
                pairRequest: PairRequest? = nil, forDevice: ConnectedDevice? = nil, xcodePairing: XcodePairing? = nil,
                title: String? = nil, tone: String? = nil) {
        self.title = title
        self.tone = tone
        self.state = state
        self.detail = detail
        self.pid = pid
        self.step = step
        self.devices = devices
        self.activity = activity
        self.busy = busy
        self.pairRequest = pairRequest
        self.forDevice = forDevice
        self.xcodePairing = xcodePairing
    }

    /// A host of this service is running under `axe remote service`, whatever it is doing.
    public var isUp: Bool {
        switch state {
        case .starting, .running, .ready, .connected, .waiting, .offline, .unknown: true
        case .failed: pid != nil
        case .stopped, .external: false
        }
    }
}

public struct RemoteStatus: Codable, Equatable, Sendable {
    /// The shape this app reads. `axe` raises its number when an older reader could no longer read it.
    public static let schema = 1

    public var schema: Int
    public var axe: String
    public var server: ServiceEntry
    public var bridge: ServiceEntry
    /// False when no valid Xcode is selected on this Mac (`xcode-select`); absent otherwise.
    public var xcodeSelected: Bool?

    public init(schema: Int = RemoteStatus.schema, axe: String = "", server: ServiceEntry, bridge: ServiceEntry, xcodeSelected: Bool? = nil) {
        self.schema = schema
        self.axe = axe
        self.server = server
        self.bridge = bridge
        self.xcodeSelected = xcodeSelected
    }

    /// Nothing can start until the person selects an Xcode. Neither `axe` nor the app picks one.
    public var needsXcode: Bool { xcodeSelected == false }

    public subscript(kind: ServiceKind) -> ServiceEntry {
        get { kind == .server ? server : bridge }
        set { if kind == .server { server = newValue } else { bridge = newValue } }
    }
}

public struct PairedDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var paired: Date
    public var vpnDeviceID: String?
    /// What the device's app said it is, when it paired or last connected. An AXe Mirror from
    /// before 1.3 says nothing, and neither does an `axe` from before 2.4 pass it on.
    public var app: App?

    public struct App: Codable, Equatable, Sendable {
        public var product: String
        public var version: String

        public init(product: String, version: String) {
            self.product = product
            self.version = version
        }
    }

    public init(id: String, name: String, paired: Date, vpnDeviceID: String? = nil, app: App? = nil) {
        self.id = id
        self.name = name
        self.paired = paired
        self.vpnDeviceID = vpnDeviceID
        self.app = app
    }

    public var hasDeveloperVPN: Bool { vpnDeviceID?.isEmpty == false }
    /// "AXe Mirror 1.3", when the app has said.
    public var appTitle: String? { app.map { "\($0.product) \($0.version)" } }
    /// Another Mac, paired to look at this one's simulators.
    public var isMac: Bool { app?.product == "AXe for Mac" }
}

/// What `axe remote service setup bridge --json` prints.
public struct BridgeSetup: Codable, Equatable, Sendable {
    public struct Phone: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var bridgeID: String?

        public init(id: String, name: String, bridgeID: String? = nil) {
            self.id = id
            self.name = name
            self.bridgeID = bridgeID
        }
    }

    public struct XcodeDevice: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var udid: String
        public var id: String { udid }

        public init(name: String, udid: String) {
            self.name = name
            self.udid = udid
        }
    }

    public struct Problem: Codable, Equatable, Sendable {
        public var code: String
        public var message: String
        /// Whether going through the set-up can clear it, which it can unless `axe` says not.
        public var setUp: Bool?
        /// Looking for the device on this Mac's Wi-Fi clears it, as turning the bridge on does:
        /// nothing to warn of beforehand.
        public var clearedByLooking: Bool?

        public init(code: String, message: String, setUp: Bool? = nil, clearedByLooking: Bool? = nil) {
            self.code = code
            self.message = message
            self.setUp = setUp
            self.clearedByLooking = clearedByLooking
        }
    }

    /// One line of the check-list, as `axe` made it.
    public struct Step: Codable, Equatable, Sendable {
        public var text: String
        public var done: Bool

        public init(text: String, done: Bool) {
            self.text = text
            self.done = done
        }
    }

    public var available: Bool
    public var paired: [Phone]
    public var phone: Phone?
    public var xcodeDevices: [XcodeDevice]
    public var xcodeDevice: XcodeDevice?
    public var seen: Bool
    public var interface: String?
    public var problem: Problem?
    /// The device is found over its Developer VPN: it need never have been on this Mac's
    /// network, and one Xcode does not know is paired from its own Settings.
    public var overVPN: Bool?
    /// Where the chosen device stands, in a line, and the check-list of what the bridge needs.
    public var summary: String?
    public var steps: [Step]?

    public init(available: Bool = true, paired: [Phone] = [], phone: Phone? = nil, xcodeDevices: [XcodeDevice] = [],
                xcodeDevice: XcodeDevice? = nil, seen: Bool = false, interface: String? = nil, problem: Problem? = nil,
                overVPN: Bool? = nil, summary: String? = nil, steps: [Step]? = nil) {
        self.summary = summary
        self.steps = steps
        self.available = available
        self.paired = paired
        self.phone = phone
        self.xcodeDevices = xcodeDevices
        self.xcodeDevice = xcodeDevice
        self.seen = seen
        self.interface = interface
        self.problem = problem
        self.overVPN = overVPN
    }
}

/// What `axe signing status --json` prints: the App Store Connect key kept on this Mac, from which
/// a payload for a cloud agent is made. `axe` keeps the key and makes the payload; the app asks.
public struct SigningStatus: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
        public var keyID: String
        public var issuerID: String
        public var added: Date?
        /// The key ID as a screen shows it, most of it hidden, as `axe` says it.
        public var shown: String
        /// Where it is kept: "your Keychain".
        public var place: String?

        public init(keyID: String, issuerID: String, added: Date? = nil, shown: String, place: String? = nil) {
            self.keyID = keyID
            self.issuerID = issuerID
            self.added = added
            self.shown = shown
            self.place = place
        }
    }

    public var kept: Key?

    public init(kept: Key? = nil) {
        self.kept = kept
    }
}

/// What `axe signing payload --json` prints: where the zip is, and what to send with it.
public struct SigningPayload: Codable, Equatable, Sendable {
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// What `axe signing payload --secret --json` prints: the payload as one line, and the name a
/// saved cloud environment stores it under.
public struct SigningSecret: Codable, Equatable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct BridgeChoice: Equatable, Sendable {
    public var viewer: String?
    public var udid: String?

    public init(viewer: String? = nil, udid: String? = nil) {
        self.viewer = viewer
        self.udid = udid
    }
}

public enum PairEvent: Equatable, Sendable {
    case code(code: String, link: String, expires: Date)
    case paired(name: String)
}

/// Why `axe` could not be used at all, as opposed to a service that failed.
public enum AxeProblem: Error, Equatable, Sendable, LocalizedError {
    case missing(path: String)
    case tooOld(version: String?)
    case failed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .missing(let path): "There is no axe at \(path)."
        case .tooOld(let version): "This copy of axe\(version.map { " (\($0))" } ?? "") is too old for the AXe app."
        case .failed(let message): message
        case .timedOut: "axe did not answer in time."
        }
    }
}
