import FBSimulatorControl
import Foundation

/// Sets a slider on a physical device: one held finger on the knob, moved until the slider's own value
/// says it is there.
///
/// A device gives a slider's frame and its value and nothing else the simulator's slider route reads:
/// no scrubber positions, and no accessibility increment that lands on a chosen value. So the device
/// uses the plan a simulator uses for a slider without native geometry, `SliderFrameDrag`: press where
/// the knob should be, one long move, then small corrections, each followed by a read of the value.
/// On a device that read is a live lookup at the slider's middle, about 0.2 s, where a tree read is
/// 1.3 s or more (iPhone Duo, iOS 27.3).
///
/// The finger is lifted whatever happens: a failed read or move ends with one release.
@MainActor
struct PhysicalSlider {
    struct Result: Sendable {
        var initial: Double?
        var final: Double?
        var tolerance: Double?
        var moves = 0
        /// Touch events sent, each a down, a move or an up.
        var events = 0
        var failure: String?
        var seconds = 0.0
        var reached: Bool { failure == nil }
    }

    let device: any PhysicalAgentDevice
    let display: PhysicalDeviceDisplay
    let slider: FBSimulatorAXNode
    let application: FBSimulatorAXNode

    /// A held move is sent as points this far apart at most, this long apart, as on a simulator.
    private static let stepPoints = 6.0
    private static let stepSeconds = 0.012
    /// Points either side of the end point that the finger visits before it rests there.
    private static let settling: [CGFloat] = [-1, 1, -0.67, 0.67, -0.34, 0.34, 0]
    /// A held slider's value reaches a lookup a little after the finger stops.
    private static let settleSeconds = 0.3
    private static let timeLimit = 40.0

    func set(percent: Double) async -> Result {
        let started = ProcessInfo.processInfo.systemUptime
        var result = Result()
        var down: CGPoint?
        do {
            guard let frame = slider.frame, frame.width > 0, frame.height > 0 else {
                throw Failure("The slider has no place on screen")
            }
            let size = try CGSize(width: display.width, height: display.height)
            // The device must find the slider at its middle before a finger goes down: a lookup that
            // finds something else there is a refusal, not a reason to fall back on the value the tree
            // gave a moment ago.
            let current: Double
            switch try await look() {
            case .value(let fraction): current = fraction
            case .notTheSlider: throw Failure("Another element is at the slider's place on screen")
            case .notANumber:
                guard let fraction = Self.fraction(of: slider.value) else {
                    throw Failure("The slider's value is not a number, a percentage or a fraction, so it cannot be set to one")
                }
                current = fraction
            }
            result.initial = current
            var options = SliderFrameDrag.Options()
            options.bounds = SliderFrameDrag.Frame(x: 1, y: 1, width: Double(size.width) - 2, height: Double(size.height) - 2)
            var plan = SliderFrameDrag(frame: SliderFrameDrag.Frame(x: Double(frame.minX), y: Double(frame.minY),
                width: Double(frame.width), height: Double(frame.height)), current: current, target: percent / 100, options: options)
            result.tolerance = plan.tolerance
            var step = plan.start()
            if case .done = step {
                // Already there, by a lookup: confirmed by the read the command began with, or a new one.
                let confirmed = Self.fraction(of: slider.value).flatMap { abs($0 - current) <= plan.tolerance ? current : nil }
                let already: Double?
                if let confirmed { already = confirmed } else { already = try await fresh() }
                guard let value = already, abs(value - percent / 100) <= plan.tolerance else {
                    throw Failure("The slider's value changed as the command began")
                }
                step = .done(fraction: value)
            }
            var last: Double? = current
            var lifted = false
            planned: while true {
                guard ProcessInfo.processInfo.systemUptime - started < Self.timeLimit else {
                    throw Failure("The slider did not reach the value within \(Int(Self.timeLimit)) seconds")
                }
                try Task.checkCancellation()
                PhysicalDeviceTrace.note("slider.step", "\(step)")
                switch step {
                case let .press(from, to):
                    if placeUnknown.value {
                        // The read after the last lift could not say what is at the slider. Nothing has
                        // been sent since; another finger goes down only once the device says it is
                        // still the slider there.
                        switch try await place() {
                        case .value, .notANumber: placeUnknown.value = false
                        case .notTheSlider: throw Failure("Another element came over the slider during the drag")
                        case nil: throw Failure("The device could not say what is at the slider, so it was not touched again")
                        }
                    }
                    let start = CGPoint(x: from.x, y: from.y), end = CGPoint(x: to.x, y: to.y)
                    let path = [PhysicalTouchStep(points: [start], phase: .down, delayAfter: 0.08)] + Self.moves(from: start, to: end)
                    // Counted before they are sent: a touch that fails part way has still touched.
                    down = start
                    result.events += path.count
                    result.moves += path.count - 1
                    try await device.agentTouch(path, on: display, partial: true)
                    down = end
                case let .move(from, to):
                    let path = Self.moves(from: CGPoint(x: from.x, y: from.y), to: CGPoint(x: to.x, y: to.y))
                    result.events += path.count
                    result.moves += path.count
                    try await device.agentTouch(path, on: display, partial: true)
                    down = CGPoint(x: to.x, y: to.y)
                case let .release(at):
                    let point = CGPoint(x: at.x, y: at.y)
                    down = nil
                    result.events += 1
                    try await device.agentTouch([PhysicalTouchStep(points: [point], phase: .up)], on: display, partial: true)
                    lifted = true
                case let .done(fraction):
                    result.final = fraction
                    break planned
                case let .gaveUp(fraction, reason):
                    result.final = fraction
                    throw Failure(Self.text(reason))
                }
                try await Task.sleep(for: .seconds(Self.settleSeconds))
                let value = try await settled(after: last, final: lifted)
                PhysicalDeviceTrace.note("slider.read", "\(value.map { String(format: "%.4f", $0) } ?? "none") \(lifted ? "lifted" : "held") \(readsWhole.value ? "whole" : "lookup")")
                last = value
                lifted = false
                step = plan.next(reading: value)
            }
        } catch {
            result.failure = (error as? Failure)?.message ?? (error as? CLIOutputFailure)?.message
                ?? (error as? AgentModeFailure)?.message ?? error.localizedDescription
            if let point = down {
                // The finger comes up even after a failure. A lift that fails too is reported: the device
                // broker releases what a command leaves down when the command ends.
                do {
                    try await device.agentTouch([PhysicalTouchStep(points: [point], phase: .up)], on: display, partial: true)
                    result.events += 1
                } catch {
                    result.failure = (result.failure ?? "") + " The finger's release was not confirmed."
                }
                if let after = try? await fresh() { result.final = after }
            }
        }
        result.seconds = ProcessInfo.processInfo.systemUptime - started
        return result
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static func text(_ reason: SliderFrameDrag.GiveUp) -> String {
        switch reason {
        case .invalidInput: "The slider's frame or value could not be used"
        case .unreadableValue: "The slider's value could not be read back during the drag"
        case .noResponse: "The slider's value did not change when it was dragged"
        case .notConverging: "The slider would not settle on the value in the moves allowed"
        case .outOfReach: "The value is past where a finger can go on this screen"
        }
    }

    static func fraction(of value: FBSimulatorAXValue?) -> Double? {
        switch value {
        case .number(let number): SliderFrameDrag.fraction(value: number)
        case .string(let text): SliderFrameDrag.fraction(text: text)
        default: nil
        }
    }

    private enum Look {
        case value(Double)
        /// The device finds something other than the slider at its middle.
        case notTheSlider
        /// It is the slider, and its value is not a number.
        case notANumber
    }

    /// What the device finds at the slider's middle, and the slider's value as a fraction of its range.
    private func look() async throws -> Look {
        guard let frame = slider.frame else { return .notTheSlider }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard let hit = try await device.agentHit(at: point, on: display, detail: .value),
              hit.pid == (slider.pid ?? application.pid),
              abs(hit.frame.width - frame.width) < 1, abs(hit.frame.height - frame.height) < 1,
              (hit.identifier ?? "") == (slider.identifier ?? "") else { return .notTheSlider }
        return SliderFrameDrag.fraction(text: hit.value, minimum: hit.minimum, maximum: hit.maximum).map(Look.value) ?? .notANumber
    }

    /// The slider's value from a whole new read of its app: slower than a lookup, and always current.
    private func fresh() async throws -> Double? {
        let tree = try await device.agentTree(pid: application.pid, everyApplication: false)
        guard tree.display == display else { throw Failure("The display changed while the slider was held") }
        let roots = try PhysicalAgentTree.roots(json: tree.json)
        guard let root = roots.first(where: { $0.pid == application.pid }) else { return nil }
        // By its identity, or by what it says of itself at its place: a label beside the slider that
        // shows its value changes with the drag, and with it the name the identity is made from.
        guard let now = PhysicalAgentTree.again(slider, in: root), now.type == slider.type, now.frame == slider.frame,
              now.enabled != false, now.hidden != true else {
            throw Failure("The slider moved, was disabled or left the screen during the drag")
        }
        return Self.fraction(of: now.value)
    }

    /// The value once it has stopped changing.
    ///
    /// Two different things are asked of the device, and only one of them can go out of date. What is at
    /// the slider's middle (which process, what size, which identifier) is always asked: something else
    /// there ends the drag, whatever the value. The value itself is asked of a lookup first: two in a
    /// row that agree, or the third. A lookup that still shows the value from before the move may be
    /// telling the truth, or may be old: an iPad Pro on iPadOS 27.2 went on answering with the value the
    /// slider had when its tree was read, while its knob followed the finger to the end of the track. So
    /// an unchanged value is checked against a whole new read, and once the two have disagreed every
    /// later value of this command comes from a new read. The value after the finger lifts is always
    /// from a new read: it is the one reported.
    private func settled(after previous: Double?, final: Bool) async throws -> Double? {
        if readsWhole.value || final {
            var whole = try await fresh()
            // The read above left a tree to ask; the place is checked on it. A device that has
            // withdrawn that tree already is read and asked once more. With the finger still down, no
            // answer is no permission: more input would follow an unchecked place. Once it has lifted
            // nothing follows, and the value from the read stands.
            var place = try await place()
            if place == nil {
                whole = try await fresh()
                place = try await self.place()
            }
            switch place {
            case .notTheSlider: throw Failure("Another element came over the slider during the drag")
            case nil where !final: throw Failure("The device could not say what is at the slider during the drag")
            case nil:
                placeUnknown.value = true
                return whole
            default: return whole
            }
        }
        var seen: Double?? = nil
        for attempt in 1...3 {
            let value: Double?
            switch try await place() {
            case .value(let fraction): value = fraction
            case .notANumber: value = nil
            case .notTheSlider: throw Failure("Another element came over the slider during the drag")
            case nil:
                // The device withdrew the tree a lookup is asked of, as it does after input on some
                // devices: a whole read answers instead.
                readsWhole.value = true
                return try await settled(after: previous, final: final)
            }
            if case let .some(last) = seen, last == value { break }
            seen = .some(value)
            if attempt < 3 { try await Task.sleep(for: .milliseconds(200)) }
        }
        let looked: Double? = seen ?? nil
        guard looked == nil || looked == previous else { return looked }
        let whole = try await fresh()
        if whole != looked { readsWhole.value = true }
        return whole
    }

    /// `look()`, or nil when the device has no tree to ask at the moment.
    private func place() async throws -> Look? {
        do {
            return try await look()
        } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" {
            return nil
        }
    }

    /// Set once a lookup has been caught answering with an old value.
    private let readsWhole = Flag()
    /// Set when the read after a lift could not check the slider's place: checked before any new press.
    private let placeUnknown = Flag()
    private final class Flag: @unchecked Sendable { var value = false }

    private static func moves(from: CGPoint, to: CGPoint) -> [PhysicalTouchStep] {
        let distance = hypot(to.x - from.x, to.y - from.y)
        let count = max(1, Int((distance / stepPoints).rounded(.up)))
        var steps = (1...count).map { index -> PhysicalTouchStep in
            let part = CGFloat(index) / CGFloat(count)
            return PhysicalTouchStep(points: [CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)],
                                     phase: .move, delayAfter: stepSeconds)
        }
        // The finger settles where it stopped before the value is read. A slider's value follows the
        // finger several touch events late (an iPhone Duo on iOS 27.3: after a drag of 100 to 230
        // points the value read with the finger still down was 3 to 9 % short of where the lift then
        // left it, and holding still for two seconds changed nothing). The same point sent again does
        // not help: a touch that has not moved is no event. So the finger closes on the end point in
        // smaller and smaller steps either side of it, each a real move.
        if distance > 0 {
            let along = CGVector(dx: (to.x - from.x) / distance, dy: (to.y - from.y) / distance)
            for offset in settling {
                steps.append(PhysicalTouchStep(points: [CGPoint(x: to.x + along.dx * offset, y: to.y + along.dy * offset)],
                                               phase: .move, delayAfter: stepSeconds))
            }
        }
        steps[steps.count - 1].delayAfter = 0.05
        return steps
    }
}
