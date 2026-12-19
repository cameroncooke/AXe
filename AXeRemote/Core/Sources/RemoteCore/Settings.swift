import Foundation
import Network
import Observation

/// What the person chose in Settings and in the welcome window, kept in the app's preferences.
@MainActor @Observable
public final class RemoteSettings {
    @ObservationIgnored private let store: UserDefaults

    public var startServerOnOpen: Bool { didSet { store.set(startServerOnOpen, forKey: "startServerOnOpen") } }
    public var startBridgeOnOpen: Bool { didSet { store.set(startBridgeOnOpen, forKey: "startBridgeOnOpen") } }
    public var stopOnQuit: Bool { didSet { store.set(stopOnQuit, forKey: "stopOnQuit") } }
    public var showsActivityInIcon: Bool { didSet { store.set(showsActivityInIcon, forKey: "showsActivityInIcon") } }
    public var notifies: Bool { didSet { store.set(notifies, forKey: "notifies") } }
    public var welcomed: Bool { didSet { store.set(welcomed, forKey: "welcomed") } }
    /// Another copy of `axe` to use in place of the one inside the app; nil for the app's own.
    public var axePath: String? { didSet { store.set(axePath, forKey: "axePath") } }
    /// The services that were running when the app quit to install an update, to be started again.
    public var resume: [String] { didSet { store.set(resume, forKey: "resume") } }

    public init(store: UserDefaults = .standard) {
        self.store = store
        store.register(defaults: ["stopOnQuit": true, "showsActivityInIcon": true, "notifies": true])
        startServerOnOpen = store.bool(forKey: "startServerOnOpen")
        startBridgeOnOpen = store.bool(forKey: "startBridgeOnOpen")
        stopOnQuit = store.bool(forKey: "stopOnQuit")
        showsActivityInIcon = store.bool(forKey: "showsActivityInIcon")
        notifies = store.bool(forKey: "notifies")
        welcomed = store.bool(forKey: "welcomed")
        axePath = store.string(forKey: "axePath")
        resume = store.stringArray(forKey: "resume") ?? []
    }

    public func startsOnOpen(_ kind: ServiceKind) -> Bool {
        kind == .server ? startServerOnOpen : startBridgeOnOpen
    }

    public func setStartsOnOpen(_ kind: ServiceKind, _ on: Bool) {
        if kind == .server { startServerOnOpen = on } else { startBridgeOnOpen = on }
    }
}

/// Whether this Mac has a network at all, as macOS sees it.
public enum Connectivity {
    /// True or false now, and again on each change.
    public static func updates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "axe.remote.connectivity"))
        }
    }
}
