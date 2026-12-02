import FBSimulatorControl
import Foundation

/// What the agent executor asks of a connected device. The device broker's owner provides it.
protocol PhysicalAgentDevice: Sendable {
    /// The display in use now.
    func agentDisplay() async throws -> PhysicalDeviceDisplay
    /// A fresh read of every application on screen, with each element's focus state.
    func agentTree() async throws -> (json: Data, display: PhysicalDeviceDisplay)
    /// What the device finds at a point of the interface, asked of the tree last read.
    func agentHit(at point: CGPoint, on display: PhysicalDeviceDisplay, detail: PhysicalAgentHit.Detail) async throws -> PhysicalAgentHit?
    /// A native press on the checkbox at a point, with no touch, in whichever app is there.
    func agentPress(at point: CGPoint, on display: PhysicalDeviceDisplay, identifier: String) async throws -> PhysicalSemanticPressReceipt
    /// Sends the touch, refused when the display is no longer `display`.
    func agentTouch(_ steps: [PhysicalTouchStep], on display: PhysicalDeviceDisplay) async throws
    func agentKeys(_ steps: [PhysicalKeyStep]) async throws
}

/// Agent mode's executor for a physical iPhone or iPad.
///
/// `AgentModeController` plans each action as one native request and judges the reply; on a simulator
/// `SelectedHIDOwner` executes it. This executes the same requests on a device, so a capture, a ref
/// and a refusal mean the same on both. Every input follows one rule: read the screen again, require
/// the capture's fingerprint and the chosen control on that read, ask the device what is at the first
/// touch point, and only then send. Nothing is sent after a failed check, and nothing is sent twice.
///
/// What differs from a simulator, each measured on an iPhone Duo and an iPad Pro (iOS 27):
/// - A read costs 1 to 5 seconds, so an action costs two: its own check and the replacement capture.
/// - An element has no number that lasts between reads; see `PhysicalAgentTree`.
/// - The first touch point is checked by one live lookup, about 50 ms, in place of the simulator's
///   hit test and confirming hit.
/// - Hosted web pages are not read: `--web` is refused.
@MainActor
final class PhysicalAgentOwner: AgentModeInputOwner {
    let brokerID = UUID()
    private let udid: String
    private let device: any PhysicalAgentDevice
    private var inFlight = false

    init(udid: String, device: any PhysicalAgentDevice) {
        self.udid = udid
        self.device = device
    }

    var isBusy: Bool { inFlight }
    var currentTime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func maintain(retainingAgentSnapshot: Bool) async {}

    func rejectBusy(_ request: SelectedHIDRequest) -> SelectedHIDResponse {
        failed(request, AgentModeFailure("busy", "Another input on this device was still running, so nothing was sent. Wait for it to finish, then act again from a current capture."),
               outcome: "rejectedBeforeInput", context: nil)
    }

    /// The active display as the controller names it before its first read.
    func discoverDisplay() async throws -> ActivePanelIdentity {
        try AgentModeController.display(of: PhysicalAgentTree.context(udid: udid, display: await device.agentDisplay()))
    }

    func perform(_ request: SelectedHIDRequest, batchTap: (any AgentOwnedTapAdmission)?) async -> SelectedHIDResponse {
        guard !inFlight else { return rejectBusy(request) }
        inFlight = true
        defer { inFlight = false }
        var sent = Sent()
        var context: SelectedHIDContext?
        do {
            try request.validate()
            switch request.payload {
            case .ax(let ax):
                switch ax.kind {
                case .describe:
                    return try await describe(request, ax: ax, context: &context)
                case .tap, .hold, .doubleTap:
                    return try await tap(request, ax: ax, batchTap: batchTap, context: &context, sent: &sent)
                case .semanticPress:
                    return try await press(request, ax: ax, context: &context)
                case .sliderEndpoint, .sliderPercentage:
                    throw AgentModeFailure("unsupportedOnDevice", "Slider input is not available on a physical device yet, so nothing was sent. Drag the slider's knob with drag --agent instead.")
                case .describePoint, .webTap, .webType:
                    throw AgentModeFailure("unsupportedOnDevice", "Web content is read on simulators only, so nothing was sent. Act on the app's own controls, or tap a point with -x and -y.")
                }
            case .keyboard(let keyboard):
                return try await keys(request, keyboard: keyboard, context: &context, sent: &sent)
            case .path, .pinch, .contact:
                return try await touch(request, context: &context, sent: &sent)
            default:
                throw AgentModeFailure("unsupportedOnDevice", "This agent action is not available on a physical device, so nothing was sent.")
            }
        } catch {
            return failed(request, Self.typed(error), outcome: sent.count == 0 ? "failedBeforeInput" : "failedNoReplay",
                          count: sent.count, context: context, kind: request.ax?.kind, pid: request.ax?.expectedPID)
        }
    }

    // MARK: - Reads

    private struct Screen {
        let display: PhysicalDeviceDisplay
        let context: SelectedHIDContext
        let roots: [FBSimulatorAXNode]
        let application: FBSimulatorAXNode
        let pid: Int32
        let started: Double
        let finished: Double
        static let metadata = FBSimulatorAXNativeIdentityMetadata(complete: true)

        func snapshot() throws -> AgentModeSnapshot {
            try AgentModeSnapshot(roots: [application], nativeIdentityMetadata: Self.metadata, context: context)
        }
    }

    private struct Sent { var count = 0 }

    /// One read of the screen, bound to the application the request names or the frontmost one, on the
    /// display the request names.
    private func read(_ request: SelectedHIDRequest, pid: Int32?, context: inout SelectedHIDContext?) async throws -> Screen {
        let screen = try await read(pid: pid, context: &context)
        if let screenID = request.screenID, let screenUUID = request.screenUUID {
            guard screenID == screen.context.screenID, screenUUID == UUID(uuidString: screen.context.screenUUID) else {
                throw AgentModeFailure("contextChanged", "The device folded, rotated or changed its display after this snapshot, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        }
        try request.agentAdmission?.validateContext(screen.context)
        return screen
    }

    private func read(pid: Int32?, context: inout SelectedHIDContext?) async throws -> Screen {
        let started = currentTime
        let tree = try await PhaseTimer.measure("device.tree") { try await device.agentTree() }
        let measured = try PhysicalAgentTree.context(udid: udid, display: tree.display)
        context = measured
        let roots = try PhysicalAgentTree.roots(json: tree.json)
        let application = try PhysicalAgentTree.application(in: roots, pid: pid)
        guard let bound = application.pid, bound > 0 else {
            throw AgentModeFailure("processEvidenceMissing", "AXe could not confirm which app owns the screen, so nothing was sent. The app may still be launching: run describe-ui --agent again.")
        }
        return Screen(display: tree.display, context: measured, roots: roots, application: application, pid: bound,
                      started: started, finished: currentTime)
    }

    private func describe(_ request: SelectedHIDRequest, ax: SelectedAXRequest,
                          context: inout SelectedHIDContext?) async throws -> SelectedHIDResponse {
        if ax.includeWebContent == true {
            throw AgentModeFailure("unsupportedOnDevice", "Web content is read on simulators only. Capture without --web; page text is in screenshots.")
        }
        let screen = try await read(request, pid: ax.expectedPID, context: &context)
        var result = SelectedAXResult(kind: .describe, expectedPID: screen.pid)
        result.acquisition = SelectedAXAcquisition(readyRootPID: screen.pid, startUptime: screen.started, endUptime: screen.finished)
        result.roots = [screen.application]
        result.nativeIdentityMetadata = Screen.metadata
        try SelectedAXBounds.validateContent(result)
        var response = succeeded(request, outcome: "ready", count: 0, context: screen.context)
        response.ax = result
        response.splitView = Self.halves(screen)
        return response
    }

    /// An iPhone Duo's two halves, when the read found two applications side by side.
    private static func halves(_ screen: Screen) -> [SelectedSplitViewHalf]? {
        guard screen.display.isSecondaryBuiltIn else { return nil }
        let applications = screen.roots.filter { ($0.pid ?? 0) > 0 }
        guard applications.count == 2 else { return [] }
        return applications.map { SelectedSplitViewHalf(pid: $0.pid ?? 0, name: $0.label) }
    }

    // MARK: - Taps

    private func tap(_ request: SelectedHIDRequest, ax: SelectedAXRequest, batchTap: (any AgentOwnedTapAdmission)?,
                     context: inout SelectedHIDContext?, sent: inout Sent) async throws -> SelectedHIDResponse {
        guard let pid = ax.expectedPID, pid > 0 else {
            throw AgentModeFailure("processEvidenceMissing", "The tap names no application, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        guard let chosen = ax.nativeTarget ?? Self.semanticTarget(ax) else {
            throw AgentModeFailure("missingTarget", "The tap target is no longer on screen, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        if ax.preDelay > 0 { try await Task.sleep(for: .seconds(ax.preDelay)) }
        let screen = try await read(request, pid: pid, context: &context)
        try batchTap?.validateContext(screen.context, pid: screen.pid)
        let snapshot = try screen.snapshot()
        let node = try snapshot.match(target: chosen)
        if let batchTap {
            _ = try batchTap.validateOwnedSnapshot(roots: [screen.application], nativeIdentityMetadata: Screen.metadata,
                context: screen.context, pid: screen.pid, nativeTarget: node)
        } else if let admission = request.agentAdmission {
            try admission.validateScreen(snapshot)
            try admission.target?.validate(node)
        }
        guard let frame = node.frame, frame.width > 0, frame.height > 0, node.enabled != false, node.hidden != true else {
            throw AgentModeFailure("targetMissing", "The control is hidden, disabled or has no place on screen, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        try await requireClear(node, at: point, on: screen)

        let steps: [PhysicalTouchStep]
        switch ax.kind {
        case .hold:
            steps = [PhysicalTouchStep(points: [point], phase: .down, delayAfter: ax.holdDuration ?? 0.5),
                     PhysicalTouchStep(points: [point], phase: .up)]
        case .doubleTap:
            guard let timing = ax.doubleTapTiming else { throw SelectedHIDFailure.invalid("Missing reference double-tap timing") }
            steps = [PhysicalTouchStep(points: [point], phase: .down, delayAfter: timing.hold),
                     PhysicalTouchStep(points: [point], phase: .up, delayAfter: timing.interval),
                     PhysicalTouchStep(points: [point], phase: .down, delayAfter: timing.hold),
                     PhysicalTouchStep(points: [point], phase: .up)]
        default:
            // A finger's tap rests on the glass; a touch with no hold at all is not always taken as one.
            let hold = try ax.resolvedTapStyle(target: node) == .physical ? TapTiming.defaultHoldDuration : Self.shortestHold
            steps = [PhysicalTouchStep(points: [point], phase: .down, delayAfter: hold),
                     PhysicalTouchStep(points: [point], phase: .up)]
        }
        try await send(steps, on: screen.display, sent: &sent)
        if ax.postDelay > 0 { try await Task.sleep(for: .seconds(ax.postDelay)) }
        var result = SelectedAXResult(kind: ax.kind, expectedPID: screen.pid)
        result.target = node
        result.point = SelectedAXPoint(x: point.x, y: point.y)
        var response = succeeded(request, outcome: "enqueuedAndDrained", count: sent.count, context: screen.context)
        response.ax = result
        response.splitView = Self.halves(screen)
        return response
    }

    private static let shortestHold = 0.05

    private static func semanticTarget(_ ax: SelectedAXRequest) -> SelectedNativeTarget? {
        guard let kind = ax.selectorKind, let value = ax.selectorValue else { return nil }
        return .semantic(kind: kind, value: value, elementType: ax.elementType)
    }

    /// Asks the device what is at the point and refuses a target that something else covers.
    private func requireClear(_ node: FBSimulatorAXNode, at point: CGPoint, on screen: Screen) async throws {
        let hit = try await PhaseTimer.measure("device.hit") {
            try await device.agentHit(at: point, on: screen.display, detail: .none)
        }
        switch PhysicalAgentTree.cover(of: node, at: point, hit: hit, in: screen.application) {
        case .clear:
            return
        case .otherProcess, .otherElement:
            throw AgentModeFailure("targetCovered", "Another control is at the tap point (yours is covered or has moved), so nothing was sent. Check the capture in this reply, then scroll it into view, close what covers it, or choose it again.")
        }
    }

    // MARK: - Accessibility press

    /// An accessibility press on a checkbox, sent to the element the device finds at the control's
    /// middle, so it reaches either half of split view. The control is found on a fresh read by its ID,
    /// and the device must find that same control at the point before it is asked to press.
    private func press(_ request: SelectedHIDRequest, ax: SelectedAXRequest,
                       context: inout SelectedHIDContext?) async throws -> SelectedHIDResponse {
        guard let identifier = ax.selectorValue else { throw SelectedHIDFailure.invalid("Missing semantic press ID") }
        let screen = try await read(request, pid: ax.expectedPID, context: &context)
        let snapshot = try screen.snapshot()
        try request.agentAdmission?.validateScreen(snapshot)
        let node = try snapshot.match(target: .semantic(kind: .id, value: identifier, elementType: nil))
        try request.agentAdmission?.target?.validate(node)
        guard node.type == "CheckBox", let frame = node.frame, frame.width > 0, frame.height > 0,
              node.enabled != false, node.hidden != true else {
            throw AgentModeFailure("semanticTargetUnavailable", "An accessibility press on a device needs one visible, enabled switch or checkbox with this ID, so nothing was sent. Tap the control instead.")
        }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        try await requireClear(node, at: point, on: screen)
        let receipt = try await device.agentPress(at: point, on: screen.display, identifier: identifier)
        var response = succeeded(request, outcome: receipt.outcome, count: 0, context: screen.context)
        var result = SelectedAXResult(kind: .semanticPress, expectedPID: screen.pid)
        result.target = node
        response.ax = result
        response.splitView = Self.halves(screen)
        return response
    }

    // MARK: - Keys

    private func keys(_ request: SelectedHIDRequest, keyboard: SelectedKeyboardRequest,
                      context: inout SelectedHIDContext?, sent: inout Sent) async throws -> SelectedHIDResponse {
        guard let pid = keyboard.expectedPID, pid > 0 else {
            throw AgentModeFailure("processEvidenceMissing", "The keys name no application, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        // Keys go to whatever has the keyboard's focus, so the field is read again before the first key
        // and must be the chosen one, focused, in the expected app.
        let screen = try await read(request, pid: pid, context: &context)
        let snapshot = try screen.snapshot()
        let field = try snapshot.match(target: keyboard.fieldTarget)
        try request.agentAdmission?.target?.validate(field, allowingValueChange: false,
                                                    allowingMove: request.agentAdmission?.fieldMayMove == true)
        guard field.focused == true, field.enabled != false, field.hidden != true, field.pid == pid else {
            throw AgentModeFailure("fieldNotFocused", "The text field no longer has the keyboard's focus, so no key was sent. Tap the field, then type from the capture in that reply.")
        }
        var result = SelectedKeyboardResult(expectedPID: pid, focusID: keyboard.focusID)
        result.initialTarget = field
        result.lastValidatedTarget = field
        // Sent in parts, each starting with every key up, with the field asked again before each part
        // after the first: a key that can move focus (Return, Tab, a shortcut) or a wait ends a part.
        for (index, part) in Self.parts(keyboard.events).enumerated() {
            if index > 0 {
                try await requireFocus(field, pid: pid, on: screen)
                result.focusCheckedKeyDownCount = (result.focusCheckedKeyDownCount ?? 1) + 1
            }
            if part.delayBefore > 0 { try await Task.sleep(for: .seconds(part.delayBefore)) }
            guard !part.steps.isEmpty else { continue }
            do {
                try await device.agentKeys(part.steps)
            } catch {
                sent.count += part.steps.count
                throw error
            }
            sent.count += part.steps.count
            result.validatedKeyDownCount += part.steps.filter(\.pressed).count
        }
        result.focusCheckedKeyDownCount = result.focusCheckedKeyDownCount ?? 1
        var response = succeeded(request, outcome: "enqueuedAndDrained", count: sent.count, context: screen.context)
        response.keyboard = result
        return response
    }

    struct KeyPart {
        var delayBefore: Double = 0
        var steps: [PhysicalKeyStep] = []
    }

    /// The key events as parts between which the field's focus is asked again. A part ends where no
    /// key is held and the next key down follows a key that can move focus or a wait.
    nonisolated static func parts(_ events: [SelectedKeyboardPrimitive]) -> [KeyPart] {
        let shortcutModifiers: Set<UInt32> = [224, 226, 227, 228, 230, 231]
        var parts = [KeyPart()]
        var held: Set<UInt32> = []
        var mayHaveMoved = false
        var shortcutHeld: Set<UInt32> = []
        for event in events {
            switch event {
            case .delay(let seconds):
                if let last = parts[parts.count - 1].steps.indices.last {
                    parts[parts.count - 1].steps[last].delayAfter += seconds
                } else {
                    parts[parts.count - 1].delayBefore += seconds
                }
                mayHaveMoved = true
            case .up(let code):
                held.remove(code)
                shortcutHeld.remove(code)
                parts[parts.count - 1].steps.append(PhysicalKeyStep(code: UInt64(code), pressed: false))
            case .down(let code):
                if mayHaveMoved, held.isEmpty, !parts[parts.count - 1].steps.isEmpty { parts.append(KeyPart()) }
                mayHaveMoved = !SelectedKeyboardFocusGuard.onlyAddsText(code) || !shortcutHeld.isEmpty
                if shortcutModifiers.contains(code) { shortcutHeld.insert(code) }
                held.insert(code)
                parts[parts.count - 1].steps.append(PhysicalKeyStep(code: UInt64(code), pressed: true))
            }
        }
        return parts
    }

    /// One live lookup at the field: it must still be the field, in its app, with the focus. A field
    /// the lookup cannot reach (the keyboard is over its middle) is read whole instead.
    private func requireFocus(_ field: FBSimulatorAXNode, pid: Int32, on screen: Screen) async throws {
        let lost = AgentModeFailure("fieldNotFocused", "The keyboard's focus left the text field while typing, so the remaining keys were not sent. Read the screen to see what was typed; do not send the text again.")
        if let frame = field.frame {
            let point = CGPoint(x: frame.midX, y: frame.midY)
            if let hit = try? await device.agentHit(at: point, on: screen.display, detail: .focus), hit.pid == pid,
               abs(hit.frame.width - frame.width) < 1, abs(hit.frame.height - frame.height) < 1,
               (hit.identifier ?? "") == (field.identifier ?? ""), let focused = hit.focused {
                guard focused else { throw lost }
                return
            }
        }
        var ignored: SelectedHIDContext?
        let again = try await read(pid: pid, context: &ignored)
        guard again.context == screen.context, let identity = field.nativeIdentity,
              let current = Self.find(identity, in: again.application), current.focused == true,
              current.type == field.type, current.identifier == field.identifier else { throw lost }
    }

    private static func find(_ identity: FBSimulatorAXNativeIdentity, in node: FBSimulatorAXNode) -> FBSimulatorAXNode? {
        if node.nativeIdentity == identity { return node }
        for child in node.children { if let found = find(identity, in: child) { return found } }
        return nil
    }

    // MARK: - Paths, pinches and coordinate taps

    private func touch(_ request: SelectedHIDRequest, context: inout SelectedHIDContext?,
                       sent: inout Sent) async throws -> SelectedHIDResponse {
        guard let admission = request.agentAdmission else {
            throw AgentModeFailure("missingAdmission", "The agent input admission is missing.")
        }
        let screen = try await read(request, pid: admission.expectedPID, context: &context)
        let snapshot = try screen.snapshot()
        try admission.validateScreen(snapshot)
        let size = CGSize(width: screen.context.logicalWidth, height: screen.context.logicalHeight)
        let steps: [PhysicalTouchStep]
        let delays: (before: Double, after: Double)
        if let pinch = request.pinch {
            steps = try PhysicalDeviceGestures.pinchSteps(pinch, logicalSize: size)
            delays = (pinch.preDelay, pinch.postDelay)
        } else if var path = request.path {
            delays = (path.preDelay, path.postDelay)
            path.preDelay = 0
            path.postDelay = 0
            steps = PhysicalDeviceGestures.touchSteps(try path.primitives(logicalSize: size), edge: .none)
        } else {
            // A coordinate tap carries its own waits as delay primitives; one before the first touch is
            // a wait, not a hold.
            var primitives = request.primitives
            var before = 0.0
            while let first = primitives.first, first.kind == .delay {
                before += first.duration ?? 0
                primitives.removeFirst()
            }
            delays = (before, 0)
            steps = PhysicalDeviceGestures.touchSteps(primitives, edge: .none)
        }
        guard let first = steps.first?.points.first else {
            throw AgentModeFailure("missingCompletePayload", "The action has no touch to send.")
        }
        // An action on a control starts on it: the device must find that control, or what it holds, at
        // the first touch point. A pinch starts either side of its middle, which is the point asked.
        if admission.target != nil, let chosen = admission.nativeTarget ?? Self.semanticTarget(admission) {
            let node = try snapshot.match(target: chosen)
            try admission.target?.validate(node)
            let point: CGPoint
            if request.pinch != nil, let frame = node.frame {
                point = CGPoint(x: frame.midX, y: frame.midY)
            } else {
                point = first
            }
            try await requireClear(node, at: point, on: screen)
        } else if let hit = try await device.agentHit(at: first, on: screen.display, detail: .none), hit.pid != screen.pid,
                  !Self.belongs(hit.pid, to: screen.application) {
            // A coordinate action has no control to check, only its app: another process at the first
            // point is an alert or another app.
            throw AgentModeFailure("targetCovered", "Another app or an alert is at the first touch point, so nothing was sent. Check the capture in this reply and choose the point again.")
        }
        if delays.before > 0 { try await Task.sleep(for: .seconds(delays.before)) }
        try await send(steps, on: screen.display, sent: &sent)
        if delays.after > 0 { try await Task.sleep(for: .seconds(delays.after)) }
        var response = succeeded(request, outcome: "enqueuedAndDrained", count: sent.count, context: screen.context)
        response.splitView = Self.halves(screen)
        return response
    }

    private static func semanticTarget(_ admission: AgentModeAdmission) -> SelectedNativeTarget? {
        guard let kind = admission.selectorKind, let value = admission.selectorValue else { return nil }
        return .semantic(kind: kind, value: value, elementType: admission.target?.type)
    }

    /// Whether the application's own tree holds elements of this process, as it does for a web page
    /// or a remote view it hosts.
    private static func belongs(_ pid: Int32, to node: FBSimulatorAXNode) -> Bool {
        node.pid == pid || node.children.contains { belongs(pid, to: $0) }
    }

    // MARK: - Sending and replies

    private func send(_ steps: [PhysicalTouchStep], on display: PhysicalDeviceDisplay, sent: inout Sent) async throws {
        do {
            try await PhaseTimer.measure("device.touch") { try await device.agentTouch(steps, on: display) }
        } catch let failure as CLIOutputFailure where Self.refusedBeforeInput.contains(failure.code) {
            throw failure
        } catch {
            // The touch may have begun. Count it as sent so nothing asks for it again.
            sent.count += steps.count
            throw error
        }
        sent.count += steps.count
    }

    /// Failures the broker raises before the first touch event.
    private static let refusedBeforeInput: Set<String> = [
        "screenChanged", "timeout", "deviceLocked", "pointOutsideDisplay", "displayOrientationMismatch", "invalidArguments",
    ]

    private static func typed(_ error: Error) -> AgentModeFailure {
        if let failure = error as? AgentModeFailure { return failure }
        if let failure = error as? CLIOutputFailure { return AgentModeFailure(failure.code, failure.message) }
        if error is CancellationError {
            return AgentModeFailure("cancelled", "The action was cancelled. Check the event count in the action receipt, do not repeat input that was sent, and read the screen before acting again.")
        }
        if let failure = error as? SelectedHIDFailure {
            return AgentModeFailure("invalidRequest", failure.errorDescription ?? "The request was not valid, so nothing was sent.")
        }
        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return AgentModeFailure("deviceOperationFailed", detail)
    }

    private func succeeded(_ request: SelectedHIDRequest, outcome: String, count: Int,
                           context: SelectedHIDContext?) -> SelectedHIDResponse {
        SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: request.requestID, brokerID: brokerID,
            outcome: outcome, token: nil, enqueuedEventCount: count, cleanup: "notNeeded", error: nil, context: context)
    }

    private func failed(_ request: SelectedHIDRequest, _ failure: AgentModeFailure, outcome: String, count: Int = 0,
                        context: SelectedHIDContext?, kind: SelectedAXRequest.Kind? = nil, pid: Int32? = nil) -> SelectedHIDResponse {
        var response = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: request.requestID,
            brokerID: brokerID, outcome: outcome, token: nil, enqueuedEventCount: count, cleanup: "notNeeded",
            error: failure.message, context: context)
        response.errorCode = failure.code
        // The typed reason reaches the agent's reply; see `AgentModeController`.
        response.agent = AgentModeResult(error: failure,
            cache: AgentModeCacheState(status: "invalidated", reason: failure.code, requiresRefresh: true), context: context)
        if let kind { response.ax = SelectedAXResult(kind: kind, expectedPID: pid) }
        return response
    }
}
