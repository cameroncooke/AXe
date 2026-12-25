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

    /// A split with these apps, not pinned.
    init(left: String?, right: String?) { self.init(split: true, pinned: false, left: left, right: right) }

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

/// An app's window on an iPad, as `describe-ui` gives it: the application's name and its frame on screen.
struct PadWindow: Equatable, Sendable {
    let name: String
    let frame: CGRect

    static let controlsPrefix = "window-controls:"
    static let minimiseIdentifier = "Minimize-button"

    /// Where the window's controls can be: 41 points in from its corner, and 32 down, or 54 where the
    /// window is under the status bar. Measured on the iPad simulator (iPadOS 27.3).
    var controlPoints: [CGPoint] {
        [CGPoint(x: frame.minX + 41, y: frame.minY + 54), CGPoint(x: frame.minX + 41, y: frame.minY + 32)]
    }

    /// Where to tap a tiled window that has slid aside for the home screen, which leaves a strip of it
    /// at the screen's edge and its controls off screen: the middle of the strip. A tap there brings
    /// the window back to its half, as a person would (iPad simulator, iPadOS 27.3: a card from x -261
    /// to 42 came back as a window 405 points wide). Nil for a window that is on screen.
    func slidAsidePoint(on screen: CGSize) -> CGPoint? {
        guard frame.minX < -1 || frame.maxX > screen.width + 1 else { return nil }
        let strip = frame.intersection(CGRect(origin: .zero, size: screen))
        guard !strip.isNull, strip.width >= 4, strip.height >= 4 else { return nil }
        return CGPoint(x: strip.midX, y: strip.midY)
    }

    /// The frame of an element found at `point`, in the interface's coordinates. SpringBoard, which
    /// draws the window controls and menus, reports frames in the panel's own portrait orientation, so on
    /// a quarter-turned screen a frame that does not hold the point it was found at is turned.
    static func interfaceFrame(_ frame: CGRect, holding point: CGPoint, quarterTurns: Int, screen: CGSize) -> CGRect {
        guard quarterTurns == 1 || quarterTurns == 3, !frame.contains(point) else { return frame }
        let turned = quarterTurns == 1
            ? CGRect(x: screen.width - frame.maxY, y: frame.minX, width: frame.height, height: frame.width)
            : CGRect(x: frame.minY, y: screen.height - frame.maxX, width: frame.height, height: frame.width)
        return turned.contains(point) ? turned : frame
    }

    /// The windows a tree names: each application, at its frame. When a tiled window has slid aside for
    /// the home screen, the tree is the home screen's, and the window is the card SpringBoard draws for
    /// it (`card:<bundle>:sceneID:...`, labelled with the app's name), which reaches past the side of the
    /// screen. SpringBoard keeps cards for minimised windows too, at their old places inside the screen;
    /// those are not on screen and are left out.
    static func windows(in roots: [AccessibilityElement], screen: CGSize) -> [PadWindow] {
        var found: [PadWindow] = []
        func cards(in element: AccessibilityElement) -> [PadWindow] {
            var held: [PadWindow] = []
            if FBAXSplitView.isCard(element.AXUniqueId), let name = element.AXLabel,
               let frame = element.frame, frame.width > 0, frame.height > 0 {
                held.append(PadWindow(name: name, frame: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)))
            }
            for child in element.children ?? [] { held += cards(in: child) }
            return held
        }
        for root in roots {
            let held = cards(in: root)
            if !held.isEmpty {
                found += held.filter { card in
                    (card.frame.minX < -1 || card.frame.maxX > screen.width + 1) && !found.contains { $0.name == card.name }
                }
            } else if root.type == "Application", let name = root.AXLabel, !name.trimmingCharacters(in: .whitespaces).isEmpty,
                      let frame = root.frame, frame.width > 0, frame.height > 0 {
                found.append(PadWindow(name: name, frame: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)))
            }
        }
        return found
    }

    /// A window tiled to a side makes a split view: it touches that side edge, is narrower than three
    /// quarters of the screen and most of its height. The other half is named for the window tiled
    /// there, or for a window that fills the screen behind, or is the home screen. `windows` come
    /// frontmost first. A window that fills the screen, or floats, is not a split view.
    static func state(of windows: [PadWindow], screen: CGSize) -> SplitViewState {
        func tiled(_ window: PadWindow) -> Bool {
            window.frame.width < screen.width * 0.75 && window.frame.height > screen.height * 0.6
        }
        let left = windows.first { tiled($0) && $0.frame.minX < 1 }
        let right = windows.first { tiled($0) && $0.frame.maxX > screen.width - 1 }
        guard left != nil || right != nil else { return .none }
        let behind = windows.first { $0.frame.width >= screen.width * 0.75 }
        return SplitViewState(left: (left ?? behind)?.name, right: (right ?? behind)?.name)
    }
}

struct SplitView: PhysicalDeviceCommand {
    static let configuration = CommandConfiguration(
        commandName: "split-view",
        abstract: "Arrange two apps side by side on an iPhone Duo's inner screen or an iPad.",
        discussion: """
        left and right snap the app on screen to that half; the other half shows the home screen, and the next app opened there joins it. With the screen split: swap exchanges the halves, full gives one app the whole screen again, home sends one half back to the home screen, and pin joins the two apps so that they leave and return together until unpin. status prints what is on screen.

        On an iPad simulator the same actions tile app windows: left, right, swap, full and status. home, pin and unpin are for the iPhone Duo.

        Examples:
          axe split-view left --udid <UDID>
          axe split-view swap --udid <UDID>
          axe split-view full right --udid <UDID>
          axe split-view status --udid <UDID>
        """)

    @Argument(help: "left, right, swap, full, home, pin, unpin or status.") var action: String
    @Argument(help: "full, home: which half, left or right.") var side: String?
    @Option(name: .customLong("udid"), help: "UDID of the iPhone Duo or iPad simulator, or of a physical iPhone Duo.") var simulatorUDID: String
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
        // An iPad arranges windows through their menus, which has been built and measured on the
        // simulator only. The iPhone Duo's gestures and divider actions would do something else there.
        if input.model?.contains("iPad") == true {
            throw AutomationTarget.unsupportedOnDevice("split-view on a physical iPad is not supported yet. It works on the iPad simulator.")
        }
        // One read of the divider takes two to three seconds on a device.
        return try await run(confirmWithin: .seconds(12), state: { try await input.splitView(performing: nil) },
            perform: { _ = try await input.splitView(performing: $0) },
            send: { stroke in
                let display = try await input.display()
                let stroke = try stroke(CGSize(width: display.width, height: display.height))
                let steps = stroke.steps
                guard !steps.isEmpty else { return }
                let events = steps.enumerated().flatMap { index, step -> [FBSimulatorHIDEvent] in
                    [.contact([step.point], index == steps.count - 1 ? .up : .down)]
                        + (step.delayAfter > 0 ? [.delay(step.delayAfter)] : [])
                }
                try await input.send(.composite(events), on: display, edge: stroke.fromBottomEdge ? .bottom : nil)
            })
    }

    func reportOnDevice(_ result: SplitViewState) throws {
        try DeviceState.emit(result, text: result.textLines)
    }

    func run() async throws {
        if try await runOnDeviceIfTargeted() { return }
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: AxeLogger())
        if simulator.device.deviceType?.identifier.contains("iPad") == true {
            let after = try await runOnPad(simulator)
            try DeviceState.emit(after, text: after.textLines)
            return
        }
        guard let observation = try await AccessibilityFetcher.measuredDuoObservation(for: simulator) else {
            throw CLIOutputFailure(code: "unsupportedTarget", message: "split-view needs an iPhone Duo or an iPad.")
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
                try await stroke(observation.displayContext.logicalSize).send(to: simulator, observation: observation)
            })
        try DeviceState.emit(after, text: after.textLines)
    }

    /// The command on either kind of target: read the divider, act, and read it again until it shows
    /// what was asked for.
    @MainActor
    func run(confirmWithin budget: Duration, state: @MainActor () async throws -> SplitViewState,
                     perform: @MainActor (String) async throws -> Void,
                     send: @MainActor ((CGSize) throws -> SplitViewStroke) async throws -> Void) async throws -> SplitViewState {
        // A device now and then sends no tree for a read; the same read a moment later gets one.
        var before: SplitViewState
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
            // A read can miss the divider just after a change (see below), so before refusing, read
            // again for a second: on a device, where a read takes two to three seconds, that is one read.
            let grace = ContinuousClock.now + .seconds(1)
            while !before.split, ContinuousClock.now < grace {
                try await Task.sleep(for: .milliseconds(150))
                if let again = try? await state() { before = again }
            }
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

    // MARK: - iPad

    /// An iPad has no divider actions: its apps are windows, and each window's controls open a menu
    /// that tiles it. `left` and `right` tile the frontmost window, `swap` asks the right window for
    /// "Left and Right", which puts it on the left and the other on the right, and `full` asks for
    /// "Fill" and minimises the other window, which would otherwise stay in front.
    @MainActor
    private func runOnPad(_ simulator: FBSimulator) async throws -> SplitViewState {
        let discovery = try await ActivePanelReader.discoverWithMetadata(for: simulator)
        let panel = discovery.readback.snapshot.activePanel.identity
        let observation = try await FBSimulatorNativeContextReader(simulator: simulator, screenID: panel.displayID,
            screenUniqueID: panel.uniqueID).observation()
        let screen = observation.displayContext.logicalSize
        func windows() async throws -> [PadWindow] {
            let json = try await AccessibilityFetcher.fetchAccessibilityInfoJSONData(for: simulator.udid, logger: AxeLogger())
            return PadWindow.windows(in: try JSONDecoder().decode([AccessibilityElement].self, from: json), screen: screen)
        }
        func state() async throws -> SplitViewState { PadWindow.state(of: try await windows(), screen: screen) }
        // Turned to landscape, the default display takes a point in the panel's own portrait coordinates;
        // the measured display takes the interface's.
        let rotation = observation.displayContext.rotation
        let turned = rotation == .rot90 || rotation == .rot270
        func label(at point: CGPoint) async -> (identifier: String?, label: String?, frame: CGRect)? {
            let lookup = turned
                ? try? await simulator.accessibilityElement(atLogicalPoint: point, observation: observation, bootstrap: false)
                : try? await simulator.accessibilityElement(at: point, bootstrap: false)
            guard let element = lookup else { return nil }
            defer { element.close() }
            guard let response = try? element.serialize(with: FBAccessibilityRequestOptions(nestedFormat: true,
                      keys: AccessibilityFetcher.accessibilityRequestKeys)),
                  let found = (response.elements as? [[String: Any]])?.first ?? (response.elements as? [String: Any]) else {
                return nil
            }
            let frame = PadWindow.interfaceFrame(NSRectFromString(found["AXFrame"] as? String ?? ""), holding: point,
                                                 quarterTurns: rotation == .rot90 ? 1 : rotation == .rot270 ? 3 : 0, screen: screen)
            return (found["AXUniqueId"] as? String, found["AXLabel"] as? String, frame)
        }
        func touch(_ samples: [SplitViewStroke.Sample]) async throws {
            try await SplitViewStroke(samples: samples, fromBottomEdge: false).send(to: simulator, observation: observation)
        }
        /// Where the window's controls are. A window that fills the screen hides them; pulling its
        /// corner in shows them.
        func controls(of window: PadWindow, pullingCorner: Bool) async throws -> CGPoint {
            var window = window
            for attempt in 0..<2 {
                for point in window.controlPoints {
                    if await label(at: point)?.identifier?.hasPrefix(PadWindow.controlsPrefix) == true { return point }
                }
                guard pullingCorner, attempt == 0 else { break }
                let corner = CGPoint(x: window.frame.maxX - 11, y: window.frame.maxY - 13)
                let inner = CGPoint(x: corner.x - 140, y: corner.y - 140)
                try await touch([.init(point: corner, time: 0), .init(point: corner, time: 0.2),
                                 .init(point: inner, time: 0.8), .init(point: inner, time: 1.0)])
                try await Task.sleep(for: .milliseconds(700))
                guard let resized = try await windows().first(where: { $0.name == window.name }) else { break }
                window = resized
            }
            throw CLIOutputFailure(code: "splitViewActionFailed",
                message: "\(window.name)'s window controls were not found. Another window may cover them.")
        }
        /// The window, brought back to its half first if it has slid aside for the home screen.
        func onScreen(_ window: PadWindow) async throws -> PadWindow {
            guard let point = window.slidAsidePoint(on: screen) else { return window }
            try await touch([.init(point: point, time: 0), .init(point: point, time: 0.06)])
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                try await Task.sleep(for: .milliseconds(300))
                if let back = try await windows().first(where: { $0.name == window.name }),
                   back.slidAsidePoint(on: screen) == nil { return back }
            } while ContinuousClock.now < deadline
            throw CLIOutputFailure(code: "splitViewActionFailed",
                message: "\(window.name)'s window, set aside for the home screen, did not come back.")
        }
        /// Taps the window's controls, which then show Close, Minimise and Zoom, and taps Minimise.
        func minimise(_ window: PadWindow) async throws {
            let controls = try await controls(of: window, pullingCorner: false)
            try await touch([.init(point: controls, time: 0), .init(point: controls, time: 0.06)])
            try await Task.sleep(for: .milliseconds(600))
            for column in stride(from: -24.0, through: 96.0, by: 10.0) {
                guard let found = await label(at: CGPoint(x: controls.x + column, y: controls.y)),
                      found.identifier == PadWindow.minimiseIdentifier, found.frame.width > 0 else { continue }
                let centre = CGPoint(x: found.frame.midX, y: found.frame.midY)
                try await touch([.init(point: centre, time: 0), .init(point: centre, time: 0.06)])
                return
            }
            throw CLIOutputFailure(code: "splitViewActionFailed", message: "\(window.name)'s window has no Minimise button.")
        }
        /// Opens the window's menu and chooses `item`.
        func choose(_ item: String, for window: PadWindow) async throws {
            let controls = try await controls(of: window, pullingCorner: true)
            try await touch([.init(point: controls, time: 0), .init(point: controls, time: 1.0)])
            try await Task.sleep(for: .milliseconds(700))
            // The menu opens under the controls: two rows of four icons. Each is found by its name.
            for row in stride(from: 70.0, through: 190.0, by: 24.0) {
                for column in stride(from: -16.0, through: 190.0, by: 24.0) {
                    let point = CGPoint(x: controls.x + column, y: controls.y + row)
                    guard let found = await label(at: point), found.label == item, found.frame.width > 0 else { continue }
                    let centre = CGPoint(x: found.frame.midX, y: found.frame.midY)
                    try await touch([.init(point: centre, time: 0), .init(point: centre, time: 0.06)])
                    return
                }
            }
            // Close the menu again before failing: a tap on the controls it came from.
            try? await touch([.init(point: controls, time: 0), .init(point: controls, time: 0.06)])
            throw CLIOutputFailure(code: "splitViewActionFailed", message: "The window menu has no \"\(item)\".")
        }

        let before = try await windows()
        let was = PadWindow.state(of: before, screen: screen)
        switch action {
        case "status":
            return was
        case "left", "right":
            // With several windows on screen the tree does not say which one a person would call the
            // front one, so the command asks for the same start as on the iPhone Duo: one app.
            guard before.count == 1, let frontmost = before.first else {
                throw CLIOutputFailure(code: "splitViewUnavailable", message: before.isEmpty
                    ? "No app window is on screen."
                    : "\(action) needs one app window on screen; there are \(before.count). Use swap or full.")
            }
            try await choose(action == "left" ? "Left" : "Right", for: frontmost)
        case "swap":
            guard was.split, was.left != nil, let right = before.first(where: { $0.name == was.right }) else {
                throw CLIOutputFailure(code: "splitViewUnavailable", message: "swap needs two windows side by side.")
            }
            try await choose("Left and Right", for: right)
        case "full":
            guard was.split, let name = side == "left" ? was.left : was.right,
                  let window = before.first(where: { $0.name == name }) else {
                throw CLIOutputFailure(code: "splitViewUnavailable", message: "The \(side ?? "") half has no app window.")
            }
            try await choose("Fill", for: try await onScreen(window))
            // The other window stays where it was, in front of the one that now fills the screen.
            // Where the filled window came to the front the other is covered, and there is nothing to do.
            try await Task.sleep(for: .milliseconds(900))
            if let other = try await windows().first(where: { $0.name != name && $0.name == (side == "left" ? was.right : was.left) }) {
                try? await minimise(other)
            }
        default:
            throw CLIOutputFailure(code: "splitViewUnavailable",
                message: "\(action) is not available on an iPad. Use left, right, swap, full or status.")
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            if let after = try? await state(), isDone(after, from: was) { return after }
            guard ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: .milliseconds(200))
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
        let point = FBAXSplitView.handlePoint(in: size)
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

}

extension SplitViewStroke {
    /// Sends the stroke to a simulator on a connection of its own, opened for the bottom edge when the
    /// stroke starts there, so every touch on it carries that edge. An edge preset on the connection
    /// ordinary input uses marks each touch with its edge instead (`FBSimulatorHIDEvent.edgeTouch`).
    @MainActor
    func send(to simulator: FBSimulator, observation: FBSimulatorHIDSessionObservation) async throws {
        guard !samples.isEmpty else { return }
        let context = observation.displayContext
        let lease = try HIDInputLease.acquire(simulatorUDID: simulator.udid)
        defer { withExtendedLifetime(lease) {} }
        let hid = try await FBSimulatorHID.ready(for: simulator, displayContext: context,
            nativeEdge: fromBottomEdge ? FBSimulatorHIDLogicalEdge.bottom.nativeEdge(for: context.rotation) : .none)
        defer { hid.disconnect() }
        let steps = steps
        do {
            for (index, step) in steps.enumerated() {
                try await FBSimulatorHIDEvent.touch(direction: index == steps.count - 1 ? .up : .down,
                    x: Double(step.point.x), y: Double(step.point.y)).sendAsync(on: hid)
                if step.delayAfter > 0 { try await Task.sleep(for: .seconds(step.delayAfter)) }
            }
        } catch {
            // Lift the finger if the stroke stopped part way. The lift goes out from a task of its own:
            // a cancelled task sends nothing, and cancellation is one way a stroke stops.
            if let last = steps.last {
                let lift = FBSimulatorHIDEvent.touch(direction: .up, x: Double(last.point.x), y: Double(last.point.y))
                await Task { @MainActor in try? await lift.sendAsync(on: hid) }.value
            }
            throw error
        }
        try await hid.waitBeforeDisconnect()
    }

    /// The observation a stroke needs: the active screen, measured. Nil where the simulator has no
    /// measured screen, as on runtimes before the DTUHID touch service.
    @MainActor
    static func observation(of simulator: FBSimulator) async -> FBSimulatorHIDSessionObservation? {
        if let duo = try? await AccessibilityFetcher.measuredDuoObservation(for: simulator) { return duo }
        guard let discovery = try? await ActivePanelReader.discoverWithMetadata(for: simulator) else { return nil }
        let panel = discovery.readback.snapshot.activePanel.identity
        return try? await FBSimulatorNativeContextReader(simulator: simulator, screenID: panel.displayID,
            screenUniqueID: panel.uniqueID).observation()
    }
}
