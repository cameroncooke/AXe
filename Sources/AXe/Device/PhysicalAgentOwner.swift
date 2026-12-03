import FBSimulatorControl
import Foundation

/// What the agent executor asks of a connected device. The device broker's owner provides it.
protocol PhysicalAgentDevice: Sendable {
    /// The display in use now.
    func agentDisplay() async throws -> PhysicalDeviceDisplay
    /// A fresh read of the screen with each element's focus state: the application with this process,
    /// or the frontmost, in full, and any other on screen by name.
    func agentTree(pid: Int32?, everyApplication: Bool) async throws -> (json: Data, display: PhysicalDeviceDisplay)
    /// The read an input's own check begins with: the last read, when the device has pushed nothing
    /// since and no input has gone, or else a fresh one. `reused` says which. A reused read can be out of
    /// date (a device does not push every change), so its caller confirms the target live before input.
    func agentCheckTree(pid: Int32?, maxAge: Duration) async throws -> (json: Data, display: PhysicalDeviceDisplay, reused: Bool)
    /// What the device finds at a point of the interface, asked of the tree last read.
    func agentHit(at point: CGPoint, on display: PhysicalDeviceDisplay, detail: PhysicalAgentHit.Detail) async throws -> PhysicalAgentHit?
    /// A native press on the checkbox at a point, with no touch, in whichever app is there.
    func agentPress(at point: CGPoint, on display: PhysicalDeviceDisplay, identifier: String) async throws -> PhysicalSemanticPressReceipt
    /// Sends the touch, refused when the display is no longer `display`. `partial` lets the steps end
    /// with the finger still down, for the next call to move or lift.
    func agentTouch(_ steps: [PhysicalTouchStep], on display: PhysicalDeviceDisplay, partial: Bool) async throws
    func agentKeys(_ steps: [PhysicalKeyStep]) async throws
}

extension PhysicalAgentDevice {
    func agentCheckTree(pid: Int32?, maxAge: Duration) async throws -> (json: Data, display: PhysicalDeviceDisplay, reused: Bool) {
        let tree = try await agentTree(pid: pid, everyApplication: false)
        return (tree.json, tree.display, false)
    }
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
/// - A read costs 1.5 to 4 seconds. An action's own check uses the read that ended the action before
///   it, or the capture, while the device has pushed no change since, and confirms its target live at
///   the touch point; so an action usually costs one read, its replacement capture.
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
                    return try await slider(request, ax: ax, context: &context, sent: &sent)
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
        /// The read was the last one, kept while the device pushed no change: see `agentCheckTree`.
        var reused = false
        static let metadata = FBSimulatorAXNativeIdentityMetadata(complete: true)

        func snapshot() throws -> AgentModeSnapshot {
            try AgentModeSnapshot(roots: [application], nativeIdentityMetadata: Self.metadata, context: context)
        }
    }

    private struct Sent { var count = 0 }

    /// One read of the screen, bound to the application the request names or the frontmost one, on the
    /// display the request names.
    private func read(_ request: SelectedHIDRequest, pid: Int32?, context: inout SelectedHIDContext?,
                      check: Duration? = nil) async throws -> Screen {
        let screen = try await read(pid: pid, context: &context, check: check)
        if let screenID = request.screenID, let screenUUID = request.screenUUID {
            guard screenID == screen.context.screenID, screenUUID == UUID(uuidString: screen.context.screenUUID) else {
                throw AgentModeFailure("contextChanged", "The device folded, rotated or changed its display after this snapshot, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        }
        try request.agentAdmission?.validateContext(screen.context)
        return screen
    }

    /// How old a kept read may be for an input whose target is confirmed live at its touch point.
    static let confirmedCheckAge: Duration = .seconds(20)

    private func read(pid: Int32?, context: inout SelectedHIDContext?, check: Duration? = nil) async throws -> Screen {
        let started = currentTime
        let tree = try await PhaseTimer.measure("device.tree") { () async throws -> (json: Data, display: PhysicalDeviceDisplay, reused: Bool) in
            if let check { return try await device.agentCheckTree(pid: pid, maxAge: check) }
            let fresh = try await device.agentTree(pid: pid, everyApplication: false)
            return (fresh.json, fresh.display, false)
        }
        let measured = try PhysicalAgentTree.context(udid: udid, display: tree.display)
        context = measured
        let roots = try PhysicalAgentTree.roots(json: tree.json)
        let application = try PhysicalAgentTree.application(
            in: pid == nil ? roots.filter { $0.roleDescription != PhysicalSplitView.homeScreenRole } : roots, pid: pid)
        guard application.roleDescription != PhysicalSplitView.homeScreenRole else {
            throw AgentModeFailure("unsupportedOnDevice", "A physical device's read does not hold the home screen's half of split view, so its icons cannot be captured. Launch the app for that half, or tap a point with -x and -y.")
        }
        guard let bound = application.pid, bound > 0 else {
            throw AgentModeFailure("processEvidenceMissing", "AXe could not confirm which app owns the screen, so nothing was sent. The app may still be launching: run describe-ui --agent again.")
        }
        return Screen(display: tree.display, context: measured, roots: roots, application: application, pid: bound,
                      started: started, finished: currentTime, reused: tree.reused)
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

    /// An iPhone Duo's two halves, when the read found split view: two applications side by side, or
    /// one beside the home screen, which the read names by SpringBoard's process and nothing else.
    private static func halves(_ screen: Screen) -> [SelectedSplitViewHalf]? {
        guard screen.display.isSecondaryBuiltIn else { return nil }
        let applications = screen.roots.filter { ($0.pid ?? 0) > 0 }
        guard applications.count == 2 else { return [] }
        return applications.map {
            SelectedSplitViewHalf(pid: $0.pid ?? 0, name: $0.roleDescription == PhysicalSplitView.homeScreenRole ? nil : $0.label,
                                  home: $0.roleDescription == PhysicalSplitView.homeScreenRole)
        }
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
        var screen = try await read(request, pid: pid, context: &context, check: Self.confirmedCheckAge)
        var node: FBSimulatorAXNode
        var point: CGPoint
        while true {
            try batchTap?.validateContext(screen.context, pid: screen.pid)
            let snapshot = try screen.snapshot()
            node = try snapshot.match(target: chosen)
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
            point = CGPoint(x: frame.midX, y: frame.midY)
            if screen.reused {
                // A kept read stands only if the device confirms the control at its place now.
                if try await confirmedLive(node, at: point, on: screen) { break }
                screen = try await read(request, pid: pid, context: &context)
                continue
            }
            try await requireClear(node, at: point, on: screen)
            break
        }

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

    /// Whether the device finds the target itself at the point, now, with the label the read gave it:
    /// what a read kept from before (see `agentCheckTree`) must be confirmed by before any input. False
    /// sends the caller to a fresh read, never to input.
    private func confirmedLive(_ node: FBSimulatorAXNode, at point: CGPoint, on screen: Screen) async throws -> Bool {
        let hit: PhysicalAgentHit?
        do {
            hit = try await PhaseTimer.measure("device.confirm") {
                try await device.agentHit(at: point, on: screen.display, detail: .label)
            }
        } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" {
            // The device has pushed since: the kept read is out of date.
            return false
        }
        guard let hit, case .clear = PhysicalAgentTree.cover(of: node, at: point, hit: hit, in: screen.application) else {
            return false
        }
        // The whole label, not a part of it: a button relabelled from "Delete draft" to "Delete" is
        // another control. A target whose own title answers the lookup reads the screen again.
        guard (hit.label ?? "") == (node.label ?? ""), (hit.identifier ?? "") == (node.identifier ?? "") else { return false }
        // The control's identity also holds the text in its row, which tells a list's "Delete" buttons
        // apart: each such text must still be at its place with its words. A control that only its place
        // tells from others like it cannot be confirmed this way at all.
        guard let named = PhysicalAgentTree.namedBy(node, in: screen.application) else { return true }
        guard !named.byPlace, named.texts.count <= 3 else { return false }
        for text in named.texts {
            let looked: PhysicalAgentHit?
            do {
                looked = try await device.agentHit(at: CGPoint(x: text.frame.midX, y: text.frame.midY), on: screen.display, detail: .label)
            } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" {
                return false
            }
            guard let looked, looked.pid == (node.pid ?? screen.pid), looked.label == text.label else { return false }
        }
        return true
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
        var outcome = "switchValueChangedObserved"
        do {
            outcome = try await device.agentPress(at: point, on: screen.display, identifier: identifier).outcome
        } catch let failure as CLIOutputFailure where failure.code == "semanticPressUnconfirmed" {
            // The device took the press and a look at the control did not show its new value: on an iPad
            // Pro (iPadOS 27.2) a control's value asked of the same subscription stays as it was. One
            // fresh read settles it, and the press is never sent again.
            var ignored: SelectedHIDContext?
            let after = try? await read(pid: screen.pid, context: &ignored)
            let now = after.flatMap { try? $0.snapshot().match(target: .semantic(kind: .id, value: identifier, elementType: nil)) }
            // The same control (type, process, place) with the other of its two values, and nothing less.
            guard let now, PhysicalAgentTree.same(now, node), after?.context == screen.context,
                  let before = Self.boolean(node.value), let value = Self.boolean(now.value), before != value else {
                return pressed(request, failure, node: node, screen: screen)
            }
        } catch let failure as CLIOutputFailure where failure.code == "semanticTargetUnavailable" {
            throw failure
        } catch {
            // Anything else failed after the lookup that came before the press, so the press may have gone.
            return pressed(request, Self.typed(error), node: node, screen: screen)
        }
        var response = succeeded(request, outcome: outcome, count: 0, context: screen.context)
        var result = SelectedAXResult(kind: .semanticPress, expectedPID: screen.pid)
        result.target = node
        response.ax = result
        response.splitView = Self.halves(screen)
        return response
    }

    private static func boolean(_ value: FBSimulatorAXValue?) -> Bool? {
        switch value {
        case .boolean(let flag): return flag
        case .number(let number): return number == 1 ? true : (number == 0 ? false : nil)
        case .string(let text): return text == "1" ? true : (text == "0" ? false : nil)
        default: return nil
        }
    }

    /// A press that may have reached the control and was not confirmed: never "nothing was sent".
    private func pressed(_ request: SelectedHIDRequest, _ error: Error, node: FBSimulatorAXNode, screen: Screen) -> SelectedHIDResponse {
        let message = "The control may have been pressed, but its new value was not confirmed. Read the screen before acting again; do not press it a second time without looking."
        var response = failed(request, AgentModeFailure("semanticPressUnconfirmed", message), outcome: "failedNoReplay",
                              context: screen.context)
        var result = SelectedAXResult(kind: .semanticPress, expectedPID: screen.pid)
        result.target = node
        result.failure = .pressFailed
        response.ax = result
        return response
    }

    // MARK: - Sliders

    /// A slider set to a percentage of its range, or to an end of it, by dragging its knob; see
    /// `PhysicalSlider`. The slider is found on a fresh read and the device must find it at its middle
    /// before the finger goes down.
    private func slider(_ request: SelectedHIDRequest, ax: SelectedAXRequest,
                        context: inout SelectedHIDContext?, sent: inout Sent) async throws -> SelectedHIDResponse {
        guard let kind = ax.selectorKind, let value = ax.selectorValue else {
            throw SelectedHIDFailure.invalid("Missing selected slider selector")
        }
        let percent: Double
        if ax.kind == .sliderEndpoint {
            guard let endpoint = ax.endpoint else { throw SelectedHIDFailure.invalid("Missing selected slider endpoint") }
            percent = endpoint == .maximum ? 100 : 0
        } else {
            guard let wanted = ax.percentage else { throw SelectedHIDFailure.invalid("Missing selected slider percentage") }
            percent = wanted
        }
        let screen = try await read(request, pid: ax.expectedPID, context: &context)
        let snapshot = try screen.snapshot()
        try request.agentAdmission?.validateScreen(snapshot)
        let node = try snapshot.match(target: .semantic(kind: kind, value: value, elementType: ax.elementType))
        try request.agentAdmission?.target?.validate(node)
        return try await setSlider(node, percent: percent, on: screen, request: request, kind: ax.kind, sent: &sent)
    }

    private func setSlider(_ node: FBSimulatorAXNode, percent: Double, on screen: Screen, request: SelectedHIDRequest,
                           kind: SelectedAXRequest.Kind, sent: inout Sent) async throws -> SelectedHIDResponse {
        guard node.type == "Slider", let frame = node.frame, frame.width > 0, frame.height > 0,
              node.enabled != false, node.hidden != true else {
            throw AgentModeFailure("missingSliderTarget", "The slider is hidden, disabled or has no place on screen, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        try await requireClear(node, at: CGPoint(x: frame.midX, y: frame.midY), on: screen)
        let outcome = await PhysicalSlider(device: device, display: screen.display, slider: node,
                                           application: screen.application).set(percent: percent)
        sent.count += outcome.events
        var result = SelectedAXResult(kind: kind, expectedPID: screen.pid)
        result.target = node
        result.sliderValue = SelectedSliderValueResult(phase: "frameDrag", outcome: outcome.reached ? "valueReached" : "failed",
            reason: outcome.failure.map { String($0.prefix(1024)) },
            delivery: outcome.events == 0 ? "notStarted" : (outcome.reached ? "enqueuedAndDrained" : "sent"),
            requestedPercent: percent, initialValue: outcome.initial.map { $0 * 100 }, finalValue: outcome.final.map { $0 * 100 },
            nativeTarget: percent, domainMinimum: 0, domainMaximum: 100, tolerance: outcome.tolerance.map { $0 * 100 },
            moves: outcome.moves, pickupReadPhases: 0, elapsedSeconds: outcome.seconds, nativeReadDiagnostic: nil)
        if let failure = outcome.failure {
            result.failure = .sliderFailed
            var response = failed(request, AgentModeFailure(outcome.events == 0 ? "sliderUnavailable" : "sliderFailed",
                    outcome.events == 0 ? failure + ", so nothing was sent." : failure + ". The slider was moved; read its value before acting again."),
                outcome: outcome.events == 0 ? "failedBeforeInput" : "failedNoReplay", count: sent.count, context: screen.context)
            response.ax = result
            return response
        }
        var response = succeeded(request, outcome: "valueReached", count: sent.count, context: screen.context)
        response.ax = result
        response.splitView = Self.halves(screen)
        return response
    }

    /// A plain `slider` command: the slider by its ID or label in whichever app on screen holds it.
    func setSlider(selector: SelectedAXRequest.SelectorKind, value: String, elementType: String?,
                   percent: Double) async -> SelectedHIDResponse {
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(), screenID: nil,
            screenUUID: nil, operation: .complete, token: nil, payload: .keepAlive)
        guard !inFlight else { return rejectBusy(request) }
        inFlight = true
        defer { inFlight = false }
        var sent = Sent()
        var context: SelectedHIDContext?
        do {
            // A plain command names no application: every one on screen is read, and the selector must
            // match in exactly one.
            let tree = try await device.agentTree(pid: nil, everyApplication: true)
            let measured = try PhysicalAgentTree.context(udid: udid, display: tree.display)
            context = measured
            let roots = try PhysicalAgentTree.roots(json: tree.json)
            // Every element on screen that the selector names, in any app: one and only one may match.
            var matches: [(application: FBSimulatorAXNode, node: FBSimulatorAXNode)] = []
            let wanted = value.trimmingCharacters(in: .whitespacesAndNewlines)
            func collect(_ node: FBSimulatorAXNode, in application: FBSimulatorAXNode) {
                let named = selector == .id ? node.identifier : node.label
                if named?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted, elementType == nil || node.type == elementType {
                    matches.append((application, node))
                }
                for child in node.children { collect(child, in: application) }
            }
            for application in roots where (application.pid ?? 0) > 0 { collect(application, in: application) }
            guard matches.count == 1, let match = matches.first, let pid = match.application.pid else {
                throw AgentModeFailure(matches.isEmpty ? "elementNotFound" : "ambiguousElement",
                    matches.isEmpty ? "No slider matches this selector on the device's screen."
                        : "The selector matches \(matches.count) elements on screen. Use a unique ID, or --element-type Slider.")
            }
            let screen = Screen(display: tree.display, context: measured, roots: roots, application: match.application,
                                pid: pid, started: currentTime, finished: currentTime)
            return try await setSlider(match.node, percent: percent, on: screen, request: request, kind: .sliderPercentage, sent: &sent)
        } catch {
            return failed(request, Self.typed(error), outcome: sent.count == 0 ? "failedBeforeInput" : "failedNoReplay",
                          count: sent.count, context: context, kind: .sliderPercentage, pid: nil)
        }
    }

    // MARK: - Keys

    private func keys(_ request: SelectedHIDRequest, keyboard: SelectedKeyboardRequest,
                      context: inout SelectedHIDContext?, sent: inout Sent) async throws -> SelectedHIDResponse {
        guard let pid = keyboard.expectedPID, pid > 0 else {
            throw AgentModeFailure("processEvidenceMissing", "The keys name no application, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        // Keys go to whatever has the keyboard's focus, so the field must be the chosen one, focused, in
        // the expected app, before the first key. The controller read the screen a moment ago and holds
        // this request to that read's fingerprint, so one live lookup at the field settles it; a field
        // the lookup cannot vouch for (the keyboard is over its middle, or no read is held) is read whole.
        let field: Field
        let measured: SelectedHIDContext
        var result = SelectedKeyboardResult(expectedPID: pid, focusID: keyboard.focusID)
        if let known = try await lookedUpField(request, pid: pid) {
            (field, measured) = known
            context = measured
        } else {
            let screen = try await read(request, pid: pid, context: &context)
            let snapshot = try screen.snapshot()
            let node = try snapshot.match(target: keyboard.fieldTarget)
            try request.agentAdmission?.target?.validate(node, allowingValueChange: false,
                                                        allowingMove: request.agentAdmission?.fieldMayMove == true)
            guard node.focused == true, node.enabled != false, node.hidden != true, node.pid == pid, let frame = node.frame else {
                throw AgentModeFailure("fieldNotFocused", "The text field no longer has the keyboard's focus, so no key was sent. Tap the field, then type from the capture in that reply.")
            }
            field = Field(frame: frame, identifier: node.identifier, type: node.type, identity: node.nativeIdentity, display: screen.display,
                          label: .some(node.label))
            measured = screen.context
            result.initialTarget = node
            result.lastValidatedTarget = node
        }
        // Sent in parts, each starting with every key up, with the field asked again before each part
        // after the first: a key that can move focus (Return, Tab, a shortcut) or a wait ends a part.
        for (index, part) in Self.parts(keyboard.events, interval: keyboard.effectiveFocusCheckInterval).enumerated() {
            if index > 0 {
                try await requireFocus(field, pid: pid, context: measured)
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
        var response = succeeded(request, outcome: "enqueuedAndDrained", count: sent.count, context: measured)
        response.keyboard = result
        return response
    }

    /// What the focus checks need to know about the field.
    private struct Field {
        let frame: CGRect
        let identifier: String?
        let type: String?
        let identity: FBSimulatorAXNativeIdentity?
        let display: PhysicalDeviceDisplay
        /// The field's label when it was admitted, when that is known.
        var label: String?? = nil
    }

    /// The admitted field, when the device finds it at its place with the keyboard's focus, on the
    /// display the capture was made on. Nil when a live lookup cannot say so.
    private func lookedUpField(_ request: SelectedHIDRequest, pid: Int32) async throws -> (Field, SelectedHIDContext)? {
        guard let admission = request.agentAdmission, admission.expectedPID == pid, let target = admission.target,
              admission.fieldMayMove != true else { return nil }
        let display = try await device.agentDisplay()
        let measured = try PhysicalAgentTree.context(udid: udid, display: display)
        try admission.validateContext(measured)
        let frame = CGRect(x: target.frame.x, y: target.frame.y, width: target.frame.width, height: target.frame.height)
        let field = Field(frame: frame, identifier: target.identifier, type: target.type, identity: target.nativeIdentity, display: display,
                          label: .some(target.label))
        // The element the device finds there must be the admitted field in every respect it can be asked
        // about: process, size, identifier, label, role and the text it holds.
        guard let hit = try? await device.agentHit(at: CGPoint(x: frame.midX, y: frame.midY), on: display, detail: .focus),
              Self.isField(hit, field, pid: pid), hit.focused == true,
              (hit.label ?? "") == (target.label ?? ""), Self.sameText(hit.value, target.value) else { return nil }
        return (field, measured)
    }

    private static func isField(_ hit: PhysicalAgentHit, _ field: Field, pid: Int32) -> Bool {
        hit.pid == pid && abs(hit.frame.width - field.frame.width) < 1 && abs(hit.frame.height - field.frame.height) < 1
            && (hit.identifier ?? "") == (field.identifier ?? "")
            && (hit.role == nil || hit.role == "AXTextField" || hit.role == "AXTextArea" || hit.role == "AXSearchField")
    }

    private static func sameText(_ live: String?, _ captured: FBSimulatorAXValue?) -> Bool {
        switch captured {
        case .string(let text): return (live ?? "") == text
        case .number(let number): return live.flatMap(Double.init) == number
        case .null, nil: return (live ?? "").isEmpty
        default: return false
        }
    }

    struct KeyPart {
        var delayBefore: Double = 0
        var steps: [PhysicalKeyStep] = []
    }

    /// The key events as parts between which the field's focus is asked again. A part ends where no
    /// key is held and the next key down follows a key that can move focus or a wait, or is the
    /// `interval`th since the last check, as `--focus-check-interval` asks and a simulator does.
    nonisolated static func parts(_ events: [SelectedKeyboardPrimitive], interval: Int = SelectedKeyboardRequest.defaultFocusCheckInterval) -> [KeyPart] {
        let shortcutModifiers: Set<UInt32> = [224, 226, 227, 228, 230, 231]
        var parts = [KeyPart()]
        var held: Set<UInt32> = []
        var mayHaveMoved = false
        var shortcutHeld: Set<UInt32> = []
        var downsSinceCheck = 0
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
                let due = mayHaveMoved || downsSinceCheck >= max(1, interval)
                var checked = false
                if due, held.isEmpty, !parts[parts.count - 1].steps.isEmpty {
                    parts.append(KeyPart())
                    downsSinceCheck = 0
                    checked = true
                } else if due, !mayHaveMoved, held.isSubset(of: [225, 229]), !parts[parts.count - 1].steps.isEmpty {
                    // Only Shift is held, across more letters than the interval allows unchecked: it is
                    // let go, the field is asked, and it is pressed again for the letters that follow.
                    let shifts = held.sorted()
                    parts[parts.count - 1].steps += shifts.reversed().map { PhysicalKeyStep(code: UInt64($0), pressed: false) }
                    parts.append(KeyPart(steps: shifts.map { PhysicalKeyStep(code: UInt64($0), pressed: true) }))
                    downsSinceCheck = 0
                }
                if code == 225 || code == 229 {
                    // Shift by itself types nothing and moves nothing: it neither counts towards the
                    // interval nor makes the next key a place to ask.
                    if checked { mayHaveMoved = false }
                } else {
                    downsSinceCheck += 1
                    mayHaveMoved = !SelectedKeyboardFocusGuard.onlyAddsText(code) || !shortcutHeld.isEmpty
                }
                if shortcutModifiers.contains(code) { shortcutHeld.insert(code) }
                held.insert(code)
                parts[parts.count - 1].steps.append(PhysicalKeyStep(code: UInt64(code), pressed: true))
            }
        }
        return parts
    }

    /// The field must still be the field, in its app, with the focus, by a whole new read. A lookup is
    /// not asked here: after keys have gone, what a device says of a control on the subscription it
    /// already had can be from before them (an iPad Pro on iPadOS 27.2 answered a switch's old value for
    /// seconds), and a focus that had moved would look as if it had stayed.
    private func requireFocus(_ field: Field, pid: Int32, context expected: SelectedHIDContext) async throws {
        let lost = AgentModeFailure("fieldNotFocused", "The keyboard's focus left the text field while typing, so the remaining keys were not sent. Read the screen to see what was typed; do not send the text again.")
        var ignored: SelectedHIDContext?
        let again = try await read(pid: pid, context: &ignored)
        guard again.context == expected else { throw lost }
        let current: FBSimulatorAXNode?
        if let identity = field.identity, let found = Self.find(identity, in: again.application) {
            current = found
        } else {
            // A field chosen by its ID or label carries no identity, and a field beside a counter of
            // its characters has a new one after every key: the one focused field of its type and
            // identifier, at a frame of its size, is it.
            let fields = Self.all(in: again.application).filter { node in
                guard node.type == field.type, node.identifier == field.identifier, node.focused == true,
                      abs((node.frame?.width ?? 0) - field.frame.width) < 1 else { return false }
                // A field that had an identity and has lost it must be where it was: only the text
                // beside it may have changed.
                if field.identity != nil, node.frame != field.frame { return false }
                if case let .some(label) = field.label { return node.label == label }
                return true
            }
            current = fields.count == 1 ? fields[0] : nil
        }
        guard let current, current.focused == true, current.type == field.type,
              current.identifier == field.identifier else { throw lost }
    }

    private static func all(in node: FBSimulatorAXNode) -> [FBSimulatorAXNode] {
        [node] + node.children.flatMap(all)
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
        // What the action asks to wait before it starts is waited before the screen is read, so the
        // checks below describe the screen the touch goes to.
        var leading = request.primitives
        var before = request.pinch?.preDelay ?? request.path?.preDelay ?? 0
        while request.pinch == nil, request.path == nil, let first = leading.first, first.kind == .delay {
            before += first.duration ?? 0
            leading.removeFirst()
        }
        if before > 0 { try await Task.sleep(for: .seconds(before)) }
        var screen = try await read(request, pid: admission.expectedPID, context: &context, check: Self.confirmedCheckAge)
        while true {
        let snapshot = try screen.snapshot()
        try admission.validateScreen(snapshot)
        let size = CGSize(width: screen.context.logicalWidth, height: screen.context.logicalHeight)
        let steps: [PhysicalTouchStep]
        let after: Double
        if let pinch = request.pinch {
            steps = try PhysicalDeviceGestures.pinchSteps(pinch, logicalSize: size)
            after = pinch.postDelay
        } else if var path = request.path {
            after = path.postDelay
            path.preDelay = 0
            path.postDelay = 0
            steps = PhysicalDeviceGestures.touchSteps(try path.primitives(logicalSize: size), edge: .none)
        } else {
            after = 0
            steps = PhysicalDeviceGestures.touchSteps(leading, edge: .none)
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
            if screen.reused {
                // A kept read stands only if the device confirms the control at its place now.
                guard try await confirmedLive(node, at: point, on: screen) else {
                    screen = try await read(request, pid: admission.expectedPID, context: &context)
                    continue
                }
            } else {
                try await requireClear(node, at: point, on: screen)
            }
        } else {
            let hit: PhysicalAgentHit?
            do {
                hit = try await device.agentHit(at: first, on: screen.display, detail: .none)
            } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" && screen.reused {
                screen = try await read(request, pid: admission.expectedPID, context: &context)
                continue
            }
            if screen.reused, hit == nil {
                screen = try await read(request, pid: admission.expectedPID, context: &context)
                continue
            }
            if let hit, hit.pid != screen.pid, !Self.belongs(hit.pid, to: screen.application) {
                // A coordinate action has no control to check, only its app: another process at the first
                // point is an alert or another app.
                throw AgentModeFailure("targetCovered", "Another app or an alert is at the first touch point, so nothing was sent. Check the capture in this reply and choose the point again.")
            }
        }
        try await send(steps, on: screen.display, sent: &sent)
        if after > 0 { try await Task.sleep(for: .seconds(after)) }
        var response = succeeded(request, outcome: "enqueuedAndDrained", count: sent.count, context: screen.context)
        response.splitView = Self.halves(screen)
        return response
        }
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
            try await PhaseTimer.measure("device.touch") { try await device.agentTouch(steps, on: display, partial: false) }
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
