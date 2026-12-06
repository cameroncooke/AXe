import AppKit
import Foundation
import FBSimulatorControl

/// The same native revision and action deadline guard every input observation.
/// Cleanup identity remains available after the action deadline.
private final class SliderValueDeadlineFeed: FBSimulatorHIDLiveFreshnessProvider, FBSimulatorHIDCleanupIdentityProvider {
    let base: FBSimulatorHIDNativeFreshnessProvider
    let deadline: Double
    init(base: FBSimulatorHIDNativeFreshnessProvider, deadline: Double) {
        self.base = base; self.deadline = deadline
    }
    private func check() throws {
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            throw SliderValueFailure.rejected("Slider value action deadline expired before input")
        }
    }
    func observation() async throws -> FBSimulatorHIDSessionObservation {
        try check(); let value = try await base.observation(); try check(); return value
    }
    func validateCurrentRevision(expected: FBSimulatorHIDSessionObservation) throws {
        try check(); try base.validateCurrentRevision(expected: expected); try check()
    }
    func cleanupIdentity() async throws -> FBSimulatorHIDCleanupIdentity { try await base.cleanupIdentity() }
    func close() { base.close() }
}

/// Fixed path pacing and correction planning. Native calls still use the original action deadline.
enum SliderValuePathPlan {
    static let steps = 12
    static let pauseNanoseconds: UInt64 = 25_000_000
    /// A held value must stay unchanged this long to count as settled. While a contact moves, an
    /// iOS 27.2 slider's accessibility value refreshes only about every 300-350 ms, so a shorter
    /// window could accept a value the slider has already left.
    static let minimumSettleSeconds = 0.400
    /// One-pixel MOVEs before the value follows the contact. The slider height in native pixels
    /// bounds them for one contact; this caps that bound.
    static let engageMoveLimit = 256
    /// Feedback paths of `steps` MOVEs each position the contact. Corrections past the slider
    /// frame keep a margin, so a target at the end of the track can need more than four.
    static let maximumPaths = 6
    static let positioningMoveLimit = maximumPaths * steps
    /// Gain for a correction that ends past the slider frame, where the measured slope is unproved.
    static let outsideFrameGain = 0.9
    /// Measured delay before a slider's first value change reaches accessibility while held.
    static let firstChangeReadLatencySeconds = 0.2

    /// Engagement pacing: at most about one pixel of travel per first-change read latency for
    /// each pixel the target lies from the start, between the path pace and that latency.
    static func engagePause(remainingPixels: Double) -> UInt64 {
        let floor = Double(pauseNanoseconds) / 1_000_000_000
        guard remainingPixels.isFinite, remainingPixels > 0 else { return pauseNanoseconds }
        let seconds = min(max(firstChangeReadLatencySeconds / remainingPixels, floor), firstChangeReadLatencySeconds)
        return UInt64(seconds * 1_000_000_000)
    }
    /// The whole operation's time, on every route and runtime. A long move takes 9 to 10 s on a quiet
    /// Mac (iOS 27) and 14.6 s on a runtime before iOS 27, whose reads and Indigo input are slower. On a
    /// busy Mac the same moves took 13 to 27 s and ended correctly when allowed to; at the 15 s this
    /// was, they stopped part-way (boot storm of six simulators, 6 December 2026). The finger stays
    /// down for the whole of it, so a longer budget needs the display feed's age limit and the release
    /// confirmation to tolerate a busy Mac too: with those at 0.5 s and 100 ms, 25 s only brought more
    /// interrupted, uncertain releases (5 December 2026).
    static let budgetSeconds = 30.0

    /// One MOVE to an adjacent pixel and one back before UP.
    static let releaseMoves = 2

    /// The read-only check after UP: the value must hold for `minimumSettleSeconds`, then one final
    /// read agrees. A single accessibility read can stall for two seconds when several simulators
    /// are busy (5 December 2026: one read just after UP took 2.0 s on two simulators at once while
    /// the held reads before it took 20 to 116 ms), so this window is wider than one stall. A fast
    /// read still returns at once; the input has already ended.
    static let releasedVerificationSeconds = 6.0

    static func canBegin(remainingSeconds: Double, releaseReserveSeconds: Double) -> Bool {
        let pacingSeconds = Double(steps - 1) * Double(pauseNanoseconds) / 1_000_000_000
        let requiredSeconds = pacingSeconds + minimumSettleSeconds + releaseReserveSeconds
        return remainingSeconds.isFinite && releaseReserveSeconds.isFinite
            && releaseReserveSeconds >= 0 && remainingSeconds > requiredSeconds
    }

    static func correctionGain(iteration: Int) -> Double {
        // The first interval can include thumb take-up. Later intervals measure actual movement.
        iteration == 1 ? 0.5 : 1.0
    }
}

/// One retained contact and a bounded native-value feedback loop. The enclosing broker owns
/// the common input lease and retains this object if either child or input cleanup is uncertain.
@MainActor
final class SelectedSliderValueOperation {
    private let simulator: FBSimulator
    private let observation: FBSimulatorHIDSessionObservation
    private let live: FBSimulatorHIDNativeFreshnessProvider
    private let transportOwner: FBSimulatorHIDTransportOwner?
    private let selectorKind: SelectedAXRequest.SelectorKind
    private let selectorValue: String
    private let expectedPID: Int32
    private let elementType: String?
    private let readDiagnostics: SliderValueReadDiagnostics
    private let operationID = UUID()
    private var backend: FBSimulatorSliderBackend?
    private var session: FBSimulatorHIDSession?
    private var pickupHelper: SliderPickupHelper?
    private var deadline = 0.0
    private var started = 0.0
    private let releaseReserveSeconds = 1.5
    private var consumed = false
    private var currentPoint = CGPoint.zero
    private var moveCount = 0
    private var engageMoveCount = 0
    private var releaseMoveCount = 0
    private var initialValue: Double?
    private var finalValue: Double?
    private var nativeTarget: Double?
    private var domain: FBSimulatorSliderDomain?
    private var tolerance: Double?
    private(set) var requiresExternalRecovery = false
    private var cleanupDetail: String?

    init(simulator: FBSimulator, observation: FBSimulatorHIDSessionObservation,
         live: FBSimulatorHIDNativeFreshnessProvider,
         selectorKind: SelectedAXRequest.SelectorKind, selectorValue: String, expectedPID: Int32,
         elementType: String?,
         admissionGuard: (any FBSimulatorSliderAdmissionGuard)?,
         transportOwner: FBSimulatorHIDTransportOwner? = nil) {
        self.simulator = simulator; self.observation = observation; self.live = live
        self.selectorKind = selectorKind; self.selectorValue = selectorValue
        self.expectedPID = expectedPID; self.elementType = elementType; self.transportOwner = transportOwner
        readDiagnostics = SliderValueReadDiagnostics(admissionGuard: admissionGuard)
    }

    func run(percent: Double) async -> SelectedSliderValueExecution {
        started = ProcessInfo.processInfo.systemUptime
        deadline = started + SliderValuePathPlan.budgetSeconds
        var failure: String?
        var valueOutcome = "failed"
        do {
            guard !consumed else { throw SliderValueFailure.rejected("Slider value operation cannot be repeated") }
            consumed = true
            valueOutcome = try await perform(percent: percent)
        } catch { failure = String(describing: error) }
        // An unstructured task can release owned input even if the action was cancelled.
        let finished = await PhaseTimer.measure("slider.cleanup") { await Task { @MainActor in await self.cleanup() }.value }
        if finished.cleanup == "uncertain" {
            // The record this becomes is all that says why input is blocked: keep what could not be
            // confirmed about the release, and what had stopped the operation before it.
            failure = ["Slider value cleanup is uncertain. Do not repeat input.",
                       cleanupDetail.map { "Release: \($0)." },
                       failure.map { "The operation had stopped with: \($0)" }].compactMap { $0 }.joined(separator: " ")
        }
        let accepted = failure == nil && finished.cleanup != "uncertain"
        let delivery: String
        if finished.cleanup == "uncertain" { delivery = "uncertain" }
        else if finished.count == 0 { delivery = "notStarted" }
        else { delivery = accepted ? "enqueuedAndDrained" : "sent" }
        let executionOutcome: String
        if accepted { executionOutcome = valueOutcome }
        else if finished.count == 0 && finished.cleanup == "notNeeded" { executionOutcome = "failedBeforeInput" }
        else { executionOutcome = "failedNoReplay" }
        let receipt = SelectedSliderValueResult(outcome: accepted ? valueOutcome : "failed",
            reason: failure.map { String($0.prefix(1024)) },
            delivery: delivery,
            requestedPercent: percent, initialValue: initialValue, finalValue: finalValue, nativeTarget: nativeTarget,
            domainMinimum: domain?.minimum, domainMaximum: domain?.maximum, tolerance: tolerance ?? domain?.tolerance,
            moves: moveCount, pickupReadPhases: pickupHelper?.readPhases ?? 0,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
            nativeReadDiagnostic: failure == nil ? nil : readDiagnostics.failureSnapshot())
        return SelectedSliderValueExecution(receipt: receipt,
            outcome: executionOutcome,
            error: receipt.reason, enqueuedEventCount: finished.count, cleanup: finished.cleanup)
    }

    private func check(deadline: Double) throws {
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            throw SliderValueFailure.rejected("Slider value deadline expired")
        }
        try live.validateCurrentRevision(expected: observation)
    }

    private func perform(percent: Double) async throws -> String {
        // Numeric endpoints are dispatched to the semantic endpoint route before this owner exists.
        guard percent.isFinite, percent > 0, percent < 100, expectedPID > 0 else {
            throw SliderValueFailure.rejected("Interior Slider values require a finite percentage above 0 and below 100, and a current app PID")
        }
        try check(deadline: deadline)
        let bounded = SliderValueDeadlineFeed(base: live, deadline: deadline)
        let reader: FBSimulatorSliderBackend
        switch selectorKind {
        case .id:
            reader = FBSimulatorSliderBackend(simulator: simulator, observation: observation,
                freshnessProvider: live, identifier: selectorValue, expectedPID: expectedPID,
                elementType: elementType, admissionGuard: readDiagnostics)
        case .label:
            reader = FBSimulatorSliderBackend(simulator: simulator, observation: observation,
                freshnessProvider: live, label: selectorValue, expectedPID: expectedPID,
                elementType: elementType, admissionGuard: readDiagnostics)
        default: throw SliderValueFailure.rejected("Slider value requires an exact ID or label")
        }
        backend = reader
        try await PhaseTimer.measure("slider.prepare") { try await reader.prepare(operationID: operationID, deadline: deadline) }
        let initial = try await PhaseTimer.measure("slider.initialRead") {
            try await readNative(reader, phase: "initial", deadline: deadline)
        }
        let domain = try initial.requireDomain()
        self.domain = domain
        let initialValue = try initial.requireValue()
        self.initialValue = initialValue
        let requested = try domain.nativeValue(percent: percent)
        nativeTarget = requested
        let scale = CGFloat(observation.displayContext.scale)
        guard initial.node.enabled == true, initial.node.hidden == false,
              let reported = initial.node.frame, reported.width > reported.height else {
            throw SliderValueFailure.rejected("Slider value requires an enabled visible horizontal Slider")
        }
        // The contact's points are on the pixel grid; so are the frame's edges once rounding is taken out.
        let frame = SliderPixelGrid.snapped(reported, scale: scale)
        let tolerance = SliderPixelGrid.tolerance(domain: domain, width: frame.width, scale: scale)
        self.tolerance = tolerance
        if abs(initialValue - requested) <= tolerance {
            let final = try await readNative(reader, phase: "alreadyAtValueFinal", deadline: deadline, final: true)
            try final.requireSameTarget(as: initial, includeValue: true)
            finalValue = try final.requireValue()
            return "alreadyAtValue"
        }
        let helper = SliderPickupHelper(observation: observation, live: live,
            selectorKind: selectorKind, selectorValue: selectorValue, expectedPID: expectedPID, deadline: deadline)
        pickupHelper = helper
        let admitted = try await PhaseTimer.measure("slider.pickup") { try await helper.prepare(before: initial) }
        let pickup = admitted.pickup
        // Keep the exact admitted DOWN; feedback starts at its effective native pixel.
        currentPoint = try canonicalPoint(pickup)
        guard frame.contains(currentPoint), admitted.hitFrame.contains(currentPoint) else {
            throw SliderValueFailure.rejected("Effective Slider pickup is outside the admitted hit frame")
        }
        let confirmed = try await PhaseTimer.measure("slider.beforePickupRead") {
            try await readNative(reader, phase: "beforePickup", deadline: deadline)
        }
        try confirmed.requireSameTarget(as: initial, includeValue: true)
        try check(deadline: deadline)
        guard deadline - ProcessInfo.processInfo.systemUptime > 3 else {
            throw SliderValueFailure.rejected("Slider value has no release/readback reserve")
        }
        let hid = try await PhaseTimer.measure("slider.hidOpen") { () async throws -> FBSimulatorHIDSession in
            if let transportOwner {
                return try await FBSimulatorHIDSession.open(for: simulator, observation: observation,
                    liveFreshnessProvider: bounded, transportOwner: transportOwner)
            }
            return try await FBSimulatorHIDSession.open(for: simulator, observation: observation,
                liveFreshnessProvider: bounded)
        }
        session = hid
        let guardOwner = SliderPickupAdmissionGuard(observation: observation, pickup: pickup) {
            try await helper.confirm(backend: reader)
        }
        let down = try await PhaseTimer.measure("slider.down") { try await hid.begin(at: pickup, admissionGuard: guardOwner) }
        guard down.outcome == .retained, down.enqueuedEventCount == 1,
              down.cleanup == .notNeeded, let token = down.token else {
            throw SliderValueFailure.rejected("Slider pickup did not return one retained contact")
        }
        // This explicit native phase is the sole permission for this contact's value changes.
        try await reader.beginPhysicalValueFeedback(operationID: operationID,
            session: hid, beginReceipt: down, deadline: deadline)
        try await Task.sleep(nanoseconds: 150_000_000)
        let direction = requested > initialValue ? 1.0 : -1.0
        let trackSpan = Double(admitted.maximum.x - admitted.minimum.x)
        let pointsPerValue = trackSpan / (domain.maximum - domain.minimum)
        let pickupPoint = currentPoint
        try await PhaseTimer.measure("slider.engage") {
            try await engage(token: token, frame: frame, initial: initial,
                target: (requested, tolerance), direction: direction, pointsPerValue: pointsPerValue)
        }
        // Fast reads can only end engagement. The settled value then measures the lead; unless it
        // is already the target, which permits only the release, it is a full admission of the
        // screen and target that the first path is planned from.
        let engaged = try await PhaseTimer.measure("slider.engagedSettle") {
            try await settledValue(initial: initial, released: false, deadline: deadline,
                target: (requested, tolerance))
        }
        let engagedValue = try engaged.requireValue()
        guard (engagedValue - initialValue) * direction > 0,
              (engagedValue - requested) * direction <= tolerance else {
            throw SliderValueFailure.rejected("Slider value reversed or passed the target while engaging; no replay")
        }
        let lead = abs(currentPoint.x - pickupPoint.x) - CGFloat(abs(engagedValue - initialValue) * pointsPerValue)
        var travel = travelBounds(frame: frame, lead: lead, direction: direction)
        var reached = abs(engagedValue - requested) <= tolerance
        var next = currentPoint
        if !reached {
            let initialDistance = 0.5 * trackSpan * (requested - engagedValue) / (domain.maximum - domain.minimum)
            guard initialDistance.isFinite, initialDistance * direction > 0 else {
                throw SliderValueFailure.rejected("Initial local displacement is invalid")
            }
            next = try stepPoint(from: currentPoint, distance: initialDistance, direction: direction, within: travel)
            guard travel.contains(next) else {
                throw SliderValueFailure.rejected("Initial Slider path has no contained pixel progress")
            }
        }
        var previous: (x: CGFloat, value: Double) = (currentPoint.x, engagedValue)
        var previousPathLength = abs(Double(next.x - currentPoint.x))
        var requiresCleanSlope = false
        for iteration in 1...SliderValuePathPlan.maximumPaths where !reached {
            // A full current-screen admission precedes each corrective path.
            // Strict fast feedback can end owned input, but cannot admit another path.
            let pathStart = currentPoint
            let destination = next, bounds = travel
            try await PhaseTimer.measure("slider.path") { try await movePath(to: destination, token: token, frame: bounds) }
            let sample = try await PhaseTimer.measure("slider.pathSettle") {
                try await settledValue(initial: initial, released: false, deadline: deadline,
                    target: (requested, tolerance))
            }
            let value = try sample.requireValue()
            // Each settled sample measures the lead again; the bound follows the latest one.
            travel = travelBounds(frame: frame, lead: abs(currentPoint.x - pickupPoint.x)
                - CGFloat(abs(value - initialValue) * pointsPerValue), direction: direction)
            readDiagnostics.recordFeedbackPath(iteration: iteration, moves: moveCount, start: pathStart,
                current: currentPoint, previousX: previous.x, previousValue: previous.value,
                coherentSampleValue: value, requestedValue: requested, direction: direction,
                nativeTrackSpan: Double(admitted.maximum.x - admitted.minimum.x),
                pickupHitWidth: Double(admitted.hitFrame.width), snapshotID: sample.snapshotID)
            // One measured take-up path is permitted only after an exact first-path plateau.
            if iteration == 1, value == engagedValue {
                let hitWidth = Double(admitted.hitFrame.width)
                let distance = direction * min(previousPathLength, hitWidth / 2)
                let point = try canonicalPoint(CGPoint(x: currentPoint.x + CGFloat(distance), y: currentPoint.y))
                let effectiveDistance = Double(point.x - currentPoint.x)
                guard hitWidth.isFinite, hitWidth > 0, distance.isFinite, distance * direction > 0,
                      effectiveDistance * direction > 0, notLonger(effectiveDistance, than: previousPathLength),
                      abs(effectiveDistance) <= hitWidth / 2, travel.contains(point) else {
                    throw SliderValueFailure.rejected("Measured take-up path is unavailable or outside the Slider")
                }
                previous = (currentPoint.x, value)
                previousPathLength = abs(effectiveDistance)
                next = point
                requiresCleanSlope = true
                readDiagnostics.recordFeedbackDecision("takeUp", proposedDistance: distance, proposedNext: next)
                continue
            }
            guard (value - previous.value) * direction > 0,
                  (value - initialValue) * direction >= -tolerance,
                  (value - requested) * direction <= tolerance else {
                readDiagnostics.recordFeedbackDecision("rejectedProgressCheck")
                throw SliderValueFailure.rejected("Slider value stalled, reversed or passed the target; no replay")
            }
            if abs(value - requested) <= tolerance {
                readDiagnostics.recordFeedbackDecision("reached")
                reached = true; break
            }
            if requiresCleanSlope {
                // The take-up interval can include a flat value. Measure one clean interval before using its slope.
                let proposed = Double(admitted.maximum.x - admitted.minimum.x)
                    * (requested - value) / (domain.maximum - domain.minimum)
                let distance = direction * min(abs(proposed), previousPathLength)
                let point = try stepPoint(from: currentPoint, distance: distance, direction: direction, within: travel)
                let effectiveDistance = Double(point.x - currentPoint.x)
                guard iteration == 2, proposed.isFinite, proposed * direction > 0,
                      distance.isFinite, distance * direction > 0, effectiveDistance * direction > 0,
                      notLonger(effectiveDistance, than: previousPathLength), travel.contains(point) else {
                    throw SliderValueFailure.rejected("Clean local slope probe is unavailable or outside the Slider")
                }
                previous = (currentPoint.x, value)
                previousPathLength = abs(effectiveDistance)
                next = point
                requiresCleanSlope = false
                readDiagnostics.recordFeedbackDecision("cleanSlopeProbe", proposedDistance: proposed, proposedNext: next)
                continue
            }
            let deltaX = Double(currentPoint.x - previous.x)
            let slope = (value - previous.value) / deltaX
            guard deltaX.isFinite, deltaX * direction > 0, slope.isFinite, slope > 0 else {
                throw SliderValueFailure.rejected("Measured local Slider slope is invalid")
            }
            var gain = SliderValuePathPlan.correctionGain(iteration: iteration)
            var proposed = gain * (requested - value) / slope
            guard proposed.isFinite, proposed * direction > 0 else {
                throw SliderValueFailure.rejected("Local Slider correction cannot make progress")
            }
            var point = try stepPoint(from: currentPoint,
                distance: direction * min(abs(proposed), previousPathLength), direction: direction, within: travel)
            if !frame.contains(point) {
                // Past the frame the slope measured inside it is unproved: keep a margin so an
                // error in it undershoots, and measure again there.
                gain = min(gain, SliderValuePathPlan.outsideFrameGain)
                proposed = gain * (requested - value) / slope
                point = try stepPoint(from: currentPoint,
                    distance: direction * min(abs(proposed), previousPathLength), direction: direction, within: travel)
            }
            let effectiveDistance = Double(point.x - currentPoint.x)
            guard effectiveDistance * direction > 0, notLonger(effectiveDistance, than: previousPathLength),
                  travel.contains(point) else {
                throw SliderValueFailure.rejected("Pixel correction exceeds the preceding path or current frame")
            }
            previous = (currentPoint.x, value); previousPathLength = abs(effectiveDistance)
            next = point
            readDiagnostics.recordFeedbackDecision("localSlopeCorrection", slope: slope, gain: gain,
                proposedDistance: proposed, proposedNext: next)
        }
        guard reached else { throw SliderValueFailure.rejected("Slider target was not reached within its feedback paths") }
        let releaseBounds = travel
        try await PhaseTimer.measure("slider.release") {
            try await prepareRelease(token: token, frame: releaseBounds, initial: initial,
                target: (requested, tolerance), direction: direction)
        }
        let up = try await PhaseTimer.measure("slider.up") { try await hid.end(token) }
        guard up.outcome == .endedAndDrained, !(await hid.status().hasRetainedContact) else {
            throw SliderValueFailure.rejected("Slider contact did not end and drain")
        }
        // Input has ended. One fixed deadline now covers read-only verification.
        let verificationDeadline = ProcessInfo.processInfo.systemUptime + SliderValuePathPlan.releasedVerificationSeconds
        let (stable, final) = try await PhaseTimer.measure("slider.verify") {
            let stable = try await settledValue(initial: initial, released: true, deadline: verificationDeadline)
            return (stable, try await readNative(reader, phase: "final", deadline: verificationDeadline, final: true))
        }
        try final.requireSameTarget(as: stable, includeValue: false)
        finalValue = try final.requireValue()
        guard abs(try stable.requireValue() - requested) <= tolerance,
              abs(try final.requireValue() - requested) <= tolerance else {
            throw SliderValueFailure.rejected("Released Slider value differs from the requested value")
        }
        guard !(await hid.status().hasRetainedContact) else {
            throw SliderValueFailure.rejected("Slider contact changed during final verification")
        }
        try check(deadline: verificationDeadline)
        return "reached"
    }

    /// A slider can carry the contact's last movement into its value on UP: on iOS 27.2 a contact
    /// held still at the target after a fast final path moved on by about one frame of that
    /// path's velocity. One planned MOVE to an adjacent native pixel and one back to the held
    /// point make the last delivered motion a single pixel. The reached sample permits only UP,
    /// so a full admission precedes these MOVEs, and the held value must settle within
    /// tolerance again before UP. Released verification still decides the result.
    private func prepareRelease(token: FBSimulatorHIDContactToken, frame: CGRect,
        initial: FBSimulatorSliderCapabilities, target: (value: Double, tolerance: Double),
        direction: Double) async throws {
        guard let backend, let session else { throw SliderValueFailure.rejected("Slider feedback ownership is unavailable") }
        let admitted = try await readNative(backend, phase: "releaseAdmission",
            deadline: deadline - releaseReserveSeconds, physicalAdmission: initial)
        try admitted.requireSameTarget(as: initial, includeValue: false)
        guard abs(try admitted.requireValue() - target.value) <= target.tolerance else {
            throw SliderValueFailure.rejected("Held Slider value changed before release; no replay")
        }
        let held = currentPoint
        let pixel = CGFloat(1 / observation.displayContext.scale)
        // Prefer the pixel the final path just crossed; it cannot clamp at an endpoint.
        let candidates = [held.x - CGFloat(direction) * pixel, held.x + CGFloat(direction) * pixel].compactMap {
            try? canonicalPoint(CGPoint(x: $0, y: held.y))
        }
        guard let adjacent = candidates.first(where: { frame.contains($0) && $0 != held }) else {
            throw SliderValueFailure.rejected("No adjacent Slider pixel can prepare the release")
        }
        for point in [adjacent, held] {
            try check(deadline: deadline - releaseReserveSeconds)
            guard releaseMoveCount < SliderValuePathPlan.releaseMoves else {
                throw SliderValueFailure.rejected("Slider release MOVE limit reached")
            }
            let receipt = try await session.move(token, to: point)
            guard receipt.outcome == .moved, receipt.enqueuedEventCount == 1 else {
                throw SliderValueFailure.rejected("Slider release MOVE failed; no second gesture or replay")
            }
            currentPoint = point; moveCount += 1; releaseMoveCount += 1
            try await Task.sleep(nanoseconds: SliderValuePathPlan.pauseNanoseconds)
        }
        let settled = try await settledValue(initial: initial, released: false, deadline: deadline, target: target)
        guard abs(try settled.requireValue() - target.value) <= target.tolerance else {
            throw SliderValueFailure.rejected("Held Slider value left the target while preparing the release; no replay")
        }
    }

    /// A slider can hold its value for the first part of a contact's travel: on iOS 27.2 the
    /// value stays still for about 10 points, and the finger then leads the value by that
    /// distance for the rest of the contact. Step one native pixel at a time toward the target,
    /// inside the frame, until a fast read shows the value has changed, so the feedback paths
    /// start on a following thumb. Where the value follows at once this is one pixel. Fast
    /// reads only end this step; a value past the target stops input. Starting next to the
    /// frame edge the contact moves toward, the step can run out of frame and fail safely.
    /// The first change can take about 200 ms to reach accessibility, so a target only a few
    /// pixels beyond the start is approached slowly enough to stop within one pixel of it.
    private func engage(token: FBSimulatorHIDContactToken, frame: CGRect, initial: FBSimulatorSliderCapabilities,
        target: (value: Double, tolerance: Double), direction: Double, pointsPerValue: Double) async throws {
        guard let session else { throw SliderValueFailure.rejected("Slider feedback ownership is unavailable") }
        let start = currentPoint
        let startValue = try initial.requireValue()
        let scale = observation.displayContext.scale
        // The thumb is about as tall as the slider; a longer still interval is not a held thumb.
        let pixels = (Double(frame.height) * scale).rounded(.up)
        guard pixels.isFinite else { throw SliderValueFailure.rejected("Slider engagement bound is invalid") }
        let limit = Int(min(max(pixels, 1), Double(SliderValuePathPlan.engageMoveLimit)))
        let remainingPixels = abs(target.value - startValue) * pointsPerValue * scale
        let pause = SliderValuePathPlan.engagePause(remainingPixels: remainingPixels)
        for step in 1...limit {
            let point = try canonicalPoint(CGPoint(x: start.x + CGFloat(direction * Double(step) / scale), y: start.y))
            guard frame.contains(point), (point.x - currentPoint.x) * CGFloat(direction) > 0 else { break }
            try check(deadline: deadline - releaseReserveSeconds)
            let receipt = try await session.move(token, to: point)
            guard receipt.outcome == .moved, receipt.enqueuedEventCount == 1 else {
                throw SliderValueFailure.rejected("Slider MOVE failed; no second gesture or replay")
            }
            currentPoint = point; moveCount += 1; engageMoveCount += 1
            try await Task.sleep(nanoseconds: pause)
            let value = try await heldValue(initial: initial)
            guard value != startValue else { continue }
            guard (value - startValue) * direction > 0, (value - target.value) * direction <= target.tolerance else {
                throw SliderValueFailure.rejected("Slider value reversed or passed the target while engaging; no replay")
            }
            return
        }
        throw SliderValueFailure.rejected("Slider value did not follow the contact within its engagement bound; no replay")
    }

    /// Canonical points lie on the native pixel grid; compare their distances in whole pixels so
    /// floating-point remainders cannot make an equal path look longer.
    private func notLonger(_ distance: Double, than limit: Double) -> Bool {
        let scale = observation.displayContext.scale
        return (abs(distance) * scale).rounded() <= (abs(limit) * scale).rounded()
    }

    /// The canonical point `distance` points away. When less than half a pixel remains, one pixel
    /// toward the target: the smallest owned step, which leaves less than one pixel of error.
    private func stepPoint(from current: CGPoint, distance: Double, direction: Double,
                           within bounds: CGRect) throws -> CGPoint {
        // A step past the permitted bounds ends on their last native pixel instead.
        let pixel = CGFloat(1 / observation.displayContext.scale)
        let x = min(max(current.x + CGFloat(distance), bounds.minX), bounds.maxX - pixel)
        let point = try canonicalPoint(CGPoint(x: x, y: current.y))
        guard point == current else { return point }
        return try canonicalPoint(CGPoint(x: current.x + CGFloat(direction) * pixel, y: current.y))
    }

    /// One fast read of the held value on the owned handle. A read whose tree and raw values
    /// differ is a value in motion; it is read again inside the same deadline.
    private func heldValue(initial: FBSimulatorSliderCapabilities) async throws -> Double {
        guard let backend, let session else { throw SliderValueFailure.rejected("Slider feedback ownership is unavailable") }
        for _ in 1...4 {
            guard await session.status().hasRetainedContact else {
                throw SliderValueFailure.rejected("Slider contact changed during native feedback")
            }
            do {
                let sample = try await readNative(backend, phase: "engage", deadline: deadline - releaseReserveSeconds,
                    feedback: true, recoverValueMismatch: true)
                try sample.requireSameTarget(as: initial, includeValue: false)
                guard sample.node.enabled == true, sample.node.hidden == false else {
                    throw SliderValueFailure.rejected("Slider is no longer enabled and visible")
                }
                return try sample.requireValue()
            } catch FBSimulatorSliderError.inconsistentReadValue {
                try await Task.sleep(nanoseconds: SliderValuePathPlan.pauseNanoseconds)
            }
        }
        throw SliderValueFailure.rejected("Held Slider value did not read consistently")
    }

    /// Held moves stay on the slider's row. Toward the target they may pass the frame by the
    /// lead measured on this contact, so a value at the end of the track stays reachable. The
    /// extension is at most the slider's height and stays inside the application frame of the
    /// latest admitted full read and the display; without that frame there is no extension.
    private func travelBounds(frame: CGRect, lead: CGFloat, direction: Double) -> CGRect {
        guard lead.isFinite, lead > 0, let application = readDiagnostics.admittedApplicationFrame() else { return frame }
        let pixel = CGFloat(1 / observation.displayContext.scale)
        let extra = min(lead + pixel, frame.height)
        var bounds = frame
        if direction < 0 { bounds.origin.x -= extra }
        bounds.size.width += extra
        let allowed = bounds.intersection(application)
            .intersection(CGRect(origin: .zero, size: observation.displayContext.logicalSize))
        return allowed.contains(frame) ? allowed : frame
    }

    private func readNative(_ backend: FBSimulatorSliderBackend, phase: String, deadline: Double,
        final: Bool = false, feedback: Bool = false,
        physicalAdmission: FBSimulatorSliderCapabilities? = nil,
        recoverValueMismatch: Bool = false) async throws -> FBSimulatorSliderCapabilities {
        readDiagnostics.beginRead(phase, deadline: deadline)
        do {
            let value: FBSimulatorSliderCapabilities
            if final { value = try await backend.readFinal(deadline: deadline) }
            else if let physicalAdmission {
                value = try await backend.readPhysicalAdmission(expected: physicalAdmission, deadline: deadline)
            }
            else if feedback { value = try await backend.readFeedback(deadline: deadline) }
            else { value = try await backend.read(deadline: deadline) }
            readDiagnostics.endRead()
            return value
        } catch {
            let recoverable: Bool
            if case FBSimulatorSliderError.inconsistentReadValue = error { recoverable = recoverValueMismatch }
            else { recoverable = false }
            readDiagnostics.endRead(error: error, recoverable: recoverable)
            throw error
        }
    }

    private func settledValue(initial: FBSimulatorSliderCapabilities, released: Bool,
        deadline: Double, target: (value: Double, tolerance: Double)? = nil) async throws -> FBSimulatorSliderCapabilities {
        guard let backend, let session else { throw SliderValueFailure.rejected("Slider feedback ownership is unavailable") }
        let readDeadline = released ? deadline : deadline - releaseReserveSeconds
        var until = min(readDeadline, ProcessInfo.processInfo.systemUptime
            + (released ? SliderValuePathPlan.releasedVerificationSeconds : 2))
        var previous: Double?
        var stableSince = 0.0
        var fullAdmissionNext = false
        for _ in 1...128 {
            try check(deadline: readDeadline)
            let fullAdmission = !released && fullAdmissionNext
            guard fullAdmission || ProcessInfo.processInfo.systemUptime < until else { break }
            guard await session.status().hasRetainedContact == !released else {
                throw SliderValueFailure.rejected("Slider contact changed before native feedback")
            }
            let sample: FBSimulatorSliderCapabilities
            do {
                sample = try await readNative(backend,
                    phase: released ? "releasedSettle" : (fullAdmission ? "heldAdmission" : "heldSettle"),
                    deadline: fullAdmission ? readDeadline : until, feedback: !released && !fullAdmission,
                    physicalAdmission: fullAdmission ? initial : nil, recoverValueMismatch: !released)
            } catch FBSimulatorSliderError.inconsistentReadValue where !released {
                // Only a failed full read can have closed its selected handle. A fast read
                // retains that handle, so retry it read-only inside the same fixed window.
                previous = nil; stableSince = 0; fullAdmissionNext = fullAdmission
                try check(deadline: readDeadline)
                guard await session.status().hasRetainedContact else {
                    throw SliderValueFailure.rejected("Slider contact changed during native feedback")
                }
                try await Task.sleep(nanoseconds: 25_000_000)
                continue
            }
            let returned = ProcessInfo.processInfo.systemUptime
            try check(deadline: readDeadline)
            guard fullAdmission || returned < until else { break }
            guard await session.status().hasRetainedContact == !released else {
                throw SliderValueFailure.rejected("Slider contact changed during native feedback")
            }
            try sample.requireSameTarget(as: initial, includeValue: false)
            guard sample.node.enabled == true, sample.node.hidden == false else {
                throw SliderValueFailure.rejected("Slider is no longer enabled and visible")
            }
            let value = try sample.requireValue()
            if value != previous { previous = value; stableSince = returned }
            if returned - stableSince >= SliderValuePathPlan.minimumSettleSeconds {
                if released || fullAdmission { return sample }
                if let target, abs(value - target.value) <= target.tolerance {
                    // This sample permits only owned UP, followed by full final verification.
                    return sample
                }
                // Stability uses the fixed two-second fast-read phase. A fresh full screen read
                // then uses only the remaining original action budget, keeping the release reserve.
                fullAdmissionNext = true
            } else {
                if fullAdmission {
                    // The admitted value changed, or a typed mismatch invalidated the old sample.
                    // Settle again read-only, then admit the whole screen again before correction.
                    // The original action deadline, release reserve and 128-read bound do not reset.
                    until = min(readDeadline, returned + 2)
                }
                fullAdmissionNext = false
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw SliderValueFailure.rejected(released
            ? "Native Slider value did not settle within \(Int(SliderValuePathPlan.releasedVerificationSeconds)) seconds of release"
            : "Slider value settling or fresh screen admission did not finish within its read limits")
    }

    /// Snap in panel-native pixels so quarter-turn ties follow the actual digitizer axes.
    private func canonicalPoint(_ point: CGPoint) throws -> CGPoint {
        let context = observation.displayContext
        let normalized = try context.normalizedPoint(from: point)
        let size = context.nativePixelSize
        let pixels = CGPoint(x: (normalized.x * size.width).rounded(.toNearestOrAwayFromZero),
            y: (normalized.y * size.height).rounded(.toNearestOrAwayFromZero))
        let result: CGPoint
        switch context.rotation {
        case .rot0:
            result = CGPoint(x: pixels.x / context.scale, y: pixels.y / context.scale)
        case .rot90:
            result = CGPoint(x: (size.height - pixels.y) / context.scale, y: pixels.x / context.scale)
        case .rot180:
            result = CGPoint(x: (size.width - pixels.x) / context.scale,
                y: (size.height - pixels.y) / context.scale)
        case .rot270:
            result = CGPoint(x: pixels.y / context.scale, y: (size.width - pixels.x) / context.scale)
        @unknown default:
            throw SliderValueFailure.rejected("Display rotation is unsupported")
        }
        _ = try context.normalizedPoint(from: result)
        return result
    }

    /// Feedback path MOVEs, apart from the engagement and release MOVEs.
    private var positioningMoves: Int { moveCount - engageMoveCount - releaseMoveCount }

    private func movePath(to destination: CGPoint, token: FBSimulatorHIDContactToken, frame: CGRect) async throws {
        guard let session, positioningMoves + SliderValuePathPlan.steps <= SliderValuePathPlan.positioningMoveLimit,
              frame.contains(destination),
              SliderValuePathPlan.canBegin(remainingSeconds: deadline - ProcessInfo.processInfo.systemUptime,
                  releaseReserveSeconds: releaseReserveSeconds) else {
            throw SliderValueFailure.rejected("Slider path limit, frame or release reserve reached")
        }
        let start = currentPoint
        for step in 1...SliderValuePathPlan.steps {
            try check(deadline: deadline)
            let fraction = Double(step) / Double(SliderValuePathPlan.steps)
            let point = try canonicalPoint(CGPoint(x: start.x + (destination.x - start.x) * CGFloat(fraction),
                y: start.y + (destination.y - start.y) * CGFloat(fraction)))
            guard frame.contains(point), positioningMoves < SliderValuePathPlan.positioningMoveLimit else {
                throw SliderValueFailure.rejected("Slider path left its permitted bounds")
            }
            let receipt = try await session.move(token, to: point)
            guard receipt.outcome == .moved, receipt.enqueuedEventCount == 1 else {
                throw SliderValueFailure.rejected("Slider MOVE failed; no second gesture or replay")
            }
            currentPoint = point; moveCount += 1
            if step < SliderValuePathPlan.steps { try await Task.sleep(nanoseconds: SliderValuePathPlan.pauseNanoseconds) }
        }
    }

    private func cleanup() async -> (cleanup: String, count: Int) {
        guard !requiresExternalRecovery else { return ("uncertain", await session?.status().enqueuedEventCount ?? 0) }
        let childClean = await pickupHelper?.close() ?? true
        var cleanup = "notNeeded"
        var detail: [String] = childClean ? [] : ["the pickup read did not close"]
        if let session {
            do { cleanup = try await session.close().cleanup.rawValue }
            catch { cleanup = "uncertain"; detail.append("closing the input session failed: \(error)") }
            if cleanup == "uncertain", let evidence = await session.cleanupEvidence() {
                detail.append("trigger \(evidence.trigger.prefix(500))")
                detail.append("context \(evidence.contextValidation)")
                if evidence.timedOut { detail.append("the release ran out of time") }
                if let error = evidence.identityReadError { detail.append("identity read: \(error)") }
                if let error = evidence.contextValidationError { detail.append("context: \(error)") }
                if let error = evidence.errorDescription { detail.append("error: \(error)") }
                if let finished = evidence.finishedUptime {
                    detail.append(String(format: "after %.0f ms", (finished - evidence.startedUptime) * 1000))
                }
            }
        }
        if let backend { await backend.finish(operationID: operationID) }
        await live.closeAndWait()
        if !childClean || cleanup == "uncertain" {
            requiresExternalRecovery = true; cleanup = "uncertain"
            cleanupDetail = detail.isEmpty ? nil : detail.joined(separator: "; ")
        }
        return (cleanup, await session?.status().enqueuedEventCount ?? 0)
    }
}
