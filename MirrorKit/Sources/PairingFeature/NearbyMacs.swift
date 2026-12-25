import Foundation
import MirrorProtocol
import Network
import Observation

/// The Macs on this network that can be paired with, while a pairing screen is looking for them.
/// Being listed pairs nothing: choosing a Mac asks it (`ask`), and the code it then shows, typed
/// on this device, is what pairs. See `MirrorNearby`.
@MainActor
@Observable
public final class NearbyMacs {
    public struct Mac: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        fileprivate let endpoint: NWEndpoint
    }

    public enum Looking: Equatable {
        case idle, looking
        /// The system will not let this app look at the local network until the person allows it.
        case notAllowed
    }

    /// What a Mac that was asked for a code said.
    public struct Answer: Equatable, Sendable {
        public let mac: String
        /// A code is on its screen, or it shows none by itself, or (nil) it did not answer.
        public let shown: Bool?

        /// What to tell the person, on any platform.
        public var note: String {
            switch shown {
            case true?: "A code is on \(mac)’s screen. Type it here."
            case false?: "\(mac) runs axe without the AXe app, so it shows no code by itself. Run axe remote pair on it, then type the code here."
            case nil: "\(mac) did not answer. Check that AXe Server is still on there."
            }
        }
    }

    public private(set) var macs: [Mac] = []
    public private(set) var looking = Looking.idle
    /// The Mac being asked now, by name.
    public private(set) var asking: String?
    /// What the last Mac asked said. It outlives the looking, since the code is typed afterwards.
    public private(set) var answer: Answer?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var ownName: String?

    public init() {}

    /// Starts looking. `excluding` is this device's own name, for a Mac that is on the air itself.
    public func start(excluding ownName: String? = nil) {
        guard browser == nil else { return }
        self.ownName = ownName
        answer = nil
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: MirrorNearby.serviceType, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.browser != nil else { return }
                switch state {
                case .ready: self.looking = .looking
                case .waiting(let error), .failed(let error): self.looking = Self.isDenied(error) ? .notAllowed : .looking
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.mac)
            Task { @MainActor in self?.show(found) }
        }
        looking = .looking
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        macs = []
        looking = .idle
    }

    /// Asks a Mac to show a pairing code, as `name`. True when the Mac says a code is on its
    /// screen, false when it shows nothing (it runs `axe` alone: `axe remote pair` there gives the
    /// code), nil when it did not answer.
    @discardableResult
    public func ask(_ mac: Mac, as name: String) async -> Bool? {
        asking = mac.name
        let shown = await Self.ask(mac.endpoint, as: name)
        asking = nil
        answer = Answer(mac: mac.name, shown: shown)
        return shown
    }

    private func show(_ found: [Mac]) {
        guard browser != nil else { return }
        var byName: [String: Mac] = [:]
        for mac in found where mac.name != ownName { byName[mac.name] = mac }
        macs = byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private nonisolated static func mac(_ result: NWBrowser.Result) -> Mac? {
        guard case .service(let name, _, _, _) = result.endpoint else { return nil }
        let shown = MirrorNearby.tidy(name)
        return shown.isEmpty ? nil : Mac(name: shown, endpoint: result.endpoint)
    }

    private nonisolated static func isDenied(_ error: NWError) -> Bool {
        // kDNSServiceErr_PolicyDenied: the Local Network switch for this app is off, or not yet answered.
        if case .dns(let code) = error { return code == -65570 }
        return false
    }

    private nonisolated static func ask(_ endpoint: NWEndpoint, as name: String) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let queue = DispatchQueue(label: "axe.nearby.ask")
            let connection = NWConnection(to: endpoint, using: .tcp)
            var answered = false
            let finish: (Bool?) -> Void = { shown in
                guard !answered else { return }
                answered = true
                connection.cancel()
                continuation.resume(returning: shown)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: MirrorNearby.line(MirrorNearby.Knock(name: name)), completion: .contentProcessed { error in
                        if error != nil { finish(nil) }
                    })
                    connection.receive(minimumIncompleteLength: 1, maximumLength: MirrorNearby.longestMessage) { data, _, _, _ in
                        finish(MirrorNearby.answer(in: data ?? Data())?.shown)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) { finish(nil) }
        }
    }
}
