import Foundation
import Observation

/// Keeps the two services the way the person left the switches, through `axe`.
///
/// The status comes from one place only, the `axe remote status --watch` stream, in the order
/// `axe` printed it. A start or stop is sent, and then the stream is waited on to show it; nothing
/// is assumed from the command having returned. That is what makes a crash, a restart and a stop
/// from Terminal each look like what they are.
@MainActor @Observable
public final class RemoteController {
    public private(set) var status: RemoteStatus?
    /// `axe` itself cannot be used: missing, or too old.
    public private(set) var problem: AxeProblem?
    public private(set) var plans: [ServiceKind: ServicePlan] = [.server: .init(), .bridge: .init()]
    public private(set) var pending: [ServiceKind: PendingChange] = [:]
    /// The paired devices; nil until they have been read.
    public private(set) var devices: [PairedDevice]?
    public private(set) var setup: BridgeSetup?
    public private(set) var online = true
    public private(set) var activity = ActivityLog()
    /// The last thing that went wrong with something the person asked for, such as removing a device.
    public var notice: String?

    public let settings: RemoteSettings
    public let timing: RetryTiming
    /// A service was left off, or `axe` cannot be used: worth a notification.
    @ObservationIgnored public var onAttention: ((String, String) -> Void)?
    /// The person turned the bridge on and it is not set up: show them how.
    @ObservationIgnored public var onNeedsSetup: (() -> Void)?
    /// A device on this network asked this Mac for a pairing code: show it one.
    @ObservationIgnored public var onPairRequest: ((PairRequest) -> Void)?
    @ObservationIgnored private var shownRequest: PairRequest?

    @ObservationIgnored private var client: any AxeControlling
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var network: Task<Void, Never>?
    @ObservationIgnored private var retries: [ServiceKind: Task<Void, Never>] = [:]
    @ObservationIgnored private var graces: [ServiceKind: Task<Void, Never>] = [:]
    @ObservationIgnored private var adopted = false
    @ObservationIgnored private var asked: Set<ServiceKind> = []

    public init(client: any AxeControlling, settings: RemoteSettings, timing: RetryTiming = .init(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.settings = settings
        self.timing = timing
        self.now = now
    }

    public var axeVersion: String? { status?.axe }

    public func presentation(at date: Date? = nil) -> MenuPresentation {
        Presenter.menu(.init(status: status, plans: plans, pending: pending, setup: setup, paired: devices?.count,
                             online: online, problem: problem, now: date ?? now(), timing: timing))
    }

    // MARK: Starting and stopping the app's own work

    /// Begins watching. `connectivity` is this Mac's network, up or down.
    public func launch(connectivity: AsyncStream<Bool>? = nil) {
        guard watching == nil else { return }
        watching = Task { [weak self] in await self?.watch() }
        if let connectivity {
            network = Task { [weak self] in
                for await up in connectivity { self?.online = up }
            }
        }
        Task { await refreshDevices() }
    }

    /// Uses another copy of `axe` from now on.
    public func use(_ client: any AxeControlling) {
        self.client = client
        watching?.cancel()
        watching = nil
        status = nil
        problem = nil
        pending = [:]
        launch()
        Task { await refreshSetup() }
    }

    /// Stops watching, and with `stopServices` stops what is running under this app's control.
    /// Returns the services that were running, for an update to start again afterwards.
    @discardableResult
    public func shutdown(stopServices: Bool) async -> [ServiceKind] {
        let running = halt()
        if stopServices { await Self.stop(running, with: client) }
        return running
    }

    /// Stops watching and deciding, at once, and says which services are running.
    public func halt() -> [ServiceKind] {
        watching?.cancel()
        network?.cancel()
        (Array(retries.values) + Array(graces.values)).forEach { $0.cancel() }
        return ServiceKind.allCases.filter { status?[$0].isUp == true }
    }

    /// The `axe` in use, for `stop(_:with:)`.
    public var axe: any AxeControlling { client }

    /// Stops services without needing the main actor: an app that is quitting cannot count on its main queue.
    public nonisolated static func stop(_ kinds: [ServiceKind], with client: any AxeControlling) async {
        await withTaskGroup(of: Void.self) { group in
            for kind in kinds { group.addTask { try? await client.stop(kind) } }
        }
    }

    private func watch() async {
        var delay = 0.5
        var failures = 0
        while !Task.isCancelled {
            do {
                for try await status in client.watch() {
                    delay = 0.5
                    failures = 0
                    problem = nil
                    apply(status)
                }
            } catch let found as AxeProblem {
                failures += 1
                // A missing or outdated axe will not mend itself; anything else gets a second try first.
                let certain: Bool = switch found { case .missing, .tooOld: true; default: failures > 1 }
                if certain, problem != found {
                    problem = found
                    status = nil
                    onAttention?("AXe cannot use this copy of axe", found.errorDescription ?? "")
                }
            } catch {}
            if Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 10)
        }
    }

    // MARK: The status

    private func apply(_ status: RemoteStatus) {
        if !adopted {
            adopted = true
            // What runs when the app opens: what Settings says, and whatever is already running.
            for kind in ServiceKind.allCases {
                plans[kind]?.wanted = settings.startsOnOpen(kind) || settings.resume.contains(kind.rawValue) || status[kind].isUp
            }
            settings.resume = []
            // What a device asked before the app opened was answered then, with "no code is shown":
            // opening the app does not go back on that.
            shownRequest = status.server.pairRequest
            Task { await refreshSetup() }
        }
        self.status = status
        if let request = PairRequest.toShow(status.server.pairRequest, after: shownRequest, now: now()) {
            shownRequest = request
            onPairRequest?(request)
        }
        activity.merge((status.server.activity ?? []) + (status.bridge.activity ?? []))
        for kind in ServiceKind.allCases {
            let up = status[kind].isUp
            if (pending[kind] == .starting && up) || (pending[kind] == .stopping && !up) { settle(kind) }
        }
        reconcile()
    }

    private func settle(_ kind: ServiceKind) {
        pending[kind] = nil
        graces[kind]?.cancel()
        graces[kind] = nil
    }

    private func reconcile() {
        guard let status, problem == nil else { return }
        for kind in ServiceKind.allCases where pending[kind] == nil {
            guard var plan = plans[kind] else { continue }
            // Nothing can start until a valid Xcode is selected. That is waited for, and is not a
            // failure to count: the service starts by itself when one is.
            if status.needsXcode, plan.wanted, !status[kind].isUp { continue }
            let before = plan
            let action = Reconciler.decide(&plan, status[kind], now: now(), timing: timing)
            plans[kind] = plan
            remark(kind, before: before, after: plan)
            switch action {
            case .none: break
            case .start: begin(kind)
            case .stop: end(kind)
            case .retry(let at): wake(kind, at: at)
            }
        }
    }

    private func remark(_ kind: ServiceKind, before: ServicePlan, after: ServicePlan) {
        if after.gaveUp != nil, before.gaveUp == nil {
            activity.note("\(kind.title) was left off after stopping \(timing.giveUpAfter) times", at: now())
            onAttention?("\(kind.title) has stopped", "It stopped \(timing.giveUpAfter) times in a row, so it has been left off.")
        } else if after.failures > before.failures {
            activity.note("\(kind.title) stopped unexpectedly", at: now())
        }
        if after.stoppedElsewhere, !before.stoppedElsewhere {
            activity.note("\(kind.title) was stopped from Terminal", at: now())
        }
        if after.startedElsewhere, !before.startedElsewhere {
            activity.note("\(kind.title) was started from Terminal", at: now())
        }
    }

    private func wake(_ kind: ServiceKind, at date: Date) {
        retries[kind]?.cancel()
        let seconds = max(0, date.timeIntervalSince(now()))
        retries[kind] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.reconcile()
        }
    }

    // MARK: Starting and stopping a service

    private func begin(_ kind: ServiceKind) {
        let again = (plans[kind]?.failures ?? 0) > 0
        let byHand = asked.remove(kind) != nil
        pending[kind] = .starting
        plans[kind]?.began()
        let client = client
        let nearby = settings.showsToNearby
        Task { [weak self] in
            do {
                if kind == .bridge {
                    // Looked at before every start: a bridge that is not set up is not a failure to retry.
                    let setup = try await client.bridgeSetup(.init(), capture: true)
                    guard let self else { return }
                    self.setup = setup
                    if setup.problem != nil {
                        self.plans[kind]?.set(false)
                        self.settle(kind)
                        if byHand { self.onNeedsSetup?() }
                        return
                    }
                }
                try await client.start(kind, nearby: nearby)
                guard let self else { return }
                if again { self.activity.note("\(kind.title) restarted", at: self.now()) }
                self.grace(kind) { controller in
                    controller.fail(kind, "It did not start.")
                }
            } catch {
                self?.settle(kind)
                self?.fail(kind, (error as? AxeProblem)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func end(_ kind: ServiceKind) {
        pending[kind] = .stopping
        retries[kind]?.cancel()
        let client = client
        Task { [weak self] in
            do {
                try await client.stop(kind)
                self?.grace(kind) { $0.reconcile() }
            } catch {
                self?.settle(kind)
                self?.notice = "\(kind.title) could not be stopped. \((error as? AxeProblem)?.errorDescription ?? "")"
            }
        }
    }

    /// The command went through. If the status has not shown it by the end of the grace, stop waiting.
    private func grace(_ kind: ServiceKind, otherwise: @escaping @MainActor (RemoteController) -> Void) {
        guard pending[kind] != nil else { return }
        graces[kind]?.cancel()
        let seconds = timing.commandGrace
        graces[kind] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.pending[kind] != nil else { return }
            self.pending[kind] = nil
            otherwise(self)
        }
    }

    private func fail(_ kind: ServiceKind, _ reason: String) {
        guard var plan = plans[kind], plan.wanted else { return }
        let before = plan
        Reconciler.failed(&plan, reason, now: now(), timing: timing)
        plans[kind] = plan
        remark(kind, before: before, after: plan)
        reconcile()
    }

    // MARK: What the person does

    public func set(_ kind: ServiceKind, on: Bool) {
        guard pending[kind] == nil else { return }
        plans[kind]?.set(on)
        retries[kind]?.cancel()
        if on {
            asked.insert(kind)
            // A failure left showing from before is not counted against this start.
            plans[kind]?.counted = true
            plans[kind]?.retryAt = now()
        }
        reconcile()
    }

    public func tryNow(_ kind: ServiceKind) {
        guard plans[kind]?.retryAt != nil else { return }
        plans[kind]?.retryAt = now()
        reconcile()
    }

    public func refreshDevices() async {
        guard let listed = try? await client.devices() else { return }
        devices = listed
    }

    /// The paired devices and what the bridge needs, read together: neither waits for the other.
    public func refreshDevicesAndSetup() async {
        async let listed: Void = refreshDevices()
        await refreshSetup()
        await listed
    }

    /// The bridge is running for one device while another is chosen. It goes on serving the
    /// first until it is turned off and on: a choice does not take a running bridge away from
    /// the device that is using it.
    public var bridgeServesAnother: (serving: String, chosen: String)? {
        guard let bridge = status?.bridge, bridge.isUp, let serving = bridge.forDevice, let chosen = setup?.phone,
              serving.id != chosen.id else { return nil }
        return (serving.name, chosen.name)
    }

    /// Reads what the bridge needs. `capture` also looks for the iPhone on this Mac's Wi-Fi.
    @discardableResult
    public func refreshSetup(_ choice: BridgeChoice = .init(), capture: Bool = false) async -> BridgeSetup? {
        guard let found = try? await client.bridgeSetup(choice, capture: capture) else { return setup }
        setup = found
        return found
    }

    public func unpair(_ device: PairedDevice) async {
        do {
            try await client.unpair(device.id)
        } catch {
            notice = "\(device.name) could not be removed. \((error as? AxeProblem)?.errorDescription ?? "")"
        }
        await refreshDevicesAndSetup()
    }

    /// A pairing code and then the device that used it, from `axe remote pair`.
    public func pair() -> AsyncThrowingStream<PairEvent, Error> { client.pair() }
}
