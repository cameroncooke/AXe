import Foundation

/// The two things AXe Remote runs. The raw values are the names `axe remote service` takes.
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

public struct ServiceEntry: Codable, Equatable, Sendable {
    public var state: ServiceState
    public var detail: String?
    public var pid: Int?
    public var step: String?
    public var devices: [ConnectedDevice]?
    public var activity: [ActivityItem]?
    public var busy: Bool?

    public init(_ state: ServiceState, detail: String? = nil, pid: Int? = nil, step: String? = nil,
                devices: [ConnectedDevice]? = nil, activity: [ActivityItem]? = nil, busy: Bool? = nil) {
        self.state = state
        self.detail = detail
        self.pid = pid
        self.step = step
        self.devices = devices
        self.activity = activity
        self.busy = busy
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

    public init(schema: Int = RemoteStatus.schema, axe: String = "", server: ServiceEntry, bridge: ServiceEntry) {
        self.schema = schema
        self.axe = axe
        self.server = server
        self.bridge = bridge
    }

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

    public init(id: String, name: String, paired: Date, vpnDeviceID: String? = nil) {
        self.id = id
        self.name = name
        self.paired = paired
        self.vpnDeviceID = vpnDeviceID
    }

    public var hasDeveloperVPN: Bool { vpnDeviceID?.isEmpty == false }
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

        public init(code: String, message: String) {
            self.code = code
            self.message = message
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

    public init(available: Bool = true, paired: [Phone] = [], phone: Phone? = nil, xcodeDevices: [XcodeDevice] = [],
                xcodeDevice: XcodeDevice? = nil, seen: Bool = false, interface: String? = nil, problem: Problem? = nil) {
        self.available = available
        self.paired = paired
        self.phone = phone
        self.xcodeDevices = xcodeDevices
        self.xcodeDevice = xcodeDevice
        self.seen = seen
        self.interface = interface
        self.problem = problem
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
        case .tooOld(let version): "This copy of axe\(version.map { " (\($0))" } ?? "") is too old for AXe Remote."
        case .failed(let message): message
        case .timedOut: "axe did not answer in time."
        }
    }
}
