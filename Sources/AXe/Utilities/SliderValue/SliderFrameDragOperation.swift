import AppKit
import Foundation
import FBSimulatorControl

/// Sets a slider that gives no native value range or scrubber geometry, by dragging along its frame
/// and reading its value back: PencilKit's opacity slider, which reports "80%" and a range of 0 to 0,
/// and any slider-like element whose value is a percentage or a number from 0 to 1.
///
/// `SliderFrameDrag` plans the touches. This owner reads the application's tree for each value, in the
/// operation's bound application, and sends each touch on one owned contact. The enclosing broker
/// owns the common input lease, as it does for the native route.
@MainActor
final class SliderFrameDragOperation {
    /// How the element is found again in each read.
    struct Target {
        let selectorKind: SelectedAXRequest.SelectorKind
        let selectorValue: String
        let elementType: String?
        let expectedPID: Int32
    }

    private let simulator: FBSimulator
    private let observation: FBSimulatorHIDSessionObservation
    private let live: FBSimulatorHIDNativeFreshnessProvider
    private let target: Target
    private let admission: AgentModeSliderAdmission?
    private let transportOwner: FBSimulatorHIDTransportOwner?
    private var session: FBSimulatorHIDSession?
    private var token: FBSimulatorHIDContactToken?
    private var moves = 0
    private var events = 0
    private var touched = false
    private var started = 0.0
    private var deadline = 0.0
    private var initialFraction: Double?
    private var finalFraction: Double?
    private var tolerance: Double?
    private var frame: CGRect?
    /// Why the last press was refused before its touch-down, when it was.
    private var pressRefusal: String?

    /// One move of the held contact is sent as points this far apart at most, this long apart.
    private static let stepPoints = 6.0
    private static let stepNanoseconds: UInt64 = 12_000_000
    private static let restNanoseconds: UInt64 = 30_000_000
    /// A value is read once it has had this long to reach the tree, and counts as settled when a read
    /// this much later agrees. A slider's value in the tree trails a held contact: measured on
    /// PencilKit's opacity slider (iPadOS 27.3), reads 250 ms apart agreed on a value the slider was
    /// still leaving. The native route waits 400 ms for the same reason.
    private static let firstReadNanoseconds: UInt64 = 300_000_000
    private static let settleNanoseconds: UInt64 = 400_000_000

    init(simulator: FBSimulator, observation: FBSimulatorHIDSessionObservation,
         live: FBSimulatorHIDNativeFreshnessProvider, target: Target,
         admission: AgentModeSliderAdmission?, transportOwner: FBSimulatorHIDTransportOwner?) {
        self.simulator = simulator; self.observation = observation; self.live = live
        self.target = target; self.admission = admission; self.transportOwner = transportOwner
    }

    /// The refusal of a control that is a slider in name only, such as the Home screen's page
    /// control, whose value reads "Page 1 of 2". Fixed text, so the agent reply may carry it.
    nonisolated static let noReadableValue = "The slider gives no value AXe can read as a percentage or a number from 0 to 1, so it cannot be set to one"

    /// Whether the native route's refusal is the one this route exists for: the element is there and
    /// gives no numeric value range. Nothing was sent.
    static func handles(_ execution: SelectedSliderValueExecution) -> Bool {
        execution.outcome == "failedBeforeInput" && execution.enqueuedEventCount == 0
            && execution.cleanup == "notNeeded" && execution.receipt.reason == "unsupportedValueDomain"
    }

    func run(percent: Double) async -> SelectedSliderValueExecution {
        started = ProcessInfo.processInfo.systemUptime
        deadline = started + SliderValuePathPlan.budgetSeconds
        var failure: String?
        var outcome = "failed"
        do { outcome = try await PhaseTimer.measure("slider.frameDrag") { try await perform(fraction: percent / 100) } }
        catch { failure = Self.text(error) }
        // An unstructured task lifts an owned contact even if the action was cancelled.
        let finished = await Task { @MainActor in await self.cleanup() }.value
        if finished.cleanup == "uncertain" { failure = "Slider cleanup is uncertain. Do not repeat input." }
        let accepted = failure == nil
        let delivery: String
        if finished.cleanup == "uncertain" { delivery = "uncertain" }
        else if finished.count == 0 { delivery = "notStarted" }
        else { delivery = accepted ? "enqueuedAndDrained" : "sent" }
        let executionOutcome: String
        if accepted { executionOutcome = outcome }
        else if finished.count == 0 && finished.cleanup == "notNeeded" { executionOutcome = "failedBeforeInput" }
        else { executionOutcome = "failedNoReplay" }
        let receipt = SelectedSliderValueResult(phase: "frameDrag", outcome: accepted ? outcome : "failed",
            reason: failure.map { String($0.prefix(1024)) }, delivery: delivery, requestedPercent: percent,
            initialValue: initialFraction.map { $0 * 100 }, finalValue: finalFraction.map { $0 * 100 },
            nativeTarget: percent, domainMinimum: 0, domainMaximum: 100, tolerance: tolerance.map { $0 * 100 },
            moves: moves, pickupReadPhases: 0,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - started, nativeReadDiagnostic: nil)
        return SelectedSliderValueExecution(receipt: receipt, outcome: executionOutcome, error: receipt.reason,
            enqueuedEventCount: finished.count, cleanup: finished.cleanup,
            covered: pressRefusal != nil && executionOutcome == "failedBeforeInput")
    }

    private static func text(_ error: Error) -> String {
        if case SliderValueFailure.rejected(let message) = error { return message }
        if let failure = error as? AgentModeFailure { return failure.message }
        return String(describing: error)
    }

    private func check() throws {
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            throw SliderValueFailure.rejected("The slider did not reach the value within 15 seconds")
        }
        try live.validateCurrentRevision(expected: observation)
    }

    // MARK: - Reading

    private struct Reading {
        let frame: CGRect
        let fraction: Double?
        let roots: [FBSimulatorAXNode]
    }

    private func matches(_ node: FBSimulatorAXNode) -> Bool {
        if let type = target.elementType, node.type != type { return false }
        let wanted = target.selectorValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch target.selectorKind {
        case .id: return node.identifier?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
        case .label: return node.label?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
        default: return false
        }
    }

    nonisolated static func fraction(of value: FBSimulatorAXValue?) -> Double? {
        switch value {
        case .number(let number): return SliderFrameDrag.fraction(value: number)
        case .string(let text): return SliderFrameDrag.fraction(text: text)
        default: return nil
        }
    }

    /// One read of the bound application's tree: the element, where it is and its value.
    private func read(allowingValueChange: Bool) async throws -> Reading {
        try check()
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        let policy = try FBSimulatorAXAcquisitionPolicy(timeoutSeconds: min(max(remaining, 0.1), 8), maximumAttempts: 2)
        let acquisition = try await PhaseTimer.measure("slider.frameDrag.read") {
            try await FBSimulatorAXSnapshot.acquire(for: simulator, expectedPID: target.expectedPID,
                observation: observation, freshnessProvider: live, policy: policy, includeNativeIdentity: false)
        }
        guard acquisition.outcome == .ready, let roots = acquisition.snapshot?.roots, !roots.isEmpty,
              roots.allSatisfy({ $0.pid == target.expectedPID }) else {
            throw SliderValueFailure.rejected("The app's accessibility tree could not be read")
        }
        try admission?.validateScreen(roots, observation: observation, allowingValueChange: allowingValueChange)
        var found: [FBSimulatorAXNode] = []
        func walk(_ node: FBSimulatorAXNode) {
            if matches(node) { found.append(node) }
            node.children.forEach(walk)
        }
        roots.forEach(walk)
        guard found.count == 1, let node = found.first, node.pid == target.expectedPID else {
            throw SliderValueFailure.rejected(found.isEmpty ? "The slider is no longer on screen"
                : "The selector matches \(found.count) elements")
        }
        guard node.enabled != false, node.hidden != true, let frame = node.frame,
              [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0 else {
            throw SliderValueFailure.rejected("The slider is not enabled and visible")
        }
        try check()
        return Reading(frame: frame, fraction: Self.fraction(of: node.value), roots: roots)
    }

    /// The value once it has reached the tree: two reads in a row that agree, or the fourth.
    private func settledFraction() async throws -> Double? {
        try await Task.sleep(nanoseconds: Self.firstReadNanoseconds)
        var previous: Double??
        for attempt in 1...4 {
            let reading = try await read(allowingValueChange: true)
            guard reading.frame == frame else { throw SliderValueFailure.rejected("The slider moved on screen during the drag") }
            if let previous, previous == reading.fraction { return reading.fraction }
            previous = .some(reading.fraction)
            if attempt < 4 { try await Task.sleep(nanoseconds: Self.settleNanoseconds) }
        }
        return previous ?? nil
    }

    // MARK: - Admission of the press

    /// Whether the element a lookup at the press point answered with is where the slider's contact may
    /// go down: the slider itself, or a part of it such as its knob. A part lies on the slider: its
    /// frame holds the point and stays within the slider's frame, widened by half the slider's
    /// thickness, or by 22 points when that is more, for a knob that is larger than its track (a 28
    /// point knob on a 4 point track). A part is also nothing a touch would work by itself: a button,
    /// a link, a switch or a field that sits on the slider is another control, however small, and gets
    /// no touch meant for the knob. Anything else at the point, a sheet or another control over the
    /// slider, is not the slider.
    nonisolated static func pressLandsOnSlider(hitFrame: CGRect, hitIsSlider: Bool, hitType: String? = nil,
                                               slider: CGRect, point: CGPoint) -> Bool {
        guard [hitFrame.minX, hitFrame.minY, hitFrame.width, hitFrame.height].allSatisfy(\.isFinite),
              hitFrame.width > 0, hitFrame.height > 0, slider.width > 0, slider.height > 0,
              hitFrame.insetBy(dx: -0.5, dy: -0.5).contains(point), slider.contains(point) else { return false }
        if hitIsSlider { return abs(hitFrame.minX - slider.minX) < 0.5 && abs(hitFrame.minY - slider.minY) < 0.5
            && abs(hitFrame.width - slider.width) < 0.5 && abs(hitFrame.height - slider.height) < 0.5 }
        if let hitType, controlsOfTheirOwn.contains(hitType) { return false }
        let margin = max(min(slider.width, slider.height) / 2, 22)
        return slider.insetBy(dx: -margin, dy: -margin).contains(hitFrame)
    }

    /// Element types that take a touch for themselves.
    nonisolated static let controlsOfTheirOwn: Set<String> = [
        "Button", "Link", "CheckBox", "Switch", "Toggle", "RadioButton", "TextField", "SecureTextField", "SearchField",
        "TextArea", "TextView", "PopUpButton", "MenuButton", "MenuItem", "ComboBox", "Slider", "Stepper", "Incrementor",
        "SegmentedControl", "Tab", "Key", "Cell", "Picker", "PickerWheel", "DatePicker", "ColorWell",
    ]

    /// A live lookup at the press point, in the slider's own app. The tree read says the slider is
    /// enabled and visible in its app; it does not say what is on top of it. Another window over the
    /// knob, as one iPad window can be over another, or a sheet of the same app, would take the
    /// touch. So the element the simulator finds at the point must belong to the slider's process and
    /// be the slider or a part of it; otherwise nothing is sent.
    private func admitPress(at point: CGPoint) async throws {
        func refuse(_ reason: String) -> SliderValueFailure {
            pressRefusal = reason
            return .rejected(reason)
        }
        guard let frame else { throw refuse("The slider's frame is unknown, so no touch was sent") }
        try check()
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        let policy = try FBSimulatorAXAcquisitionPolicy(timeoutSeconds: min(max(remaining, 0.1), 4), maximumAttempts: 1)
        let acquisition = try await PhaseTimer.measure("slider.frameDrag.pressCheck") {
            try await FBSimulatorAXSnapshot.acquire(at: point, for: simulator, expectedPID: target.expectedPID,
                observation: observation, freshnessProvider: live, policy: policy, includeNativeIdentity: false)
        }
        guard acquisition.outcome == .ready, let hit = acquisition.snapshot?.roots.first else {
            throw refuse(acquisition.outcome == .noElementAtPoint
                ? "Nothing answers where the slider's knob should be, so no touch was sent"
                : "Something else is over the slider: what answers at its knob is not the slider's app, so no touch was sent")
        }
        guard hit.pid == target.expectedPID, let hitFrame = hit.frame,
              Self.pressLandsOnSlider(hitFrame: hitFrame, hitIsSlider: matches(hit), hitType: hit.type, slider: frame, point: point) else {
            throw refuse("Something else is over the slider: the element at its knob is not the slider or a part of it, so no touch was sent")
        }
        try check()
    }

    // MARK: - Touching

    private func cgPoint(_ point: SliderFrameDrag.Point) -> CGPoint { CGPoint(x: point.x, y: point.y) }

    private func move(from: CGPoint, to: CGPoint) async throws {
        guard let session, let token else { throw SliderValueFailure.rejected("No contact is down") }
        let distance = hypot(to.x - from.x, to.y - from.y)
        let steps = max(1, Int((distance / Self.stepPoints).rounded(.up)))
        for step in 1...steps {
            try check()
            let part = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
            let receipt = try await session.move(token, to: point)
            guard receipt.outcome == .moved else { throw SliderValueFailure.rejected("A move of the slider's contact failed; it was not repeated") }
            moves += 1
            if step < steps { try await Task.sleep(nanoseconds: Self.stepNanoseconds) }
        }
        // The contact rests on its last point with two more events there. Measured on PencilKit's
        // opacity slider (iPadOS 27.3): the value it gives while a contact is held is the one before
        // the contact's last event, so after a path of 6-point steps it read up to 3 % behind where the
        // contact had stopped, and stayed there until the contact moved again.
        for _ in 1...2 {
            try await Task.sleep(nanoseconds: Self.restNanoseconds)
            try check()
            guard try await session.move(token, to: to).outcome == .moved else {
                throw SliderValueFailure.rejected("A move of the slider's contact failed; it was not repeated")
            }
            moves += 1
        }
    }

    private func perform(fraction wanted: Double) async throws -> String {
        guard wanted.isFinite, (0...1).contains(wanted), target.expectedPID > 0 else {
            throw SliderValueFailure.rejected("A slider value is a percentage from 0 to 100 in a known app")
        }
        let first = try await read(allowingValueChange: false)
        guard let current = first.fraction else {
            throw SliderValueFailure.rejected(Self.noReadableValue)
        }
        frame = first.frame
        initialFraction = current
        finalFraction = current
        var options = SliderFrameDrag.Options()
        // Touches stay inside the application's own frame and the display.
        let display = CGRect(origin: .zero, size: observation.displayContext.logicalSize)
        let application = first.roots.first?.frame.map { $0.intersection(display) } ?? display
        let bounds = application.isNull || application.isEmpty ? display : application
        options.bounds = .init(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
        options.minimumMove = 1 / max(observation.displayContext.scale, 1)
        var plan = SliderFrameDrag(frame: .init(x: first.frame.minX, y: first.frame.minY,
            width: first.frame.width, height: first.frame.height), current: current, target: wanted, options: options)
        tolerance = plan.tolerance
        var step = plan.start()
        var position = CGPoint.zero
        while true {
            try check()
            switch step {
            case .done(let fraction):
                finalFraction = fraction
                return touched ? "reached" : "alreadyAtValue"
            case .gaveUp(let fraction, let reason):
                finalFraction = fraction ?? finalFraction
                throw SliderValueFailure.rejected(Self.message(reason, reached: fraction, wanted: wanted))
            case .press(let from, let to):
                let hid = try await openSession()
                // The contact goes down only where the simulator finds the slider. The check runs
                // inside the session's input admission, immediately before the DOWN it permits.
                let press = cgPoint(from)
                let admission = SliderPickupAdmissionGuard(observation: observation, pickup: press) { [self] in
                    try await admitPress(at: press)
                }
                pressRefusal = nil
                let down: FBSimulatorHIDSessionReceipt
                do { down = try await hid.begin(at: press, admissionGuard: admission) }
                catch {
                    // The session wraps what its guard threw; the refusal itself is what the caller is told.
                    if let pressRefusal { throw SliderValueFailure.rejected(pressRefusal) }
                    throw error
                }
                guard down.outcome == .retained, let contact = down.token else {
                    throw SliderValueFailure.rejected("The slider's contact did not go down")
                }
                token = contact
                touched = true
                position = cgPoint(from)
                try await Task.sleep(nanoseconds: 60_000_000)
                try await move(from: position, to: cgPoint(to))
                position = cgPoint(to)
            case .move(_, let to):
                try await move(from: position, to: cgPoint(to))
                position = cgPoint(to)
            case .release:
                guard let session, let contact = token else { throw SliderValueFailure.rejected("No contact is down") }
                let up = try await session.end(contact)
                token = nil
                guard up.outcome == .endedAndDrained else { throw SliderValueFailure.rejected("The slider's contact did not lift cleanly") }
                // The session stays open for the read that follows: closing it closes the context feed.
            }
            let reading = try await settledFraction()
            if let reading { finalFraction = reading }
            step = plan.next(reading: reading)
        }
    }

    private static func message(_ reason: SliderFrameDrag.GiveUp, reached: Double?, wanted: Double) -> String {
        let got = reached.map { String(format: "It reads %.4g%%.", $0 * 100) } ?? "Its value could not be read."
        let want = String(format: "%.4g%%", wanted * 100)
        switch reason {
        case .invalidInput: return "The slider has no usable frame or value. No input was sent."
        case .unreadableValue: return "The slider's value could not be read back during the drag. \(got)"
        case .noResponse: return "Dragging along the element did not change its value. \(got)"
        case .notConverging: return "The slider could not be set to \(want) by dragging. \(got)"
        case .outOfReach: return "The slider could not be set to \(want) without dragging outside its app. \(got)"
        }
    }

    private func openSession() async throws -> FBSimulatorHIDSession {
        if let session { return session }
        let hid: FBSimulatorHIDSession
        if let transportOwner {
            hid = try await FBSimulatorHIDSession.open(for: simulator, observation: observation,
                liveFreshnessProvider: live, transportOwner: transportOwner)
        } else {
            hid = try await FBSimulatorHIDSession.open(for: simulator, observation: observation, liveFreshnessProvider: live)
        }
        session = hid
        return hid
    }

    /// Closes the open session, which lifts a contact it still holds, and counts what it sent.
    private func closeSession() async throws -> String {
        guard let open = session else { return "notNeeded" }
        defer { session = nil; token = nil }
        do {
            let cleanup = try await open.close().cleanup.rawValue
            events += await open.status().enqueuedEventCount
            return cleanup
        } catch {
            events += await open.status().enqueuedEventCount
            throw error
        }
    }

    private func cleanup() async -> (cleanup: String, count: Int) {
        let cleanup = (try? await closeSession()) ?? "uncertain"
        return (cleanup, events)
    }
}
