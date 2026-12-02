import Foundation
import Testing
@testable import AXe

/// A slider that exists only as arithmetic: where its knob is for each value, and what a finger does to it.
private struct SimulatedSlider {
    enum Behaviour {
        /// The knob follows the finger's travel once the finger has moved `takeUp` points, and only
        /// when the press landed within `grab` points of the knob. A UISlider.
        case follows(takeUp: Double, grab: Double)
        /// The value is wherever the finger is.
        case jumps
        /// Nothing a finger does changes the value.
        case dead
    }
    /// The knob's position along the slider for values 0 and 1. `zero` above `one` is a reversed slider.
    let zero: Double
    let one: Double
    let behaviour: Behaviour
    var value: Double
    /// Readings are rounded to this, as "80%" is to a hundredth.
    var quantum: Double?
    /// The slider holds only this many evenly spaced values.
    var stops: Int?

    private var pressedAt: Double?
    private var valueAtPress = 0.0
    private var grabbed = false
    private var lead: Double?
    private(set) var touches = 0
    private(set) var held = false

    init(zero: Double, one: Double, behaviour: Behaviour, value: Double, quantum: Double? = nil, stops: Int? = nil) {
        self.zero = zero; self.one = one; self.behaviour = behaviour; self.value = value
        self.quantum = quantum; self.stops = stops
    }

    private func settled(_ raw: Double) -> Double {
        var result = min(max(raw, 0), 1)
        if let stops, stops > 1 { result = (result * Double(stops - 1)).rounded() / Double(stops - 1) }
        return result
    }

    mutating func down(at position: Double) {
        precondition(!held, "A second finger went down")
        held = true; touches += 1
        pressedAt = position; valueAtPress = value; lead = nil
        switch behaviour {
        case .follows(_, let grab): grabbed = abs(position - (zero + value * (one - zero))) <= grab
        case .jumps: grabbed = true; value = settled((position - zero) / (one - zero))
        case .dead: grabbed = false
        }
    }

    mutating func move(to position: Double) {
        precondition(held, "A move with no finger down")
        guard grabbed, let pressedAt else { return }
        switch behaviour {
        case .follows(let takeUp, _):
            let travel = position - pressedAt
            if lead == nil, abs(travel) > takeUp { lead = travel > 0 ? takeUp : -takeUp }
            guard let lead else { return }
            value = settled(valueAtPress + (travel - lead) / (one - zero))
        case .jumps: value = settled((position - zero) / (one - zero))
        case .dead: break
        }
    }

    mutating func up() {
        precondition(held, "A release with no finger down")
        held = false
    }

    var reading: Double {
        guard let quantum else { return value }
        return (value / quantum).rounded() * quantum
    }
}

private struct Run {
    var steps: [SliderFrameDrag.Step] = []
    var final: SliderFrameDrag.Step
    var reads = 0
    var presses = 0
}

/// Drives a plan against a simulated slider the way a device driver would: one read after every touch.
private func drive(_ plan: inout SliderFrameDrag, _ slider: inout SimulatedSlider, unreadableAfter: Int? = nil) -> Run {
    var run = Run(final: .gaveUp(fraction: nil, reason: .invalidInput))
    var step = plan.start()
    func along(_ point: SliderFrameDrag.Point) -> Double { plan.axis == .horizontal ? point.x : point.y }
    for _ in 0..<64 {
        run.steps.append(step)
        switch step {
        case .press(let from, let to):
            run.presses += 1
            slider.down(at: along(from)); slider.move(to: along(to))
        case .move(let from, let to):
            slider.move(to: along(from)); slider.move(to: along(to))
        case .release:
            slider.up()
        case .done, .gaveUp:
            run.final = step
            return run
        }
        if let unreadableAfter, run.reads >= unreadableAfter {
            step = plan.next(reading: nil)
        } else {
            run.reads += 1
            step = plan.next(reading: slider.reading)
        }
    }
    Issue.record("The plan did not end in 64 steps")
    return run
}

@Suite("Slider frame-drag plan")
struct SliderFrameDragTests {
    /// The Playground's UISlider on the Duo's outer screen: 334 points long, 34 high.
    private let frame = SliderFrameDrag.Frame(x: 24, y: 436, width: 334, height: 34)

    private func uiSlider(value: Double, takeUp: Double = 10, quantum: Double? = nil) -> SimulatedSlider {
        SimulatedSlider(zero: 24 + 14, one: 358 - 14, behaviour: .follows(takeUp: takeUp, grab: 15), value: value, quantum: quantum)
    }

    private func expectReached(_ run: Run, _ slider: SimulatedSlider, _ target: Double, tolerance: Double,
                               maximumReads: Int, _ comment: Comment? = nil) {
        guard case .done(let fraction) = run.final else {
            Issue.record("Ended with \(run.final), \(comment ?? "")")
            return
        }
        #expect(abs(fraction - target) <= tolerance + 1e-9, comment)
        #expect(abs(slider.value - target) <= tolerance + 0.006, comment)
        #expect(!slider.held, comment)
        #expect(run.reads <= maximumReads, "\(run.reads) reads, \(comment ?? "")")
        // Nothing is asked of the driver after the finger lifts but a read.
        if run.steps.count >= 2, case .release = run.steps[run.steps.count - 2] {} else { Issue.record("No release before the end") }
    }

    @Test("A slider that follows the finger is reached in a few reads", arguments: [
        (0.5, 0.25), (0.5, 0.8), (0.1, 0.9), (0.9, 0.05), (0.5, 0.52), (0.3, 0.28), (0.0, 0.5), (1.0, 0.5), (0.5, 0.0), (0.5, 1.0), (0.0, 1.0), (1.0, 0.0),
    ])
    func followsFinger(current: Double, target: Double) {
        var slider = uiSlider(value: current)
        var plan = SliderFrameDrag(frame: frame, current: current, target: target)
        let run = drive(&plan, &slider)
        expectReached(run, slider, target, tolerance: plan.tolerance, maximumReads: 6, "\(current) to \(target)")
        #expect(run.presses == 1, "\(current) to \(target)")
    }

    @Test("A long move on a slider that follows the finger needs one correction at most")
    func longMoveReadCount() {
        for (current, target) in [(0.5, 0.25), (0.2, 0.8), (0.9, 0.3)] {
            var slider = uiSlider(value: current)
            var plan = SliderFrameDrag(frame: frame, current: current, target: target)
            let run = drive(&plan, &slider)
            expectReached(run, slider, target, tolerance: plan.tolerance, maximumReads: 3, "\(current) to \(target)")
        }
    }

    @Test("A slider that jumps to the finger and reports whole percentages is reached", arguments: [
        (0.8, 1.0), (0.8, 0.37), (0.8, 0.0), (0.2, 0.81), (0.5, 0.52), (0.03, 0.97),
    ])
    func jumpsToFinger(current: Double, target: Double) {
        // PencilKit's opacity slider reports "80%" and has no thumb inset to speak of.
        let frame = SliderFrameDrag.Frame(x: 40, y: 600, width: 260, height: 44)
        var slider = SimulatedSlider(zero: 40, one: 300, behaviour: .jumps, value: current, quantum: 0.01)
        var plan = SliderFrameDrag(frame: frame, current: current, target: target)
        let run = drive(&plan, &slider)
        expectReached(run, slider, target, tolerance: plan.tolerance, maximumReads: 5, "\(current) to \(target)")
    }

    @Test("Every start and target on both kinds of slider ends within tolerance in six reads")
    func grid() {
        var worst = 0, total = 0, runs = 0
        for jumps in [false, true] {
            for takeUp in [0.0, 10.0] where !(jumps && takeUp > 0) {
                for quantum in [nil, 0.01] as [Double?] {
                    for start in stride(from: 0.0, through: 1.0, by: 0.125) {
                        for target in stride(from: 0.0, through: 1.0, by: 0.0625) {
                            var slider = jumps
                                ? SimulatedSlider(zero: 30, one: 352, behaviour: .jumps, value: start, quantum: quantum)
                                : uiSlider(value: start, takeUp: takeUp, quantum: quantum)
                            var plan = SliderFrameDrag(frame: frame, current: slider.reading, target: target)
                            let run = drive(&plan, &slider)
                            let name: Comment = "jumps \(jumps), take-up \(takeUp), quantum \(quantum ?? 0), \(start) to \(target)"
                            guard case .done(let fraction) = run.final else {
                                Issue.record("Ended with \(run.final): \(name)")
                                continue
                            }
                            #expect(abs(fraction - target) <= plan.tolerance + 1e-9 && !slider.held, name)
                            #expect(run.reads <= 6, "\(run.reads) reads: \(name)")
                            worst = max(worst, run.reads); total += run.reads; runs += 1
                        }
                    }
                }
            }
        }
        #expect(runs == 6 * 9 * 17)
        // Two reads when the long move lands, and seldom more than one correction.
        #expect(Double(total) / Double(runs) < 3.2, "mean \(Double(total) / Double(runs)), worst \(worst)")
    }

    @Test("A value that is already there sends no touch")
    func alreadyThere() {
        var slider = uiSlider(value: 0.4)
        var plan = SliderFrameDrag(frame: frame, current: 0.4, target: 0.405)
        let run = drive(&plan, &slider)
        #expect(run.final == .done(fraction: 0.4))
        #expect(slider.touches == 0 && run.reads == 0)
    }

    @Test("A slider that reports whole percentages is set to the percentage asked for, not one beside it")
    func wholePercentages() {
        // 0.98 and 0.97 differ by a hair more than 0.01 in floating point, and 0.51 from 0.50 likewise.
        for (current, target) in [(0.5, 0.51), (0.5, 0.49), (1.0, 0.99), (0.03, 0.97), (0.2, 0.625)] {
            var slider = SimulatedSlider(zero: 212.5, one: 418.5, behaviour: .follows(takeUp: 0, grab: 20), value: current, quantum: 0.01)
            var plan = SliderFrameDrag(frame: .init(x: 196.5, y: 983.5, width: 238, height: 36), current: current, target: target)
            let run = drive(&plan, &slider)
            guard case .done(let fraction) = run.final else {
                Issue.record("Ended with \(run.final) for \(current) to \(target)")
                continue
            }
            #expect(abs(fraction - target) <= 0.005 + 1e-9 && slider.touches == 1, "\(current) to \(target) read \(fraction)")
            #expect(run.reads <= 3)
        }
    }

    @Test("A slider whose value grows to the left is found out and reached")
    func reversedHorizontal() {
        for (current, target) in [(0.5, 0.25), (0.2, 0.8), (0.9, 0.1)] {
            var slider = SimulatedSlider(zero: 358 - 14, one: 24 + 14, behaviour: .follows(takeUp: 10, grab: 15), value: current)
            var plan = SliderFrameDrag(frame: frame, current: current, target: target)
            let run = drive(&plan, &slider)
            expectReached(run, slider, target, tolerance: plan.tolerance, maximumReads: 12, "\(current) to \(target)")
        }
    }

    @Test("A vertical slider is dragged along its height, upward for more")
    func vertical() {
        let frame = SliderFrameDrag.Frame(x: 300, y: 100, width: 40, height: 300)
        for (zero, one) in [(380.0, 120.0), (120.0, 380.0)] {
            var slider = SimulatedSlider(zero: zero, one: one, behaviour: .jumps, value: 0.2)
            var plan = SliderFrameDrag(frame: frame, current: 0.2, target: 0.7)
            #expect(plan.axis == .vertical)
            let run = drive(&plan, &slider)
            expectReached(run, slider, 0.7, tolerance: plan.tolerance, maximumReads: 8, "zero at \(zero)")
            for case .press(let from, let to) in run.steps { #expect(from.x == 320 && to.x == 320) }
            if zero > one, case .press(let from, let to)? = run.steps.first { #expect(to.y < from.y) }
        }
    }

    @Test("A track much shorter than the frame is measured from the moves")
    func shortTrack() {
        // The frame holds a label beside the slider: the knob travels 150 points of 334.
        var slider = SimulatedSlider(zero: 190, one: 340, behaviour: .jumps, value: 0.2)
        var plan = SliderFrameDrag(frame: frame, current: 0.2, target: 0.75)
        let run = drive(&plan, &slider)
        expectReached(run, slider, 0.75, tolerance: plan.tolerance, maximumReads: 6)
    }

    @Test("An element that never answers is given up on with no finger down")
    func noResponse() {
        var slider = SimulatedSlider(zero: 38, one: 344, behaviour: .dead, value: 0.5)
        var plan = SliderFrameDrag(frame: frame, current: 0.5, target: 0.8)
        let run = drive(&plan, &slider)
        #expect(run.final == .gaveUp(fraction: 0.5, reason: .noResponse))
        #expect(run.presses == 3 && !slider.held)
        #expect(plan.next(reading: 0.5) == run.final, "A finished plan answers the same again.")
    }

    @Test("A press that misses the knob is tried again at another estimate")
    func secondPressFindsTheKnob() {
        // No inset: at 0.02 the knob is 13 points left of where the first press lands, and only 6 points wide.
        var slider = SimulatedSlider(zero: 24, one: 358, behaviour: .follows(takeUp: 0, grab: 6), value: 0.02)
        var plan = SliderFrameDrag(frame: frame, current: 0.02, target: 0.6)
        let run = drive(&plan, &slider)
        expectReached(run, slider, 0.6, tolerance: plan.tolerance, maximumReads: 12)
        #expect(run.presses == 2)
    }

    @Test("A slider with a few fixed values reports the nearest one it could reach")
    func fixedStops() {
        var slider = SimulatedSlider(zero: 38, one: 344, behaviour: .jumps, value: 0, stops: 5)
        var plan = SliderFrameDrag(frame: frame, current: 0, target: 0.6)
        let run = drive(&plan, &slider)
        guard case .gaveUp(let fraction, let reason) = run.final else {
            Issue.record("Ended with \(run.final)")
            return
        }
        #expect(reason == .notConverging && (fraction == 0.5 || fraction == 0.75))
        #expect(!slider.held)

        var exact = SimulatedSlider(zero: 38, one: 344, behaviour: .jumps, value: 0, stops: 5)
        var reachable = SliderFrameDrag(frame: frame, current: 0, target: 0.75)
        expectReached(drive(&reachable, &exact), exact, 0.75, tolerance: reachable.tolerance, maximumReads: 6)
    }

    @Test("A value that cannot be read lifts the finger and says so")
    func unreadable() {
        var slider = uiSlider(value: 0.5)
        var plan = SliderFrameDrag(frame: frame, current: 0.5, target: 0.8)
        let run = drive(&plan, &slider, unreadableAfter: 0)
        #expect(run.final == .gaveUp(fraction: nil, reason: .unreadableValue))
        #expect(run.steps.count == 3 && !slider.held)

        var later = uiSlider(value: 0.5)
        var second = SliderFrameDrag(frame: frame, current: 0.5, target: 0.8)
        let read = drive(&second, &later, unreadableAfter: 1)
        guard case .gaveUp(let fraction?, .unreadableValue) = read.final else {
            Issue.record("Ended with \(read.final)")
            return
        }
        // The value read while the finger was down, after the long move.
        #expect(abs(fraction - 0.8) < 0.05 && !later.held)
    }

    @Test("Touches stay inside the bounds they are given")
    func bounds() {
        // The slider ends 6 points from the right edge of a 390-point screen.
        let frame = SliderFrameDrag.Frame(x: 50, y: 300, width: 334, height: 34)
        var options = SliderFrameDrag.Options()
        options.bounds = SliderFrameDrag.Frame(x: 0, y: 0, width: 390, height: 844)
        var slider = SimulatedSlider(zero: 64, one: 370, behaviour: .follows(takeUp: 10, grab: 15), value: 0.5)
        var plan = SliderFrameDrag(frame: frame, current: 0.5, target: 1, options: options)
        let run = drive(&plan, &slider)
        expectReached(run, slider, 1, tolerance: plan.tolerance, maximumReads: 4)
        for step in run.steps {
            switch step {
            case .press(let from, let to), .move(let from, let to):
                #expect((1...389).contains(from.x) && (1...389).contains(to.x))
                #expect(from.y == 317 && to.y == 317)
            default: break
            }
        }
        // The press itself lands on the slider.
        if case .press(let from, _)? = run.steps.first { #expect(from.x > 50 && from.x < 384) }
    }

    @Test("Input that makes no slider is refused before any touch")
    func invalidInput() {
        for (frame, current, target) in [
            (SliderFrameDrag.Frame(x: 0, y: 0, width: 0, height: 34), 0.5, 0.6),
            (frame, Double.nan, 0.6), (frame, 0.5, 1.2), (frame, -0.1, 0.5),
        ] {
            var plan = SliderFrameDrag(frame: frame, current: current, target: target)
            #expect(plan.start() == .gaveUp(fraction: nil, reason: .invalidInput))
        }
    }

    @Test("The tolerance is never finer than the track can give")
    func tolerance() {
        #expect(SliderFrameDrag(frame: frame, current: 0, target: 1).tolerance == 0.005)
        let short = SliderFrameDrag.Frame(x: 0, y: 0, width: 80, height: 20)
        #expect(abs(SliderFrameDrag(frame: short, current: 0, target: 1).tolerance - 1.5 / 60) < 1e-12)
        var options = SliderFrameDrag.Options()
        options.tolerance = 0.05
        #expect(SliderFrameDrag(frame: frame, current: 0, target: 1, options: options).tolerance == 0.05)
    }

    @Test("Slider values are read as fractions")
    func fractions() {
        #expect(SliderFrameDrag.fraction(text: "80%") == 0.8)
        #expect(SliderFrameDrag.fraction(text: " 80 % ") == 0.8)
        #expect(SliderFrameDrag.fraction(text: "80\u{00A0}%") == 0.8)
        #expect(SliderFrameDrag.fraction(text: "37,5%") == 0.375)
        #expect(SliderFrameDrag.fraction(text: "0%") == 0)
        #expect(SliderFrameDrag.fraction(text: "100%") == 1)
        #expect(SliderFrameDrag.fraction(text: "0.8") == 0.8)
        #expect(SliderFrameDrag.fraction(text: "1") == 1)
        #expect(SliderFrameDrag.fraction(text: "62") == 0.62)
        // A range that is no range, as PencilKit's opacity slider gives, is left out.
        #expect(SliderFrameDrag.fraction(text: "80%", minimum: 0, maximum: 0) == 0.8)
        #expect(SliderFrameDrag.fraction(text: "40", minimum: 0, maximum: 50) == 0.8)
        #expect(SliderFrameDrag.fraction(text: "-5", minimum: -10, maximum: 10) == 0.25)
        #expect(SliderFrameDrag.fraction(value: 3, minimum: 1, maximum: 5) == 0.5)
        #expect(SliderFrameDrag.fraction(value: 0.25) == 0.25)
        for text in [nil, "", "  ", "loud", "120%", "-3%", "250", "-0.5", "nan", "8 of 10"] {
            #expect(SliderFrameDrag.fraction(text: text) == nil, "\(text ?? "nil")")
        }
        #expect(SliderFrameDrag.fraction(text: "60", minimum: 0, maximum: 50) == nil)
        #expect(SliderFrameDrag.fraction(value: .infinity, minimum: 0, maximum: 1) == nil)
    }
}
