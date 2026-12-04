import FBSimulatorControl
import Foundation

struct PhysicalDeviceInput: Sendable {
    private let client: PhysicalDeviceBrokerClient
    /// The device's system version from CoreDevice, such as `27.2`.
    let osVersion: String?
    /// The device's model from CoreDevice, such as `iPad Air 11-inch (M4)`.
    let model: String?

    @MainActor
    static func withSession<T: Sendable>(
        for device: CoreDevice,
        _ work: @escaping @MainActor (PhysicalDeviceInput) async throws -> T
    ) async throws -> T {
        // SIGINT and SIGTERM cancel the work, as they cancel a simulator's input.
        let outcome = await SignalScope.run { () async throws -> T in
            guard let udid = device.udid else {
                throw CLIOutputFailure(code: "targetNotReady", message: "The device has no hardware UDID.")
            }
            let client = try await PhysicalDeviceBrokerClient.connect(udid: udid)
            let input = PhysicalDeviceInput(client: client, osVersion: device.osVersion, model: device.model)
            let result: Result<T, Error>
            do {
                result = .success(try await work(input))
            } catch {
                result = .failure(error)
            }
            try await client.close()
            return try result.get()
        }
        guard let outcome else {
            throw CLIOutputFailure(code: "inputUnavailable", message: "Could not read input signal dispositions.")
        }
        guard outcome.restored else {
            throw CLIOutputFailure(code: "inputUnavailable", message: "Could not restore input signal dispositions.")
        }
        let value = try outcome.result.get()
        if outcome.interrupted { throw CancellationError() }
        return value
    }

    func keepAlive() async throws {
        try await requireDone(.keepAlive)
    }

    func display() async throws -> PhysicalDeviceDisplay {
        guard case let .display(value) = try await client.exchange(.display) else { throw Self.badReply }
        return value
    }

    /// Sends touches, keys or a button, as the event a simulator takes. `display` is the one a touch's
    /// points were worked out on; `allowPartial` lets a batch step leave a touch down.
    func send(_ event: FBSimulatorHIDEvent, on display: PhysicalDeviceDisplay? = nil, edge: FBSimulatorHIDLogicalEdge? = nil,
              allowPartial: Bool = false, allowLock: Bool = false,
              admissionDeadline: ContinuousClock.Instant? = nil) async throws {
        let deadline: UInt64?
        if let admissionDeadline {
            let remaining = ContinuousClock.now.duration(to: admissionDeadline)
            guard remaining > .zero, remaining <= .seconds(30) else {
                throw CLIOutputFailure(code: "timeout", message: "The element selection expired before input.")
            }
            let parts = remaining.components
            let nanos = UInt64(parts.seconds) * 1_000_000_000 + UInt64(parts.attoseconds / 1_000_000_000)
            deadline = DispatchTime.now().uptimeNanoseconds + nanos
        } else {
            deadline = nil
        }
        try await requireDone(.input(event, display: display, edge: edge, allowPartial: allowPartial,
                                     allowLock: allowLock, deadlineUptime: deadline))
    }

    /// A gesture whose waits before and after it run here, outside the broker's operation: a Ctrl-C
    /// during the wait after the lift then interrupts a command whose touch has finished.
    func gesture(_ event: FBSimulatorHIDEvent, on display: PhysicalDeviceDisplay? = nil,
                 edge: FBSimulatorHIDLogicalEdge? = nil) async throws {
        let (before, core, after) = event.outerDelays
        if before > 0 { try await Task.sleep(for: .seconds(before)) }
        try await send(core, on: display, edge: edge)
        if after > 0 { try await Task.sleep(for: .seconds(after)) }
    }

    func rotate(_ direction: PhysicalRotationDirection, timeout: TimeInterval = 8) async throws {
        try await requireDone(.rotate(direction, timeout: timeout))
    }

    func readAccessibility(timeout: TimeInterval = PhysicalAccessibility.readBudget) async throws -> PhysicalAccessibilitySnapshot {
        guard case let .tree(json, display) = try await client.exchange(.tree(timeout: timeout)) else {
            throw Self.badReply
        }
        return PhysicalAccessibilitySnapshot(json: json,
            roots: try JSONDecoder().decode([AccessibilityElement].self, from: json), display: display)
    }

    /// A native press on a checkbox by its ID. The pushed tree holds the frontmost app, and a control in
    /// it is pressed from there, with the tree read twice around the press. A control the pushed tree
    /// does not hold, in the other half of an iPhone Duo's split view or another iPad window, is found
    /// in the whole screen's read and pressed where the device finds it.
    func semanticPress(identifier: String) async throws -> PhysicalSemanticPressReceipt {
        do {
            guard case let .semanticPress(receipt) = try await client.exchange(.semanticPress(identifier: identifier)) else {
                throw Self.badReply
            }
            return receipt
        } catch let failure as CLIOutputFailure where failure.code == "semanticTargetUnavailable" {
            let snapshot = try await readAccessibility()
            func find(_ elements: [AccessibilityElement]) -> [AccessibilityElement] {
                elements.flatMap { ($0.normalizedUniqueId == identifier ? [$0] : []) + find($0.children ?? []) }
            }
            let matches = find(snapshot.roots)
            guard matches.count == 1, let match = matches.first, match.type == "CheckBox", match.enabled != false,
                  match.hidden != true, let frame = match.frame, frame.width > 0, frame.height > 0 else { throw failure }
            let point = CGPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
            do {
                guard case let .semanticPress(receipt) = try await client.exchange(
                    .pressAt(x: point.x, y: point.y, identifier: identifier, display: snapshot.display)) else {
                    throw Self.badReply
                }
                return receipt
            } catch let unconfirmed as CLIOutputFailure where unconfirmed.code == "semanticPressUnconfirmed" {
                // The press went and a look at the control did not show its new value; a device can go on
                // answering with the old one. One fresh read settles it; the press is not sent again.
                // A read that fails leaves the press unconfirmed; it does not replace that with its own error.
                guard let again = try? await readAccessibility(), again.display == snapshot.display else { throw unconfirmed }
                let after = find(again.roots)
                guard after.count == 1, let now = after.first, now.type == "CheckBox", now.pid == match.pid,
                      now.AXLabel == match.AXLabel,
                      let place = now.frame, place.x == frame.x, place.y == frame.y,
                      place.width == frame.width, place.height == frame.height,
                      let before = match.normalizedValue, let value = now.normalizedValue, value != before,
                      ["0", "1"].contains(before), ["0", "1"].contains(value) else { throw unconfirmed }
                return PhysicalSemanticPressReceipt(identifier: identifier, stateBefore: before == "1", stateAfter: value == "1",
                    readbackCount: 1, outcome: "switchValueChangedObserved", delivery: "nativeReplyAccepted")
            }
        }
    }

    /// One agent-mode request, answered by the broker's agent controller.
    func agent(_ request: SelectedHIDRequest) async throws -> SelectedHIDResponse {
        let sendsInput: Bool
        switch request.agent?.kind {
        case .describe?, .read?: sendsInput = false
        default: sendsInput = true
        }
        let operation = PhysicalDeviceBrokerOperation.agent(try JSONEncoder().encode(request), sendsInput: sendsInput)
        guard case let .agent(reply) = try await client.exchange(operation) else { throw Self.badReply }
        return try JSONDecoder().decode(SelectedHIDResponse.self, from: reply)
    }

    /// A plain `slider` command on a device: the slider with this ID or label, dragged to a percentage.
    func setSlider(selector: SelectedAXRequest.SelectorKind, value: String, elementType: String?,
                   percent: Double) async throws -> SelectedHIDResponse {
        let operation = PhysicalDeviceBrokerOperation.slider(selector: selector.rawValue, value: value,
            elementType: elementType, percent: percent)
        guard case let .agent(reply) = try await client.exchange(operation) else { throw Self.badReply }
        return try JSONDecoder().decode(SelectedHIDResponse.self, from: reply)
    }

    /// What the device finds at a point of the interface, asked of the tree this session last read.
    func hit(at point: CGPoint, on display: PhysicalDeviceDisplay) async throws -> PhysicalAgentHit? {
        guard case let .hit(found) = try await client.exchange(.hit(x: point.x, y: point.y, display: display)) else {
            throw Self.badReply
        }
        return found
    }

    /// What the split-view divider says, after performing one of its actions when one is named.
    func splitView(performing action: String?) async throws -> SplitViewState {
        guard case let .splitView(state) = try await client.exchange(.splitView(action: action)) else {
            throw Self.badReply
        }
        return state
    }

    private func requireDone(_ operation: PhysicalDeviceBrokerOperation) async throws {
        guard case .done = try await client.exchange(operation) else { throw Self.badReply }
    }

    private static var badReply: CLIOutputFailure {
        CLIOutputFailure(code: "deviceBrokerProtocolError", message: "The device broker returned an unexpected response.")
    }
}

extension FBSimulatorHIDEvent {
    /// One finger or two, down or up.
    static func contact(_ points: [CGPoint], _ direction: FBSimulatorHIDDirection) -> FBSimulatorHIDEvent {
        points.count == 2 ? .twoFingerTouch(direction: direction, finger1: points[0], finger2: points[1])
            : .touch(direction: direction, x: points[0].x, y: points[0].y)
    }

    /// A press held for `hold`, then lifted.
    static func press(_ points: [CGPoint], hold: TimeInterval) -> FBSimulatorHIDEvent {
        .composite([contact(points, .down), .delay(hold), contact(points, .up)])
    }

    /// The touches, keys and buttons in order, without the waits.
    var primitives: [FBSimulatorHIDEvent] {
        switch self {
        case let .composite(items): items.flatMap(\.primitives)
        case .delay: []
        default: [self]
        }
    }

    var totalDelay: TimeInterval {
        switch self {
        case let .composite(items): items.reduce(0) { $0 + $1.totalDelay }
        case let .delay(seconds): seconds
        default: 0
        }
    }

    var touches: Bool {
        primitives.contains { if case .touch = $0 { true } else if case .twoFingerTouch = $0 { true } else { false } }
    }

    var pressesLock: Bool { primitives.contains(.button(direction: .down, button: .lock)) }

    /// The first point a touch goes down at.
    var firstPoint: CGPoint? {
        for item in primitives {
            if case let .touch(.down, x, y) = item { return CGPoint(x: x, y: y) }
            if case let .twoFingerTouch(.down, first, _) = item { return first }
        }
        return nil
    }

    /// The waits that lead and trail a composite gesture, and what lies between them.
    var outerDelays: (before: TimeInterval, core: FBSimulatorHIDEvent, after: TimeInterval) {
        guard case var .composite(items) = self else { return (0, self, 0) }
        var before = 0.0, after = 0.0
        while case let .delay(seconds)? = items.first { before += seconds; items.removeFirst() }
        while case let .delay(seconds)? = items.last { after += seconds; items.removeLast() }
        return (before, .composite(items), after)
    }
}
