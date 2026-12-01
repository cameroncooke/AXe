import ArgumentParser
import FBControlCore
import FBSimulatorControl
import Foundation

/// One finger's path: where it is at each moment after it touches down.
struct SplitViewStroke: Sendable {
    struct Sample: Sendable {
        let point: CGPoint
        /// Seconds after touch-down.
        let time: TimeInterval
    }

    let samples: [Sample]
    /// Whether the stroke is a gesture from the bottom edge of the screen. Without the hint iOS takes
    /// a touch that starts on the bottom edge as a touch on the app.
    let fromBottomEdge: Bool

    /// The path sampled about every 16 ms, each point with the wait before the next.
    var steps: [(point: CGPoint, delayAfter: TimeInterval)] {
        var points: [(CGPoint, TimeInterval)] = []
        for (current, next) in zip(samples, samples.dropFirst()) {
            let span = next.time - current.time
            let count = max(1, Int((span / 0.016).rounded(.up)))
            for index in 0..<count {
                let fraction = Double(index) / Double(count)
                points.append((CGPoint(x: current.point.x + (next.point.x - current.point.x) * fraction,
                                       y: current.point.y + (next.point.y - current.point.y) * fraction),
                               span / Double(count)))
            }
        }
        if let last = samples.last { points.append((last.point, 0)) }
        return points.map { (point: $0.0, delayAfter: $0.1) }
    }

    /// The home gesture carried to one side: up from the bottom edge to the middle, a rest there while
    /// the app shrinks under the finger, across to the side, and a rest before lifting. Measured on the
    /// iPhone Duo simulator (iOS 27.3): without the first rest the app goes home, and a slow stroke with
    /// no rests opens the app switcher.
    ///
    /// `startX` is where on the bottom edge the finger starts: the middle for an app that has the whole
    /// screen, or the middle of a half to carry that half's app across to the other side.
    static func snap(toLeft: Bool, in size: CGSize, startX: Double? = nil) -> SplitViewStroke {
        let start = startX ?? size.width / 2
        let middle = CGPoint(x: start, y: size.height * 0.54)
        let side = CGPoint(x: toLeft ? size.width * 0.03 : size.width * 0.97, y: size.height * 0.51)
        return SplitViewStroke(samples: [
            Sample(point: CGPoint(x: start, y: size.height - 1), time: 0),
            Sample(point: middle, time: 0.5),
            Sample(point: middle, time: 1.0),
            Sample(point: side, time: 1.65),
            Sample(point: side, time: 2.25),
        ], fromBottomEdge: true)
    }

    /// A quick swipe up from the bottom edge inside one half, which sends that half to the home screen.
    static func home(left: Bool, in size: CGSize) -> SplitViewStroke {
        let x = size.width * (left ? 0.25 : 0.75)
        return SplitViewStroke(samples: [
            Sample(point: CGPoint(x: x, y: size.height - 1), time: 0),
            Sample(point: CGPoint(x: x, y: size.height * 0.33), time: 0.35),
        ], fromBottomEdge: true)
    }

    /// The bar between the halves dragged to one edge of the screen, which gives the app on the other
    /// side the whole screen.
    static func bar(toLeft: Bool, in size: CGSize) -> SplitViewStroke {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let edge = CGPoint(x: toLeft ? 6 : size.width - 6, y: size.height / 2)
        return SplitViewStroke(samples: [
            Sample(point: middle, time: 0), Sample(point: middle, time: 0.3),
            Sample(point: edge, time: 1.1), Sample(point: edge, time: 1.4),
        ], fromBottomEdge: false)
    }

    /// `x,y@seconds` points separated by spaces, for trying a stroke by hand.
    static func parse(_ text: String, fromBottomEdge: Bool) throws -> SplitViewStroke {
        let samples = try text.split(separator: " ").map { part -> Sample in
            let fields = part.split(separator: "@")
            let point = fields.first?.split(separator: ",").compactMap { Double($0) } ?? []
            guard fields.count == 2, point.count == 2, let time = Double(fields[1]), time >= 0, time <= 30 else {
                throw ValidationError("Each stroke point is x,y@seconds, such as 475,668@0.")
            }
            return Sample(point: CGPoint(x: point[0], y: point[1]), time: time)
        }
        guard samples.count >= 2, samples.first?.time == 0,
              zip(samples, samples.dropFirst()).allSatisfy({ $0.time <= $1.time }) else {
            throw ValidationError("A stroke needs two or more points, the first at 0 seconds, in time order.")
        }
        return SplitViewStroke(samples: samples, fromBottomEdge: fromBottomEdge)
    }
}

/// What the split-view divider says about the screen. iOS calls two apps that go home and come back
/// together "pinned".
struct SplitViewState: Codable, Equatable, Sendable {
    /// False when one app, or the home screen, has the whole screen.
    let split: Bool
    let pinned: Bool
    /// The app in each half; nil where the half shows the home screen.
    let left: String?
    let right: String?

    static let none = SplitViewState(split: false, pinned: false, left: nil, right: nil)

    /// From the divider's value and the names of its actions, as read on the iPhone Duo and its
    /// simulator (iOS 27.3): value "Pinned" or "Not Pinned"; actions "Full Screen <app>" and
    /// "Dismiss <app>" for each app, the left one first, "Swap Positions", "Pin Apps" or "Unpin Apps",
    /// "Switch Left" and "Switch Right". With the home screen in one half the divider names one app and
    /// not its side, so the caller says where it is.
    init(value: String?, actions: [String], loneAppOnLeft: Bool) {
        let apps = actions.compactMap { $0.hasPrefix(Self.fullScreen) ? String($0.dropFirst(Self.fullScreen.count)) : nil }
        split = true
        pinned = value == "Pinned"
        left = apps.count > 1 || loneAppOnLeft ? apps.first : nil
        right = apps.count > 1 ? apps[1] : (loneAppOnLeft ? nil : apps.first)
    }

    private init(split: Bool, pinned: Bool, left: String?, right: String?) {
        self.split = split
        self.pinned = pinned
        self.left = left
        self.right = right
    }

    /// How many apps the divider's actions name.
    static func appCount(in actions: [String]) -> Int { actions.filter { $0.hasPrefix(fullScreen) }.count }

    static let fullScreen = "Full Screen "
    static let dismiss = "Dismiss "
    static let swap = "Swap Positions"
    static let pin = "Pin Apps"
    static let unpin = "Unpin Apps"
    static let homeScreen = "home screen"

    var textLines: [String] {
        guard split else { return ["No split view"] }
        return ["Split view: \(left ?? Self.homeScreen) | \(right ?? Self.homeScreen)" + (pinned ? " (pinned)" : "")]
    }
}

struct SplitView: PhysicalDeviceCommand {
    static let configuration = CommandConfiguration(
        commandName: "split-view",
        abstract: "Arrange two apps side by side on an iPhone Duo's inner screen.",
        discussion: """
        left and right snap the app on screen to that half; the other half shows the home screen, and the next app opened there joins it. With the screen split: swap exchanges the halves, full gives one app the whole screen again, home sends one half back to the home screen, and pin joins the two apps so that they leave and return together until unpin. status prints what is on screen.

        Examples:
          axe split-view left --udid <UDID>
          axe split-view swap --udid <UDID>
          axe split-view full right --udid <UDID>
          axe split-view status --udid <UDID>
        """)

    @Argument(help: "left, right, swap, full, home, pin, unpin or status.") var action: String
    @Argument(help: "full, home: which half, left or right.") var side: String?
    @Option(name: .customLong("udid"), help: "UDID of the iPhone Duo simulator or physical device.") var simulatorUDID: String
    @OptionGroup var deviceSet: SimulatorDeviceSetOptions
    @Option(name: .customLong("path"), help: ArgumentHelp("stroke: x,y@seconds points.", visibility: .hidden))
    var path: String?
    @Flag(name: .customLong("plain"), help: ArgumentHelp("stroke: no bottom-edge hint.", visibility: .hidden))
    var plain = false
    @Option(name: .customLong("perform"), help: ArgumentHelp("act: the divider action to perform, by name.", visibility: .hidden))
    var perform: String?

    func validate() throws {
        switch action {
        case "left", "right", "swap", "pin", "unpin", "status":
            guard side == nil else { throw ValidationError("\(action) takes no second argument.") }
        case "home", "full":
            guard side == "left" || side == "right" else { throw ValidationError("\(action) needs left or right.") }
        case "stroke":
            guard let path else { throw ValidationError("stroke needs --path.") }
            _ = try SplitViewStroke.parse(path, fromBottomEdge: !plain)
        case "act":
            guard perform?.isEmpty == false else { throw ValidationError("act needs --perform.") }
        default:
            throw ValidationError("The action must be left, right, swap, full, home, pin, unpin or status.")
        }
    }

    /// The stroke for an action that has no divider action: entering split view, and any typed stroke.
    func stroke(in size: CGSize) throws -> SplitViewStroke {
        switch action {
        case "left", "right": .snap(toLeft: action == "left", in: size)
        default: try .parse(path ?? "", fromBottomEdge: !plain)
        }
    }

    /// The stroke that does this command when one half shows the home screen. iOS lists the divider's
    /// actions then and ignores them (iPhone Duo simulator, iOS 27.3), but the same gestures a person
    /// uses still work. Nil when the divider action should be used.
    func loneAppStroke(in state: SplitViewState, size: CGSize) throws -> SplitViewStroke? {
        guard state.split, (state.left == nil) != (state.right == nil) else { return nil }
        let appOnLeft = state.left != nil
        switch action {
        case "swap":
            return .snap(toLeft: !appOnLeft, in: size, startX: size.width * (appOnLeft ? 0.25 : 0.75))
        case "full", "home":
            guard (side == "left") == appOnLeft else {
                throw CLIOutputFailure(code: "splitViewUnavailable", message: "The \(side ?? "") half shows the home screen.")
            }
            return action == "full" ? .bar(toLeft: !appOnLeft, in: size) : .home(left: appOnLeft, in: size)
        case "pin", "unpin":
            throw CLIOutputFailure(code: "splitViewUnavailable", message: "\(action) needs an app in each half.")
        default:
            return nil
        }
    }

    /// The divider action for this command in the given state, or nil when the screen is already as asked.
    func dividerAction(in state: SplitViewState) throws -> String? {
        func app() throws -> String {
            guard let app = side == "left" ? state.left : state.right else {
                throw CLIOutputFailure(code: "splitViewUnavailable",
                    message: "The \(side ?? "") half shows the home screen.")
            }
            return app
        }
        switch action {
        case "swap": return SplitViewState.swap
        case "pin": return state.pinned ? nil : SplitViewState.pin
        case "unpin": return state.pinned ? SplitViewState.unpin : nil
        case "full": return SplitViewState.fullScreen + (try app())
        case "home": return SplitViewState.dismiss + (try app())
        case "act": return perform
        default: return nil
        }
    }

    /// Whether the screen shows what the action asks for. The divider is gone while the halves move, so
    /// one read after an action can say "no split view" for a swap.
    func isDone(_ after: SplitViewState, from before: SplitViewState) -> Bool {
        switch action {
        case "left": after.split && after.left != nil
        case "right": after.split && after.right != nil
        case "swap": after.split && after.left == before.right && after.right == before.left
        case "pin": after.split && after.pinned
        case "unpin": after.split && !after.pinned
        case "full": !after.split
        case "home": !after.split || (side == "left" ? after.left == nil : after.right == nil)
        default: after != before
        }
    }

    func validateOnDevice(inBatch: Bool) throws {
        if inBatch { throw AutomationTarget.unsupportedOnDevice("split-view is not a batch step.") }
    }

    func runOnDevice(_ input: PhysicalDeviceInput) async throws -> SplitViewState {
        // One read of the divider takes two to three seconds on a device.
        try await run(confirmWithin: .seconds(12), state: { try await input.splitView(performing: nil) },
            perform: { _ = try await input.splitView(performing: $0) },
            send: { stroke in
                let display = try await input.display()
                let stroke = try stroke(CGSize(width: display.width, height: display.height))
                let steps = stroke.steps
                guard !steps.isEmpty else { return }
                var plan: [PhysicalTouchStep] = []
                for (index, step) in steps.enumerated() {
                    plan.append(PhysicalTouchStep(points: [step.point],
                        phase: index == 0 ? .down : (index == steps.count - 1 ? .up : .move),
                        edge: stroke.fromBottomEdge ? .bottom : .none, delayAfter: step.delayAfter))
                }
                try await input.perform(plan, on: display)
            })
    }

    func reportOnDevice(_ result: SplitViewState) throws {
        try DeviceState.emit(result, text: result.textLines)
    }

    func run() async throws {
        if try await runOnDeviceIfTargeted() { return }
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: AxeLogger())
        guard let observation = try await AccessibilityFetcher.measuredDuoObservation(for: simulator) else {
            throw CLIOutputFailure(code: "unsupportedTarget", message: "split-view needs an iPhone Duo.")
        }
        let after = try await run(confirmWithin: .seconds(4),
            state: { try await Self.divider(on: simulator, observation: observation) { state, _ in state } },
            perform: { name in
                let done = try await Self.divider(on: simulator, observation: observation) { _, element in
                    try element?.performCustomAction(named: name) ?? false
                }
                guard done else {
                    throw CLIOutputFailure(code: "splitViewActionFailed",
                        message: "The split-view divider did not perform \"\(name)\".")
                }
            },
            send: { stroke in
                try await send(try stroke(observation.displayContext.logicalSize), to: simulator, observation: observation)
            })
        try DeviceState.emit(after, text: after.textLines)
    }

    /// The command on either kind of target: read the divider, act, and read it again until it shows
    /// what was asked for.
    @MainActor
    private func run(confirmWithin budget: Duration, state: @MainActor () async throws -> SplitViewState,
                     perform: @MainActor (String) async throws -> Void,
                     send: @MainActor ((CGSize) throws -> SplitViewStroke) async throws -> Void) async throws -> SplitViewState {
        // A device now and then sends no tree for a read; the same read a moment later gets one.
        let before: SplitViewState
        do {
            before = try await state()
        } catch let failure as CLIOutputFailure where failure.code == "treeUnavailable" {
            before = try await state()
        }
        switch action {
        case "status":
            return before
        case "left", "right":
            guard !before.split else {
                throw CLIOutputFailure(code: "splitViewUnavailable",
                    message: "The screen is already split. Use swap, full or home.")
            }
            try await send { try stroke(in: $0) }
        case "stroke":
            try await send { try stroke(in: $0) }
            return try await state()
        default:
            guard before.split else {
                throw CLIOutputFailure(code: "splitViewUnavailable",
                    message: "The screen is not split. Start with axe split-view left or right.")
            }
            var lone: SplitViewStroke?
            var refusal: Error?
            try await send { size in
                // Decide from the screen's size; a state with an app in each half sends nothing.
                do { lone = try loneAppStroke(in: before, size: size) } catch { refusal = error }
                return lone ?? SplitViewStroke(samples: [], fromBottomEdge: false)
            }
            if let refusal { throw refusal }
            if lone == nil {
                guard let name = try dividerAction(in: before) else { return before }
                try await perform(name)
            }
        }
        let deadline = ContinuousClock.now + budget
        while true {
            // The divider cannot be read at every moment of a change; a failed read is tried again.
            if let after = try? await state(), isDone(after, from: before) { return after }
            guard ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: .milliseconds(150))
        }
        if action == "left" || action == "right" {
            throw CLIOutputFailure(code: "splitViewNotEntered",
                message: "The app did not snap to the \(action) half. The screen must show one app, in landscape.")
        }
        throw CLIOutputFailure(code: "splitViewUnconfirmed",
            message: "The screen did not show the result of \(action) in time. Run axe split-view status.")
    }

    /// Reads the divider on the line between the halves and hands it to `body` while it can still be
    /// acted on. With no split view the state is `.none` and there is no element.
    @MainActor
    private static func divider<T: Sendable>(on simulator: FBSimulator, observation: FBSimulatorHIDSessionObservation,
        _ body: @MainActor (SplitViewState, FBAccessibilityElement?) throws -> T) async throws -> T {
        let size = observation.displayContext.logicalSize
        // The middle of the line is the divider's grabber, a separate element.
        let point = CGPoint(x: size.width / 2, y: size.height / 4)
        let element: FBAccessibilityElement
        do {
            element = try await simulator.accessibilityElement(atLogicalPoint: point, observation: observation, bootstrap: false)
        } catch {
            try Task.checkCancellation()
            return try body(.none, nil)
        }
        defer { element.close() }
        let response = try element.serialize(with: FBAccessibilityRequestOptions(nestedFormat: true,
            keys: AccessibilityFetcher.accessibilityRequestKeys))
        guard let found = (response.elements as? [[String: Any]])?.first ?? (response.elements as? [String: Any]),
              found["AXUniqueId"] as? String == FBAXSplitView.handleIdentifier else {
            return try body(.none, nil)
        }
        // The serialized element can carry the action names of an earlier read; ask for them again.
        let actions = try element.customActionNames()
        var loneAppOnLeft = true
        if SplitViewState.appCount(in: actions) == 1 {
            loneAppOnLeft = try await Self.appIsOnLeft(of: simulator, width: size.width)
        }
        return try body(SplitViewState(value: found["AXValue"] as? String, actions: actions,
                                       loneAppOnLeft: loneAppOnLeft), element)
    }

    /// With the home screen in one half, which half the app is in: where most of its elements are.
    @MainActor
    private static func appIsOnLeft(of simulator: FBSimulator, width: Double) async throws -> Bool {
        let json = try await AccessibilityFetcher.fetchAccessibilityInfoJSONData(for: simulator.udid, logger: AxeLogger())
        let roots = try JSONDecoder().decode([AccessibilityElement].self, from: json)
        var left = 0, right = 0
        func count(_ element: AccessibilityElement) {
            if let frame = element.frame, frame.width > 0, frame.width < width / 2 + 1 {
                if frame.x + frame.width / 2 < width / 2 { left += 1 } else { right += 1 }
            }
            (element.children ?? []).forEach(count)
        }
        (roots.first?.children ?? []).forEach(count)
        return left >= right
    }

    @MainActor
    private func send(_ stroke: SplitViewStroke, to simulator: FBSimulator,
                      observation: FBSimulatorHIDSessionObservation) async throws {
        guard !stroke.samples.isEmpty else { return }
        let context = observation.displayContext
        let lease = try HIDInputLease.acquire(simulatorUDID: simulator.udid)
        defer { withExtendedLifetime(lease) {} }
        let hid = try await FBSimulatorHID.ready(for: simulator, displayContext: context,
            nativeEdge: stroke.fromBottomEdge ? FBSimulatorHIDLogicalEdge.bottom.nativeEdge(for: context.rotation) : .none)
        defer { hid.disconnect() }
        let steps = stroke.steps
        do {
            for (index, step) in steps.enumerated() {
                try await FBSimulatorHIDEvent.touch(direction: index == steps.count - 1 ? .up : .down,
                    x: Double(step.point.x), y: Double(step.point.y)).sendAsync(on: hid)
                if step.delayAfter > 0 { try await Task.sleep(for: .seconds(step.delayAfter)) }
            }
        } catch {
            // Lift the finger if the stroke stopped part way.
            if let last = steps.last {
                try? await FBSimulatorHIDEvent.touch(direction: .up, x: Double(last.point.x), y: Double(last.point.y)).sendAsync(on: hid)
            }
            throw error
        }
        try await hid.waitBeforeDisconnect()
    }
}
