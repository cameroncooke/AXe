import Foundation

/// Plans one slider command for a slider that gives nothing but its frame and its value: press where
/// the knob should be, make one long move toward the wanted value, read the value back, correct with
/// small moves, release and read once more.
///
/// The type is pure. It holds no simulator, device or accessibility types, sends no touch and reads
/// no value; a driver does both and feeds each value back in:
///
///     var plan = SliderFrameDrag(frame: frame, current: 0.8, target: 0.25)
///     var step = plan.start()
///     while true {
///         switch step {
///         case .press(let from, let to):  // touch down at `from`, move to `to`, keep the finger down
///         case .move(let from, let to):   // move the held finger from `from` to `to`
///         case .release(let at):          // lift the finger
///         case .done, .gaveUp:            // no finger is down; stop
///         }
///         step = plan.next(reading: /* the slider's value now, as a fraction, or nil */)
///     }
///
/// Every `press`, `move` and `release` is followed by exactly one read. A command whose long move
/// lands costs two reads, one held and one after the release; each correction adds one. The plan
/// never leaves a finger down: it answers `done` or `gaveUp` only after a `release`, or before any
/// press.
///
/// What it assumes about the slider, and what it finds out:
/// - The knob travels along the longer side of the frame. The value grows to the right, or upward
///   on a vertical slider, until the values read back show the opposite.
/// - The track is taken to be the frame less half its thickness at each end, which is where a
///   UISlider's thumb stops. A slider whose track is something else is measured from the moves.
/// - A slider may follow the finger's travel (UISlider) or jump to the finger (most custom ones), and
///   may ignore the first few points of a contact. A move that changes nothing is made again,
///   longer; a press that never changes anything is tried again at another estimate of the knob.
struct SliderFrameDrag: Sendable {
    struct Point: Equatable, Sendable {
        var x: Double
        var y: Double
        init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    struct Frame: Equatable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    enum Axis: String, Equatable, Sendable { case horizontal, vertical }

    struct Options: Equatable, Sendable {
        /// How far from the wanted fraction still counts as there: half a percent, which for a slider
        /// that reports whole percentages is the nearest one. Never less than a move and a half of
        /// the track; `SliderFrameDrag.tolerance` is the figure in use.
        var tolerance = 0.005
        /// Moves after the long one, for each press.
        var maximumCorrections = 5
        /// Presses. A second or third follows only a press that changed nothing, or a value that
        /// moved as the finger lifted.
        var maximumContacts = 3
        /// Where a touch may go, in the frame's coordinates: the screen, or the app's window. A move
        /// may leave the slider's frame along its length, never this.
        var bounds: Frame?
        /// The shortest move worth sending, in points.
        var minimumMove = 1.0
        /// The slider's direction of travel; nil takes the frame's longer side.
        var axis: Axis?
        init() {}
    }

    enum GiveUp: String, Equatable, Sendable {
        /// The frame has no size, or the fractions are not finite numbers in 0...1.
        case invalidInput
        /// A value could not be read back.
        case unreadableValue
        /// No press changed the value.
        case noResponse
        /// The value would not come within tolerance in the moves and presses allowed.
        case notConverging
        /// The finger would have to leave the permitted bounds.
        case outOfReach
    }

    enum Step: Equatable, Sendable {
        /// Touch down at `from`, move to `to`, keep the finger down, then read the value.
        case press(from: Point, to: Point)
        /// Move the held finger from `from` to `to`, keep it down, then read the value.
        case move(from: Point, to: Point)
        /// Lift the finger, which is at `at`, then read the value.
        case release(at: Point)
        /// The value read after the last release is within tolerance. No finger is down.
        case done(fraction: Double)
        /// Stopped short. `fraction` is the last value read, nil if none could be. No finger is down.
        case gaveUp(fraction: Double?, reason: GiveUp)
    }

    /// A held slider's value can take this long to reach the accessibility tree; a driver whose
    /// reads are faster waits this long after a move before it reads.
    static let settleSeconds = 0.4
    /// A move is a path, not a jump: a driver sends a point every few points of travel, about this
    /// many points a second.
    static let pointsPerSecond = 500.0
    /// Touch events a driver sends at a move's last point once the path has reached it, a few tens
    /// of milliseconds apart, before it reads. Measured on PencilKit's opacity slider (iPadOS 27.3):
    /// the value it gives while a contact is held is the one before the contact's last event, so
    /// without them it read up to 3 % behind where the contact had stopped, and every correction
    /// chased a value that was already out of date.
    static let restingEvents = 2

    let frame: Frame
    let target: Double
    let axis: Axis
    /// The accepted distance from `target`, as a fraction.
    let tolerance: Double
    private let options: Options
    private let valid: Bool

    private enum Phase: Equatable { case idle, held, lifted, finished }
    private var phase = Phase.idle
    private var value: Double
    /// Points of travel for the whole range, signed: positive when the value grows with the coordinate.
    private var slope: Double
    private let frameSlope: Double
    private var finger = 0.0
    private var contacts = 0
    private var corrections = 0
    private var unchanged = 0
    private var respondedThisContact = false
    private var respondedEver = false
    /// A finger position and the value read there, after the contact's first response.
    private var anchor: (position: Double, value: Double)?
    private var plannedChange = 0.0
    /// Where the finger was at the last held reading of this contact.
    private var lastHeld: Double?
    private var pendingGiveUp: GiveUp?
    private var final: Step?
    /// Values read back so far.
    private(set) var reads = 0

    init(frame: Frame, current: Double, target: Double, options: Options = Options()) {
        self.frame = frame
        self.target = target
        self.options = options
        let axis = options.axis ?? (frame.height > frame.width ? .vertical : .horizontal)
        self.axis = axis
        let length = axis == .horizontal ? frame.width : frame.height
        let thickness = axis == .horizontal ? frame.height : frame.width
        valid = [frame.x, frame.y, frame.width, frame.height, current, target].allSatisfy(\.isFinite)
            && frame.width > 0 && frame.height > 0 && (0...1).contains(current) && (0...1).contains(target)
            && options.tolerance.isFinite && options.tolerance > 0 && options.minimumMove > 0
        let inset = min(max(thickness, 0) / 2, length / 4)
        let track = max(length - 2 * inset, 1)
        // On screen y grows downward, and a vertical slider's value grows upward.
        frameSlope = axis == .horizontal ? track : -track
        slope = frameSlope
        value = current
        tolerance = max(options.tolerance, 1.5 * options.minimumMove / track)
    }

    /// The first step: a press, or `done` when the value is already within tolerance.
    mutating func start() -> Step {
        guard valid else { return finish(.gaveUp(fraction: nil, reason: .invalidInput)) }
        guard phase == .idle, contacts == 0 else { return final ?? .gaveUp(fraction: lastKnown, reason: .notConverging) }
        if isThere(value) { return finish(.done(fraction: value)) }
        return press()
    }

    /// The step after the last one, given the value read since it; nil when it could not be read.
    mutating func next(reading: Double?) -> Step {
        switch phase {
        case .idle: return start()
        case .finished: return final ?? .gaveUp(fraction: lastKnown, reason: .notConverging)
        case .held: return afterMove(reading)
        case .lifted: return afterRelease(reading)
        }
    }

    // MARK: - Steps

    private mutating func press() -> Step {
        contacts += 1
        corrections = 0
        unchanged = 0
        respondedThisContact = false
        anchor = nil
        lastHeld = nil
        // A third press, after two that changed nothing, takes the value to grow the other way.
        if !respondedEver, contacts == 3 { slope = -frameSlope }
        let from = clampedToFrame(knobEstimate())
        let to = destination(from: from, escalation: 1)
        plannedChange = slope == 0 ? 0 : (to - from) / slope
        finger = to
        phase = .held
        return .press(from: point(from), to: point(to))
    }

    private mutating func afterMove(_ reading: Double?) -> Step {
        guard let reading, reading.isFinite else { return release(giveUp: .unreadableValue) }
        reads += 1
        let previous = value
        value = min(max(reading, 0), 1)
        let changed = abs(value - previous) > 1e-9
        if changed {
            // A value at an end of the range says only that the finger is at or past that end.
            let inside = value > 0.001 && value < 0.999
            let moved = value - previous
            if !respondedThisContact {
                // The first response of a contact holds a thumb's slack, or the jump of a slider
                // that goes to the finger, so it measures nothing. Only a long move answered by a
                // change the other way of about its size says the value grows the other way.
                if abs(plannedChange) >= 0.2, moved * plannedChange < 0, abs(moved) >= abs(plannedChange) / 2 {
                    slope = -slope
                }
            } else if let last = lastHeld, abs(moved) >= 0.03, abs(finger - last) >= options.minimumMove,
                      (moved > 0) != ((finger - last) / slope > 0) {
                // A later move of the same contact that the value answered the other way.
                slope = -slope
                anchor = nil
            } else if inside, let anchor, abs(value - anchor.value) >= max(0.03, 3 * tolerance),
                      abs(finger - anchor.position) >= options.minimumMove {
                // Two readings of one contact after its first response lie on the slider's own line.
                adopt((finger - anchor.position) / (value - anchor.value))
            }
            if !inside { anchor = nil } else if anchor == nil { anchor = (finger, value) }
            respondedThisContact = true
            respondedEver = true
            unchanged = 0
        } else {
            unchanged += 1
        }
        lastHeld = finger
        if isThere(value) { return release(giveUp: nil) }
        // Three moves in a row that change nothing: the press missed the knob, or the slider has
        // no value between the one it holds and the next.
        if unchanged >= 3 { return release(giveUp: respondedThisContact ? .notConverging : nil) }
        guard corrections < options.maximumCorrections else { return release(giveUp: .notConverging) }
        let from = finger
        let to = destination(from: from, escalation: pow(2, Double(unchanged)))
        // A press that changed nothing may still be tried again elsewhere.
        guard abs(to - from) >= options.minimumMove / 4 else {
            return release(giveUp: respondedThisContact ? .outOfReach : nil)
        }
        corrections += 1
        finger = to
        return .move(from: point(from), to: point(to))
    }

    private mutating func release(giveUp: GiveUp?) -> Step {
        pendingGiveUp = giveUp
        phase = .lifted
        return .release(at: point(finger))
    }

    private mutating func afterRelease(_ reading: Double?) -> Step {
        if let reading, reading.isFinite {
            reads += 1
            value = min(max(reading, 0), 1)
        } else if pendingGiveUp == nil {
            pendingGiveUp = .unreadableValue
        }
        if pendingGiveUp != .unreadableValue, isThere(value) { return finish(.done(fraction: value)) }
        if let pendingGiveUp { return finish(.gaveUp(fraction: lastKnown, reason: pendingGiveUp)) }
        guard contacts < options.maximumContacts else {
            return finish(.gaveUp(fraction: lastKnown, reason: respondedEver ? .notConverging : .noResponse))
        }
        return press()
    }

    private mutating func finish(_ step: Step) -> Step {
        phase = .finished
        final = step
        return step
    }

    private var lastKnown: Double? { reads > 0 ? value : nil }

    /// Within tolerance of the target; 0.98 is within 0.01 of 0.97 though their difference is not quite 0.01.
    private func isThere(_ fraction: Double) -> Bool { abs(fraction - target) <= tolerance + 1e-9 }

    // MARK: - Geometry

    private var low: Double { axis == .horizontal ? frame.x : frame.y }
    private var length: Double { axis == .horizontal ? frame.width : frame.height }
    private var thickness: Double { axis == .horizontal ? frame.height : frame.width }

    private func point(_ position: Double) -> Point {
        axis == .horizontal ? Point(x: position, y: frame.y + frame.height / 2)
            : Point(x: frame.x + frame.width / 2, y: position)
    }

    /// Where a finger may be along the slider: past each end of the frame by the frame's thickness,
    /// 24 points at least, and inside the permitted bounds.
    private var reach: ClosedRange<Double> {
        let extra = max(thickness, 24)
        var lower = low - extra, upper = low + length + extra
        if let bounds = options.bounds {
            let start = axis == .horizontal ? bounds.x : bounds.y
            let size = axis == .horizontal ? bounds.width : bounds.height
            lower = max(lower, start + 1)
            upper = min(upper, start + size - 1)
        }
        return lower <= upper ? lower...upper : low...(low + length)
    }

    private func clampedToFrame(_ position: Double) -> Double {
        let margin = min(1, length / 4)
        return min(max(position, low + margin), low + length - margin)
    }

    /// Where the knob is taken to be for the value last read. The first press takes the track to be
    /// the frame less half its thickness at each end; a second, after a press that changed nothing,
    /// the whole frame; a third, the first again with the value growing the other way. After a
    /// contact the slider answered, the knob is where that finger left it.
    private func knobEstimate() -> Double {
        let inset = min(thickness / 2, length / 4)
        if respondedEver { return min(max(finger, low + inset), low + length - inset) }
        let rising = (frameSlope > 0) == (contacts < 3)
        switch contacts {
        case 2:
            return rising ? low + value * length : low + (1 - value) * length
        default:
            let track = length - 2 * inset
            return rising ? low + inset + value * track : low + inset + (1 - value) * track
        }
    }

    /// The finger position for the next move: the remaining error at the current slope, the whole
    /// reach for an end of the range, and never less than the shortest move.
    private func destination(from: Double, escalation: Double) -> Double {
        let error = target - value
        let towardUpper = (error > 0) == (slope > 0)
        let limits = reach
        if target <= 0 || target >= 1 { return towardUpper ? limits.upperBound : limits.lowerBound }
        var distance = abs(slope * error) * escalation
        // A move that changed nothing is made again, and at least far enough to take up a thumb's slack.
        distance = max(distance, options.minimumMove, escalation > 1 ? 4 * escalation : 0)
        let wanted = from + (towardUpper ? distance : -distance)
        return min(max(wanted, limits.lowerBound), limits.upperBound)
    }

    /// A measured slope replaces the frame's when it is one a slider inside this frame could have.
    private mutating func adopt(_ measured: Double) {
        let scale = abs(measured / frameSlope)
        guard measured.isFinite, measured != 0, (0.2...1.5).contains(scale) else { return }
        slope = measured
    }

    // MARK: - Values

    /// A slider value as a fraction of its range, or nil when the text is not one.
    ///
    /// - "80%", "80 %", "80,5%" are percentages.
    /// - A number with a usable range (`minimum` below `maximum`) is placed in it: 40 in 0...50 is 0.8.
    /// - A bare number in 0...1 is the fraction itself, and one above 1 up to 100 is a percentage.
    static func fraction(text: String?, minimum: Double? = nil, maximum: Double? = nil) -> Double? {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let percentSigns: Set<Character> = ["%", "\u{066A}", "\u{FE6A}", "\u{FF05}"]
        let isPercentage = text.contains(where: percentSigns.contains)
        text.removeAll { percentSigns.contains($0) || $0.isWhitespace || $0 == "\u{00A0}" || $0 == "\u{202F}" }
        if text.contains(","), !text.contains(".") { text = text.replacingOccurrences(of: ",", with: ".") }
        guard let number = Double(text), number.isFinite else { return nil }
        if isPercentage {
            return (-0.0001...100.0001).contains(number) ? min(max(number / 100, 0), 1) : nil
        }
        return fraction(value: number, minimum: minimum, maximum: maximum)
    }

    /// A numeric slider value as a fraction of its range; with no usable range, a number in 0...1 is
    /// the fraction itself and one above 1 up to 100 is a percentage.
    static func fraction(value: Double, minimum: Double? = nil, maximum: Double? = nil) -> Double? {
        guard value.isFinite else { return nil }
        if let minimum, let maximum, minimum.isFinite, maximum.isFinite, minimum < maximum {
            let span = maximum - minimum
            guard value >= minimum - span * 1e-6, value <= maximum + span * 1e-6 else { return nil }
            return min(max((value - minimum) / span, 0), 1)
        }
        if (0...1).contains(value) { return value }
        if value > 1, value <= 100 { return value / 100 }
        return nil
    }
}
