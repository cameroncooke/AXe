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
            guard let current = try await reading() ?? Self.fraction(of: slider.value) else {
                throw Failure("The slider's value is not a number, a percentage or a fraction, so it cannot be set to one")
            }
            result.initial = current
            var options = SliderFrameDrag.Options()
            options.bounds = SliderFrameDrag.Frame(x: 1, y: 1, width: Double(size.width) - 2, height: Double(size.height) - 2)
            var plan = SliderFrameDrag(frame: SliderFrameDrag.Frame(x: Double(frame.minX), y: Double(frame.minY),
                width: Double(frame.width), height: Double(frame.height)), current: current, target: percent / 100, options: options)
            result.tolerance = plan.tolerance
            var step = plan.start()
            planned: while true {
                guard ProcessInfo.processInfo.systemUptime - started < Self.timeLimit else {
                    throw Failure("The slider did not reach the value within \(Int(Self.timeLimit)) seconds")
                }
                try Task.checkCancellation()
                switch step {
                case let .press(from, to):
                    let start = CGPoint(x: from.x, y: from.y), end = CGPoint(x: to.x, y: to.y)
                    let path = [PhysicalTouchStep(points: [start], phase: .down, delayAfter: 0.08)] + Self.moves(from: start, to: end)
                    down = start
                    try await device.agentTouch(path, on: display, partial: true)
                    down = end
                    result.events += path.count
                    result.moves += path.count - 1
                case let .move(from, to):
                    let path = Self.moves(from: CGPoint(x: from.x, y: from.y), to: CGPoint(x: to.x, y: to.y))
                    try await device.agentTouch(path, on: display, partial: true)
                    down = CGPoint(x: to.x, y: to.y)
                    result.events += path.count
                    result.moves += path.count
                case let .release(at):
                    let point = CGPoint(x: at.x, y: at.y)
                    down = nil
                    try await device.agentTouch([PhysicalTouchStep(points: [point], phase: .up)], on: display, partial: true)
                    result.events += 1
                case let .done(fraction):
                    result.final = fraction
                    break planned
                case let .gaveUp(fraction, reason):
                    result.final = fraction
                    throw Failure(Self.text(reason))
                }
                try await Task.sleep(for: .seconds(Self.settleSeconds))
                step = plan.next(reading: try await settled())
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
                if let after = try? await reading() { result.final = after }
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

    /// The slider's value now, as a fraction of its range: what the device finds at the slider's middle
    /// must be the slider, in its app. Nil when it is not, or its value is not a number.
    private func reading() async throws -> Double? {
        guard let frame = slider.frame else { return nil }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard let hit = try await device.agentHit(at: point, on: display, detail: .value),
              hit.pid == (slider.pid ?? application.pid),
              abs(hit.frame.width - frame.width) < 1, abs(hit.frame.height - frame.height) < 1,
              (hit.identifier ?? "") == (slider.identifier ?? "") else { return nil }
        return SliderFrameDrag.fraction(text: hit.value, minimum: hit.minimum, maximum: hit.maximum)
    }

    /// The value once it has stopped changing: two lookups in a row that agree, or the third.
    private func settled() async throws -> Double? {
        var previous: Double?? = nil
        for attempt in 1...3 {
            let value = try await reading()
            if case let .some(last) = previous, last == value { return value }
            previous = .some(value)
            if attempt < 3 { try await Task.sleep(for: .milliseconds(200)) }
        }
        return previous ?? nil
    }

    private static func moves(from: CGPoint, to: CGPoint) -> [PhysicalTouchStep] {
        let distance = hypot(to.x - from.x, to.y - from.y)
        let count = max(1, Int((distance / stepPoints).rounded(.up)))
        var steps = (1...count).map { index -> PhysicalTouchStep in
            let part = CGFloat(index) / CGFloat(count)
            return PhysicalTouchStep(points: [CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)],
                                     phase: .move, delayAfter: stepSeconds)
        }
        // The finger rests where it stopped before the value is read.
        steps[steps.count - 1].delayAfter = 0.05
        return steps
    }
}
