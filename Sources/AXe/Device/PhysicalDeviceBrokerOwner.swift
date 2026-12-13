import FBControlCore
import Foundation
import FBSimulatorControl

/// When the broker reads CoreDevice readiness again. Reading it costs two `devicectl` runs of about
/// 0.25 s each, so a lease reads it only when nothing newer vouches for the device.
///
/// Input the broker sent is that evidence: it went through a working connection to an unlocked device
/// and restarted the device's auto-lock timer. For the quiet gap after it, a new lease starts without
/// the reads and input inside a lease needs no lock check. The reads at a lease start count the same
/// way inside that lease. A failed operation or the lock button ends it: the next lease reads again,
/// and input after the lock button in the same lease is refused.
struct PhysicalLockRecheck: Sendable {
    static let quietGap: Duration = .seconds(25)
    private var lastInput: ContinuousClock.Instant?
    /// The last input this broker sent. Unlike `lastInput`, a readiness read does not set it.
    private var lastSent: ContinuousClock.Instant?
    private(set) var lockedByButton = false

    /// Whether a new lease can start without reading readiness.
    func coversNewLease(at now: ContinuousClock.Instant) -> Bool {
        guard !lockedByButton, let lastSent else { return false }
        return lastSent.duration(to: now) < Self.quietGap
    }

    mutating func leaseStarted(at now: ContinuousClock.Instant) {
        lastInput = now
        lockedByButton = false
    }

    func needsCheck(at now: ContinuousClock.Instant) -> Bool {
        guard let lastInput else { return true }
        return lastInput.duration(to: now) >= Self.quietGap
    }

    mutating func inputSent(at now: ContinuousClock.Instant, lockButton: Bool) {
        lastInput = now
        lastSent = now
        if lockButton { lockedByButton = true }
    }

    mutating func operationFailed() {
        lastSent = nil
    }

    /// A readiness read failed: neither earlier input nor the lease's start vouches for the device now.
    mutating func readinessFailed() {
        lastSent = nil
        lastInput = nil
    }
}

/// The worker retains device connections across leases. End releases all input owned by the lease.
actor PhysicalDeviceBrokerOwner {
    private let udid: String
    /// The inventory record, read on the first lease that finds the device.
    private var device: CoreDevice?
    private var input: PhysicalDeviceInputOwner?
    private var accessibility: DeviceAccessibilitySession?
    /// The readiness read a lease started beside its work; see `begin`.
    private var pendingReadiness: Task<CoreDevice, Error>?
    /// What that read failed with, kept until the lease ends.
    private var readinessFailure: Error?
    private var lockRecheck = PhysicalLockRecheck()
    /// Agent mode's table and executor, made on the first agent request.
    private var agent: PhysicalAgentSession?
    /// Holds a network device's tunnel open; see `PhysicalDeviceTunnelHold`.
    private var tunnelHold: PhysicalDeviceTunnelHold?

    init(udid: String) {
        self.udid = udid
    }

    func begin() async throws {
        readinessFailure = nil
        // A settled display report holds for one lease: the app in front may change between commands.
        await input?.forgetSettlement()
        tunnelHold?.ensureRunning()
        if let input, lockRecheck.coversNewLease(at: .now), await input.acceptsInput { return }
        let listed: CoreDevice
        if let device {
            listed = device
        } else {
            guard let found = try await AutomationTarget.physicalDeviceRecord(udid: udid) else {
                throw PhysicalDeviceBrokerProtocol.unavailable
            }
            device = found
            listed = found
        }
        if let input, tunnelHold != nil, await input.acceptsInput {
            // The connection works and the tunnel is held, so the lease's first work can start now:
            // readiness, two `devicectl` runs and 0.75 to 0.9 s, runs beside it. No input goes before it
            // has passed (`settleReadiness`), and no answer is returned before it has.
            pendingReadiness = Task.detached {
                try await PhysicalDeviceTrace.measure("lease.readiness") { try await PhysicalDeviceInputOwner.readyDevice(listed) }
            }
            lockRecheck.leaseStarted(at: .now)
            return
        }
        let current = try await PhysicalDeviceTrace.measure("lease.readiness") { try await PhysicalDeviceInputOwner.readyDevice(listed) }
        lockRecheck.leaseStarted(at: .now)
        // The readiness read above opened the tunnel; from here the broker keeps it.
        if tunnelHold == nil { tunnelHold = PhysicalDeviceTunnelHold(device: current) }
        tunnelHold?.ensureRunning()
        if let input, await input.matchesReadyDevice(current) { return }
        await closeConnections()
        input = try await PhysicalDeviceInputOwner.connectReadyDevice(current)
    }

    /// Waits for the readiness read a lease started beside its work, and fails as `begin` would have
    /// when it found the device locked or not ready. Input and every answer wait for it.
    private func settleReadiness() async throws {
        // A failed readiness read fails everything after it in the lease, as `begin` would have.
        if let readinessFailure { throw readinessFailure }
        guard let pending = pendingReadiness else { return }
        do {
            let current = try await pending.value
            pendingReadiness = nil
            if let input, await input.matchesReadyDevice(current) { return }
            // The device's connection changed under this lease: the next lease connects afresh.
            await closeConnections()
            throw CLIOutputFailure(code: "deviceBrokerUnavailable",
                message: "The device's connection changed during this command, so nothing more was sent. Run the command again.")
        } catch {
            pendingReadiness = nil
            readinessFailure = error
            // No input in this lease or the next vouches for the device until readiness is read again.
            lockRecheck.readinessFailed()
            throw error
        }
    }

    private func admitInput(_ operation: PhysicalDeviceBrokerOperation, on device: CoreDevice) async throws {
        guard operation.sendsInput else { return }
        // An agent request sends its input in steps, each of which waits for readiness itself.
        if !operation.isAgent { try await settleReadiness() }
        if lockRecheck.lockedByButton {
            throw CLIOutputFailure(code: "deviceLocked",
                message: "The lock button was pressed earlier in this command. Unlock the device before sending more input.")
        }
        if lockRecheck.needsCheck(at: .now), try await PhysicalDeviceTrace.measure("lease.lockState", { try await CoreDeviceInventory.lockState(for: device) }) != false {
            throw CLIOutputFailure(code: "deviceLocked", message: "Unlock the device before sending input or reading its screen.")
        }
    }

    private func recordInput(_ operation: PhysicalDeviceBrokerOperation) {
        // An agent request records each touch and key as it sends it; one that was refused sent none.
        guard operation.sendsInput, !operation.isAgent else { return }
        var lockButton = false
        if case let .input(event, _, _, _, _, _) = operation { lockButton = event.pressesLock }
        lockRecheck.inputSent(at: .now, lockButton: lockButton)
    }

    func execute(_ operation: PhysicalDeviceBrokerOperation) async throws -> PhysicalDeviceBrokerValue {
        guard let input, let device else {
            throw CLIOutputFailure(code: "deviceBrokerUnavailable", message: "The broker has no ready device session.")
        }
        do {
            try await admitInput(operation, on: device)
            // Input from any other command changes the screen under a capture's refs.
            if operation.sendsInput, !operation.isAgent { await agent?.invalidate() }
            let value: PhysicalDeviceBrokerValue
            do {
                value = try await perform(operation, on: input)
            } catch {
                // A device found locked or not ready explains the failure better than the failure does.
                try await settleReadiness()
                throw error
            }
            try await settleReadiness()
            recordInput(operation)
            return value
        } catch {
            lockRecheck.operationFailed()
            throw error
        }
    }

    private func perform(_ operation: PhysicalDeviceBrokerOperation,
                         on input: PhysicalDeviceInputOwner) async throws -> PhysicalDeviceBrokerValue {
        switch operation {
        case .keepAlive:
            return .done
        case .display:
            return .display(try await settledDisplay(on: input, budget: ReadBudget(timeout: 16)))
        case let .input(event, given, edge, allowPartial, _, deadlineUptime):
            var display = given
            if given == nil, event.touches {
                display = try await settledDisplay(on: input, budget: ReadBudget(timeout: 16))
            }
            if let given, try await input.display() != given {
                throw CLIOutputFailure(code: "screenChanged", message: "The physical display changed before the broker received the touch.")
            }
            let deadline: ContinuousClock.Instant?
            if let deadlineUptime {
                let now = DispatchTime.now().uptimeNanoseconds
                guard deadlineUptime > now, deadlineUptime - now <= 30_000_000_000 else {
                    throw CLIOutputFailure(code: "timeout", message: "The element selection expired before the broker received it.")
                }
                deadline = .now + .nanoseconds(Int64(deadlineUptime - now))
            } else {
                deadline = nil
            }
            // The server validated the operation, including the lock refusal, before execute.
            try await input.perform(event, on: display, edge: edge, allowPartial: allowPartial, admissionDeadline: deadline)
            return .done
        case let .rotate(direction, timeout):
            let clock = ContinuousClock()
            let started = clock.now
            do {
                try await input.rotate(direction, timeout: timeout)
            } catch let lag as PhysicalRotationLag {
                // An iPad's display report stayed a turn behind on 3 of 8 turns (iPad Pro, iPadOS 27.2.1,
                // 13 December 2026), and each time the app's frame had turned. The tree says which it is.
                let left = timeout - (clock.now - started).timeInterval
                guard left > 1, let display = try? await settledDisplay(on: input, budget: ReadBudget(timeout: left)),
                      display.interfaceMatches(deviceOrientation: lag.reported) else { throw lag.failure }
            }
            return .done
        case let .tree(timeout):
            do {
                let snapshot = try await readTree(on: input, budget: ReadBudget(timeout: timeout))
                return .tree(snapshot.json, display: snapshot.display)
            } catch {
                await closeAccessibility()
                throw error
            }
        case let .semanticPress(identifier):
            do {
                return .semanticPress(try await semanticPress(identifier, on: input))
            } catch {
                await closeAccessibility()
                throw error
            }
        case let .splitView(action):
            do {
                return .splitView(try await splitView(performing: action, on: input))
            } catch {
                await closeAccessibility()
                throw error
            }
        case let .slider(selector, value, elementType, percent):
            return .agent(try await agentSession().setSlider(selector: selector, value: value, elementType: elementType, percent: percent))
        case let .pressAt(x, y, identifier, display):
            return .semanticPress(try await agentPress(at: CGPoint(x: x, y: y), on: display, identifier: identifier))
        case let .hit(x, y, display):
            return .hit(try await agentHit(at: CGPoint(x: x, y: y), on: display, detail: .none))
        case let .agent(request, _):
            return .agent(try await agentSession().perform(request))
        }
    }

    private func agentSession() async -> PhysicalAgentSession {
        if let agent { return agent }
        let session = await PhysicalAgentSession(udid: udid, device: self)
        agent = session
        return session
    }

    func end() async throws {
        pendingReadiness?.cancel()
        pendingReadiness = nil
        readinessFailure = nil
        guard let input else { return }
        do {
            try await input.finishClient()
        } catch {
            await shutdown()
            throw error
        }
    }

    func shutdown() async {
        tunnelHold?.stop()
        tunnelHold = nil
        await closeConnections()
    }

    private func closeConnections() async {
        await closeAccessibility()
        guard let input else { return }
        self.input = nil
        try? await input.close()
    }

    private func closeAccessibility() async {
        guard let accessibility else { return }
        self.accessibility = nil
        await accessibility.close()
    }

    /// Returns the held session, or connects one. A new session has already received a complete tree,
    /// which the caller can use instead of requesting another.
    private func accessibilitySession(on input: PhysicalDeviceInputOwner,
                                      budget: ReadBudget) async throws -> (session: DeviceAccessibilitySession, connected: Bool) {
        if let accessibility {
            if accessibility.isOpen { return (accessibility, false) }
            // Reconnect from local state only; no probe is sent before reuse.
            await closeAccessibility()
        }
        let session = try await DeviceAccessibilitySession.connect(using: input.directory, timeout: budget.remaining())
        accessibility = session
        return (session, true)
    }

    /// The tree a new session received while connecting, or a fresh read on a held session.
    private func currentArchive(of session: DeviceAccessibilitySession, connected: Bool,
                                budget: ReadBudget) async throws -> PhysicalAXTreeArchive {
        connected ? try await session.snapshot(timeout: budget.remaining()).archive
            : try await session.readArchive(timeout: budget.remaining())
    }

    /// A read, and when it fails because the device keeps naming a process with no tree as frontmost,
    /// the name of that process. Siri AI in that state is ended and the read tried once more: an
    /// iPhone Duo (iOS 27.3, 13 December 2026) named it for every read, with nothing of it on screen.
    private func readTree(on input: PhysicalDeviceInputOwner, budget: ReadBudget,
                          additionalKeys: Set<FBAXKeys> = [],
                          whole: PhysicalAccessibility.Bound? = nil) async throws -> PhysicalAccessibilitySnapshot {
        do {
            return try await readTreeOnce(on: input, budget: budget, additionalKeys: additionalKeys, whole: whole)
        } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" {
            guard let pid = DeviceAccessibilitySession.unreadableRoot.withLock({ $0 }), let device,
                  let name = await CoreDeviceInventory.processName(pid: pid, on: device) else { throw failure }
            PhysicalDeviceTrace.note("tree.unreadable", seconds: nil, "\(name), process \(pid)")
            guard name == Self.restartableFrontmost else {
                throw CLIOutputFailure(code: "treeUnavailable",
                    message: "The device names \(name) (process \(pid)) as its frontmost app, and that gives no "
                        + "accessibility tree AXe can read. Close it or restart the device, then try again.")
            }
            await CoreDeviceInventory.terminate(pid: pid, on: device)
            await closeAccessibility()
            do {
                return try await readTreeOnce(on: input, budget: ReadBudget(timeout: 8), additionalKeys: additionalKeys, whole: whole)
            } catch let second as CLIOutputFailure where second.code == "treeUnavailable" {
                throw CLIOutputFailure(code: "treeUnavailable",
                    message: "The device named \(name) as its frontmost app with no accessibility tree. AXe ended that "
                        + "process and the read still failed. Restart the device, then try again.")
            }
        }
    }

    /// The system process AXe ends when the device presents it as frontmost with no tree.
    private static let restartableFrontmost = "Siri AI"

    private func readTreeOnce(on input: PhysicalDeviceInputOwner, budget: ReadBudget,
                              additionalKeys: Set<FBAXKeys> = [],
                              whole: PhysicalAccessibility.Bound? = nil) async throws -> PhysicalAccessibilitySnapshot {
        let before = try await input.display(timeout: budget.remaining())
        let (session, connected) = try await accessibilitySession(on: input, budget: budget)
        let tree = try await PhysicalDeviceTrace.measure("tree.archive") {
            connected ? try await session.snapshot(timeout: budget.remaining())
                : try await session.readSnapshot(timeout: budget.remaining())
        }
        let archive = tree.archive
        let after = try await input.display(timeout: budget.remaining())
        guard before == after else {
            throw CLIOutputFailure(code: "screenChanged", message: "The device display changed during the accessibility read.")
        }
        if PhysicalDeviceTrace.isOn {
            let kinds = Dictionary(grouping: archive.entries, by: \.requestType).mapValues(\.count)
            PhysicalDeviceTrace.note("tree.entries", seconds: nil, "bytes \(archive.data.count) by type \(kinds.sorted { $0.key < $1.key })")
        }
        // An iPad's apps are windows; see `PhysicalSplitView.placedInWindow`.
        let windowed = device?.model?.contains("iPad") == true
        let snapshot = try await PhysicalDeviceTrace.measure("tree.project") {
            try await Self.offPool(session) {
                try PhysicalAccessibility.project(archive, display: before, windowed: windowed, additionalKeys: additionalKeys, whole: whole,
                    forward: { request in
                        // An iPad's window lookup is optional: a slow answer must not use up the read's time.
                        try PhysicalDeviceTrace.forwarded(request) {
                            try Self.forward(request, to: session, timeout: min(windowed ? 0.6 : 1.5, budget.remaining()))
                        }
                    },
                    forwardMany: PhysicalAccessibility.liveBatch == "off" ? nil : { requests in
                        let started = ProcessInfo.processInfo.systemUptime
                        defer {
                            PhysicalDeviceTrace.note("live.batch", seconds: ProcessInfo.processInfo.systemUptime - started,
                                                     "\(requests.count) whole-element reads")
                        }
                        return try session.requestBatch(requests.map {
                            ($0.archive, DeviceAXRequestIdentity(requestType: $0.requestType, attribute: $0.attribute,
                                                                 pid: $0.pid, objectID: $0.objectID))
                        }, timeout: min(2.5, budget.remaining()))
                    })
            }
        }
        _ = try budget.remaining()
        guard before.needsSettling, let settled = before.settled(byApplicationFrames: snapshot.roots.compactMap {
            $0.frame.map { CGSize(width: $0.width, height: $0.height) }
        }) else { return snapshot }
        PhysicalDeviceTrace.note("display.settled", seconds: nil, "by the application frame")
        await input.keep(settled: settled)
        return PhysicalAccessibilitySnapshot(json: snapshot.json, roots: snapshot.roots, display: settled)
    }

    /// The display report, with a disagreement between the display and the device orientation settled by a
    /// tree read when one is needed. Agreeing reports, and reports a tree read cannot settle, cost nothing
    /// more; a disagreeing one costs one read, about 2.5 s on an iPad.
    private func settledDisplay(on input: PhysicalDeviceInputOwner, budget: ReadBudget) async throws -> PhysicalDeviceDisplay {
        let display = try await input.display(timeout: budget.remaining())
        guard display.needsSettling else { return display }
        do {
            return try await readTree(on: input, budget: budget).display
        } catch {
            await closeAccessibility()
            throw error
        }
    }

    /// Reads the split-view divider on a fresh tree and performs one of its actions when one is named.
    /// The divider is SpringBoard's, outside the pushed tree, so the action is admitted for an element
    /// the tree does not hold, on that tree's sequence.
    private func splitView(performing action: String?, on input: PhysicalDeviceInputOwner) async throws -> SplitViewState {
        let budget = try ReadBudget(timeout: 16)
        let display = try await settledDisplay(on: input, budget: budget)
        let (session, connected) = try await accessibilitySession(on: input, budget: budget)
        let archive = try await currentArchive(of: session, connected: connected, budget: budget)
        let sequence = try await session.snapshot(timeout: budget.remaining()).sequence
        let state = try await Self.offPool(session) {
            try FBPhysicalAXTreeProjection.read(archive: archive.data,
                entries: PhysicalAccessibility.projectionEntries(archive), forward: { request in
                    try Self.forward(request, to: session, timeout: min(2.5, budget.remaining()),
                        expectedSequence: request.requestType == 7 ? sequence : nil,
                        outsideTree: request.requestType == 7)
                }) { root, reader in
                    try PhysicalSplitView.divider(performing: action, root: root, reader: reader, display: display)
                }
        }
        // An action changes the screen; the next read must not reuse this connection's tree.
        if action != nil { await closeAccessibility() }
        return state
    }

    private func semanticPress(_ identifier: String, on input: PhysicalDeviceInputOwner) async throws -> PhysicalSemanticPressReceipt {
        let budget = try ReadBudget(timeout: 16)
        let display = try await settledDisplay(on: input, budget: budget)
        let bounds = try CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let (session, connected) = try await accessibilitySession(on: input, budget: budget)

        func prepare(_ archive: PhysicalAXTreeArchive) throws -> FBPhysicalAXTreeProjection.PreparedPress {
            do {
                return try FBPhysicalAXTreeProjection.preparePress(archive: archive.data,
                    entries: PhysicalAccessibility.projectionEntries(archive), identifier: identifier, displayBounds: bounds)
            } catch {
                try Task.checkCancellation()
                throw CLIOutputFailure(code: "semanticTargetUnavailable", message: error.localizedDescription)
            }
        }

        let initial = try prepare(await currentArchive(of: session, connected: connected, budget: budget))
        let freshArchive = try await session.readArchive(timeout: budget.remaining())
        let fresh = try prepare(freshArchive)
        let snapshot = try await session.snapshot(timeout: budget.remaining())
        guard snapshot.archive.data == freshArchive.data,
              initial.target.matchesReadback(fresh.target), initial.target.value == fresh.target.value,
              try await input.display(timeout: budget.remaining()) == display else {
            throw CLIOutputFailure(code: "targetChanged", message: "The checkbox or display changed before the semantic press.")
        }

        try Task.checkCancellation()
        let actionTimeout = try min(2.5, budget.remaining())
        do {
            let request = fresh.request, sequence = snapshot.sequence
            let data = try await Self.offPool(session) {
                try Self.forward(request, to: session, timeout: actionTimeout, expectedSequence: sequence)
            }
            guard try FBPhysicalAXTreeProjection.acceptedPressReply(data) else {
                throw CLIOutputFailure(code: "semanticPressUnconfirmed", message: "The device did not accept AXPress.")
            }
        } catch let failure as CLIOutputFailure {
            throw failure
        } catch {
            throw CLIOutputFailure(code: "semanticPressUnconfirmed",
                message: "AXe did not confirm the semantic action. Inspect the checkbox before issuing another action.")
        }

        for count in 1...4 {
            do {
                if count > 1 { try await Task.sleep(for: .milliseconds(100)) }
                let readback = try prepare(await session.readArchive(timeout: budget.remaining()))
                guard fresh.target.matchesReadback(readback.target),
                      try await input.display(timeout: budget.remaining()) == display else {
                    break
                }
                if readback.target.value != fresh.target.value {
                    return PhysicalSemanticPressReceipt(identifier: identifier, stateBefore: fresh.target.value,
                        stateAfter: readback.target.value, readbackCount: count, outcome: "switchValueChangedObserved",
                        delivery: "nativeReplyAccepted")
                }
            } catch { break }
        }
        throw CLIOutputFailure(code: "semanticPressUnconfirmed",
            message: "The device accepted AXPress. AXe did not confirm the checkbox value change.")
    }

    private func agentInput() throws -> PhysicalDeviceInputOwner {
        guard let input else {
            throw CLIOutputFailure(code: "deviceBrokerUnavailable", message: "The broker has no ready device session.")
        }
        return input
    }

    /// Runs translator work on a dispatch queue instead of a cooperative-pool thread: each live lookup blocks
    /// on a semaphore for up to 2.5 seconds. Cancellation closes the session, which fails a pending lookup at
    /// once; the caller then drops the session.
    private static func offPool<T: Sendable>(_ session: DeviceAccessibilitySession,
                                             _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let value = try await withTaskCancellationHandler {
            try await PhysicalDeviceBrokerSocket.offMain(work)
        } onCancel: {
            Task { await session.close() }
        }
        try Task.checkCancellation()
        return value
    }

    private static func forward(_ request: FBPhysicalAXTreeProjection.LiveRequest, to session: DeviceAccessibilitySession,
                                timeout: TimeInterval, expectedSequence: UInt64? = nil,
                                outsideTree: Bool = false) throws -> Data {
        let identity = DeviceAXRequestIdentity(requestType: request.requestType, attribute: request.attribute,
                                               pid: request.pid, objectID: request.objectID)
        return try session.request(request.archive, matching: identity, timeout: timeout,
                                   expectedSequence: expectedSequence, outsideTree: outsideTree)
    }

    private struct ReadBudget {
        let deadline: ContinuousClock.Instant

        init(timeout: TimeInterval) throws {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                throw CLIOutputFailure(code: "invalidArguments",
                    message: "The accessibility read timeout must be greater than 0 and at most 30 seconds.")
            }
            deadline = .now + .seconds(timeout)
        }

        func remaining() throws -> TimeInterval {
            try Task.checkCancellation()
            let interval = ContinuousClock.now.duration(to: deadline)
            guard interval > .zero else {
                throw CLIOutputFailure(code: "treeUnavailable", message: "The physical accessibility read timed out.")
            }
            return interval.timeInterval
        }
    }
}

// MARK: - Agent mode

extension PhysicalDeviceBrokerOwner: PhysicalAgentDevice {
    func agentDisplay() async throws -> PhysicalDeviceDisplay {
        try await settledDisplay(on: agentInput(), budget: ReadBudget(timeout: PhysicalAccessibility.readBudget))
    }

    func agentTree(pid: Int32?, everyApplication: Bool) async throws -> (json: Data, display: PhysicalDeviceDisplay) {
        do {
            let snapshot = try await readTree(on: agentInput(), budget: ReadBudget(timeout: PhysicalAccessibility.readBudget),
                                              additionalKeys: [.focused],
                                              whole: everyApplication ? nil : PhysicalAccessibility.Bound(pid: pid))
            return (snapshot.json, snapshot.display)
        } catch {
            await closeAccessibility()
            throw error
        }
    }

    func agentHit(at point: CGPoint, on display: PhysicalDeviceDisplay, detail: PhysicalAgentHit.Detail) async throws -> PhysicalAgentHit? {
        try await live(on: display, budget: 8) { reader, displayID, _ in
            try Self.lookUp(display.nativePoint(point), displayID: displayID, detail: detail, reader: reader)?.hit
        }
    }

    func agentPress(at point: CGPoint, on display: PhysicalDeviceDisplay, identifier: String) async throws -> PhysicalSemanticPressReceipt {
        try await settleReadiness()
        let native = try display.nativePoint(point)
        let pressed = Pressed()
        do {
            let receipt = try await live(on: display, budget: 12, acting: true) { reader, displayID, _ in
                guard let found = try Self.lookUp(native, displayID: displayID, detail: .value, reader: reader),
                      found.hit.identifier == identifier, case let described = try reader.labelAndRole(of: found.element),
                      described.role == "AXCheckBox", let before = Self.boolean(found.hit.value) else {
                    throw CLIOutputFailure(code: "semanticTargetUnavailable",
                        message: "The device did not find one switch or checkbox with this ID at its place on screen.")
                }
                try Task.checkCancellation()
                pressed.value = true
                guard try reader.perform(.press, on: found.element) else {
                    throw CLIOutputFailure(code: "semanticPressUnconfirmed", message: "The device did not accept AXPress.")
                }
                // A switch's new value reached a lookup within 0.3 s on an iPhone Duo and took over a second
                // on an iPad Pro (iPadOS 27.2), where six looks 0.12 s apart all saw the old one.
                for count in 1...10 {
                    Thread.sleep(forTimeInterval: count <= 3 ? 0.12 : 0.3)
                    // The control at the point is asked afresh each time: an answer is otherwise kept.
                    reader.forgetAnswers()
                    // Only the pressed control's own value counts: another switch that has taken its place is
                    // not a confirmation.
                    guard let looked = try Self.lookUp(native, displayID: displayID, detail: .value, reader: reader),
                          case let again = looked.hit, again.pid == found.hit.pid, again.identifier == identifier,
                          abs(again.frame.width - found.hit.frame.width) < 1, abs(again.frame.height - found.hit.frame.height) < 1,
                          try reader.labelAndRole(of: looked.element).label == described.label else {
                        break
                    }
                    if let after = Self.boolean(again.value), after != before {
                        return PhysicalSemanticPressReceipt(identifier: identifier, stateBefore: before, stateAfter: after,
                            readbackCount: count, outcome: "switchValueChangedObserved", delivery: "nativeReplyAccepted")
                    }
                }
                throw CLIOutputFailure(code: "semanticPressUnconfirmed",
                    message: "The device accepted AXPress. AXe did not confirm the checkbox value change.")
            }
            lockRecheck.inputSent(at: .now, lockButton: false)
            return receipt
        } catch {
            // Whatever failed after the press was asked for, the press may have happened.
            guard pressed.value, (error as? CLIOutputFailure)?.code != "semanticPressUnconfirmed" else { throw error }
            throw CLIOutputFailure(code: "semanticPressUnconfirmed",
                message: "The press was sent and its result was not confirmed. Read the screen before acting again.")
        }
    }

    private final class Pressed: @unchecked Sendable { var value = false }

    private static func boolean(_ value: String?) -> Bool? {
        switch value {
        case "1": true
        case "0": false
        default: nil
        }
    }

    private static func lookUp(_ native: CGPoint, displayID: UInt32, detail: PhysicalAgentHit.Detail,
                               reader: FBPhysicalAXTreeProjection.LiveReader) throws -> (hit: PhysicalAgentHit, element: FBPhysicalAXTreeProjection.LiveElement)? {
        guard let element = try reader.hit(at: native, displayID: displayID) else { return nil }
        var hit = PhysicalAgentHit(pid: element.pid, identifier: element.identifier, frame: element.frame)
        switch detail {
        case .none:
            break
        case .focus:
            let state = try reader.focusAndValue(of: element)
            hit.focused = state.focused
            hit.value = state.value
            let named = try reader.labelAndRole(of: element)
            hit.label = named.label
            hit.role = named.role
        case .value:
            let state = try reader.valueAndRange(of: element)
            hit.value = state.value
            hit.minimum = state.minimum
            hit.maximum = state.maximum
        }
        return (hit, element)
    }

    /// Runs live requests against the tree the held session last read. `acting` admits an action on an
    /// element the lookup found, which the pushed tree may not hold (the other app in split view).
    private func live<T: Sendable>(on display: PhysicalDeviceDisplay, budget seconds: TimeInterval, acting: Bool = false,
                                   _ body: @escaping @Sendable (FBPhysicalAXTreeProjection.LiveReader, UInt32, PhysicalDeviceDisplay) throws -> T) async throws -> T {
        guard let session = heldAccessibility, let displayID = display.lookupDisplayID else {
            throw CLIOutputFailure(code: "treeUnavailable", message: "The device's accessibility connection closed before the point lookup.")
        }
        let budget = try ReadBudget(timeout: seconds)
        // The tree a lookup is asked of is the one last read. After input the device may push new ones
        // and withdraw it (an iPad did after every key); a lookup then has nothing to ask and says so at
        // once, and its caller reads the screen whole.
        let snapshot: DeviceAccessibilitySnapshot
        do {
            snapshot = try await session.snapshot(timeout: min(0.3, budget.remaining()))
        } catch {
            throw CLIOutputFailure(code: "treeUnavailable", message: "The device's accessibility tree changed before the point lookup.")
        }
        let archive = snapshot.archive, sequence = snapshot.sequence
        do {
            let value = try await PhysicalDeviceTrace.measure(acting ? "live.act" : "live.lookup") {
                try await Self.offPool(session) {
                    try FBPhysicalAXTreeProjection.read(archive: archive.data,
                        entries: PhysicalAccessibility.projectionEntries(archive), forward: { request in
                            let action = request.requestType == 7
                            guard !action || acting else {
                                throw CLIOutputFailure(code: "invalidAccessibilityRequest", message: "A lookup sends no action.")
                            }
                            return try Self.forward(request, to: session, timeout: min(2.5, budget.remaining()),
                                expectedSequence: action ? sequence : nil, outsideTree: action)
                        }) { _, reader in
                            try body(reader, displayID, display)
                        }
                }
            }
            // An action changes the screen; the next read must not reuse this connection's tree.
            if acting { await closeAccessibility() }
            return value
        } catch {
            await closeAccessibility()
            throw error
        }
    }

    func agentTouch(_ event: FBSimulatorHIDEvent, on display: PhysicalDeviceDisplay, partial: Bool) async throws {
        try await settleReadiness()
        let input = try agentInput()
        // Before a touch goes down and before each later move of a held one: a fold or a turn while a
        // slider is held must stop the drag, not send its next move at coordinates of the old screen.
        guard try await input.display() == display else {
            throw CLIOutputFailure(code: "screenChanged", message: "The physical display changed before the touch.")
        }
        try await input.perform(event, on: display, allowPartial: partial)
        lockRecheck.inputSent(at: .now, lockButton: false)
    }

    func agentKeys(_ event: FBSimulatorHIDEvent) async throws {
        try await settleReadiness()
        try await agentInput().perform(event)
        lockRecheck.inputSent(at: .now, lockButton: false)
    }

    private var heldAccessibility: DeviceAccessibilitySession? {
        guard let accessibility, accessibility.isOpen else { return nil }
        return accessibility
    }
}

/// The agent controller for one device, kept by the broker between commands so a capture's refs
/// outlive the command that made it.
@MainActor
final class PhysicalAgentSession {
    private let owner: PhysicalAgentOwner
    private let controller: AgentModeController

    init(udid: String, device: any PhysicalAgentDevice) {
        let owner = PhysicalAgentOwner(udid: udid, device: device)
        self.owner = owner
        controller = AgentModeController(simulatorUDID: udid, logger: AxeLogger(), owner: owner,
            discoverDisplay: { _ in try await owner.discoverDisplay() })
    }

    func invalidate() { controller.invalidate() }

    /// A plain `slider` command, which uses the agent executor's slider without a capture.
    func setSlider(selector: String, value: String, elementType: String?, percent: Double) async throws -> SelectedHIDResponse {
        guard let kind = SelectedAXRequest.SelectorKind(rawValue: selector) else {
            throw CLIOutputFailure(code: "invalidArguments", message: "A device slider is named by its ID or label.")
        }
        controller.invalidate()
        return await owner.setSlider(selector: kind, value: value, elementType: elementType, percent: percent)
    }

    func perform(_ request: SelectedHIDRequest) async throws -> SelectedHIDResponse {
        await controller.maintain()
        if request.agentBatch != nil { return await controller.performBatch(request) }
        if request.agent != nil { return await controller.perform(request) }
        throw CLIOutputFailure(code: "invalidArguments", message: "The device broker's agent operation takes agent requests only.")
    }
}
