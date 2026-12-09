import Foundation
import Testing

/// The Duo's seven positions as layouts. Each case places the Duo once and opens the Controls page once,
/// then runs every layout check of that position on that one page in turn: plain, selected and agent
/// input on the button, the pad, the list, the page and the canvas, each judged by the app's own record
/// against a read taken just before it. Outer positions come first, then inner, so the hinge moves once.
@Suite("Playground Duo Layouts", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoLayoutTests {
    @Test("Every input lands where intended at one Duo position", arguments: DuoPosition.allCases)
    func position(_ position: DuoPosition) async throws {
        try await withDuoPlaygroundScreen(pose: position.pose, rotation: position.rotation) {
            let page = try await DuoLayoutPage(position: position)
            try await page.runPositionChecks()
            // The scroll presets are laid out on the whole screen, so they need a page that is one list.
            if position == .outer90 {
                try await page.step("default scroll preset on the long list") { try await defaultScrollPreset() }
            }
            if DuoLayoutPage.corePositions.contains(position) {
                try await page.step("explicit-size scroll preset on the long list") { try await explicitSizeScrollPreset() }
            }
        }
    }
}

/// Split view as layouts: the inner screen in landscape at 90 and 270 degrees, the Controls page in one
/// half and Settings in the other. Each case runs the plain and selected coordinate input, one pair gesture
/// and the agent checks on the page, judged by the page's screen copy of each contact and of its geometry,
/// so each point proves where it landed in that half. Every case ends with the Playground on the whole screen
/// and Settings closed. A suite of its own: with the seven positions one suite would near the matrix's 900 s
/// limit for a suite.
@Suite("Playground Duo Split Layouts", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoSplitLayoutTests {
    @Test("Every input lands where intended in one half of the split inner screen", arguments: DuoSplitLayout.allCases)
    func split(_ layout: DuoSplitLayout) async throws {
        try await withDuoPlaygroundScreen(pose: layout.position.pose, rotation: layout.position.rotation) {
            let app = try await DuoLayoutPage.openControls()
            let split = try SplitViewSession()
            try await split.leaveSplitView()
            let entered = try await split.splitView([layout.side])
            try #require(layout.side == "left" ? entered.left == SplitViewSession.playground : entered.right == SplitViewSession.playground)
            var failure: (any Error)?
            do {
                try await split.launch("com.apple.Preferences")
                let roots = try await split.bothApplications()
                try #require(Set(roots.compactMap(\.label)) == [SplitViewSession.playground, SplitViewSession.settings])
                let page = try DuoLayoutPage(app: app, position: layout.position, screenCoordinates: true, name: layout.rawValue)
                try await page.runSplitChecks(side: layout.side)
            } catch { failure = error }
            let after = try await split.splitView(["full", layout.side])
            try #require(!after.split)
            _ = try await CommandRunner.run("xcrun simctl terminate \(app.app.udid) com.apple.Preferences", allowFailure: true, timeout: 30)
            if let failure { throw failure }
        }
    }
}

enum DuoSplitLayout: String, CaseIterable {
    case inner90Left, inner90Right, inner270Left, inner270Right
    var position: DuoPosition { rawValue.hasPrefix("inner90") ? .inner90 : .inner270 }
    var side: String { rawValue.hasSuffix("Left") ? "left" : "right" }
}

/// The two-contact gesture points. Other suites use this type as well.
struct PlaygroundPairPoint { let x: Double; let y: Double }

private enum DuoLayoutPadAction: String, CaseIterable { case tap = "padTap", hold = "longPress", doubleTap }
private enum DuoLayoutPairAction: String, CaseIterable { case pinch, rotate, twoFingerTap = "two-finger-tap", twoFingerHold = "two-finger-hold" }

/// One Controls page at one measured Duo position, and the checks that run on it.
struct DuoLayoutPage {
    /// The former Duo core screens: outer portrait and inner landscape.
    static let corePositions: Set<DuoPosition> = [.outer0, .inner90]
    static let interiorSliderPositions: Set<DuoPosition> = [.inner90, .inner180]
    static let pagePositions: Set<DuoPosition> = [.outer90, .outer270]
    static let canvasPositions: Set<DuoPosition> = [.outer0, .inner90]

    let app: PlaygroundControlsSession
    let position: DuoPosition
    let documents: DuoLayoutDocuments
    /// The layout's name in the log.
    let name: String

    /// The whole screen: the window starts at the screen's origin, so the page's own window points are checked.
    init(position: DuoPosition) async throws {
        let app = try await Self.openControls()
        try self.init(app: app, position: position, screenCoordinates: false, name: position.rawValue)
    }

    /// The first `simctl launch` after the matrix's fresh boot sometimes returns no process ("did not return a
    /// process handle nor launch error"; both baseline runs of PlaygroundDuoCoreTests and one split run on
    /// 5 Dec). No app started and no input was sent, so the launch is made once more.
    static func openControls() async throws -> PlaygroundControlsSession {
        do {
            return try await PlaygroundControlsSession()
        } catch where String(describing: error).contains("did not return a process handle") {
            print("Duo layout: the Playground launch returned no process; launching it once more. \(error)")
            return try await PlaygroundControlsSession()
        }
    }

    init(app: PlaygroundControlsSession, position: DuoPosition, screenCoordinates: Bool, name: String) throws {
        self.app = app
        self.position = position
        self.name = name
        documents = try DuoLayoutDocuments(reader: app.documents, screenCoordinates: screenCoordinates)
    }

    func step(_ check: String, _ body: () async throws -> Void) async throws {
        let started = ProcessInfo.processInfo.systemUptime
        do {
            try await body()
        } catch {
            let seconds = String(format: "%.1f", ProcessInfo.processInfo.systemUptime - started)
            print("Duo layout \(name): \(check) FAILED after \(seconds) s: \(error)")
            try? app.preserveState("failed-" + name + "-" + check.replacingOccurrences(of: " ", with: "-"))
            throw error
        }
        let seconds = String(format: "%.1f", ProcessInfo.processInfo.systemUptime - started)
        print("Duo layout \(name): \(check) passed in \(seconds) s")
    }

    func runPositionChecks() async throws {
        var measured: DuoContext?
        try await step("agent capture names the Playground") { measured = try await agentCapture().context }
        let context = try #require(measured)
        if Self.interiorSliderPositions.contains(position) {
            try await step("selected slider to an interior value") { try await interiorSlider(context: context) }
            try await reset()
        }
        if Self.corePositions.contains(position) {
            try await step("plain slider by id") { try await plainSlider() }
            try await step("find a button and tap it by id") { try await findAndTap() }
        }
        try await step("raw coordinate tap") { try await rawTap() }
        for action in DuoLayoutPadAction.allCases {
            try await step("selected pad \(action.rawValue)") { try await selectedPadAction(action) }
        }
        for verb in ["swipe", "drag"] {
            for selected in [false, true] {
                try await step("\(selected ? "selected" : "plain") \(verb)") { try await motion(verb, selected: selected) }
            }
        }
        for action in DuoLayoutPairAction.allCases {
            try await step("selected \(action.rawValue)") { try await pair(action) }
        }
        try await step("agent tap by ref") { try await agentTap() }
        try await step("agent hold by ref") { try await agentHold() }
        try await step("agent pinch by ref") { try await agentPinch() }
        if Self.corePositions.contains(position) {
            try await step("switch by id both ways") { try await switchBothWays() }
            try await step("keys and modifiers in the text field") { try await editTextWithKeys() }
        }
        try await reset()
        try await step("agent type --focus by ref") { try await agentFocusAndType() }
        try await reset()
        try await step("nested list both ways") { try await nestedList() }
        try await step("agent drag by ref on the list") { try await agentDrag() }
        try await reset()
        if Self.pagePositions.contains(position) {
            try await step("page scroll") { try await pageScroll() }
            try await reset()
        }
        try await step("agent swipe by ref on the page") { try await agentSwipe() }
        if Self.canvasPositions.contains(position) {
            try await step("canvas in four directions") { try await fourWayCanvas() }
        }
        try documents.read().requireClear()
    }

    /// The checks of one half of split view. `documents` reads the page's screen copies here.
    func runSplitChecks(side: String) async throws {
        var measured: DuoContext?
        try await step("agent capture names the Playground") { measured = try await agentCapture().context }
        let context = try #require(measured)
        // Both apps' tree roots span the screen; the bar between the halves is at the landscape screen's middle.
        let middle = context.logicalWidth / 2
        let half = side == "left" ? (from: 0.0, to: middle) : (from: middle, to: context.logicalWidth)
        // A contact makes the page publish its geometry with the window in its final place.
        try await showSection("feature.showPad")
        try await step("the page's screen geometry is where the tree shows it, in its half") {
            let record = try documents.read()
            for identifier in ["feature.tap", "feature.pad"] {
                let recorded = try #require(record.geometry[identifier])
                let tree = try await app.frame(identifier)
                try #require(abs(recorded.x - tree.x) <= 1 && abs(recorded.y - tree.y) <= 1
                    && abs(recorded.width - tree.width) <= 1 && abs(recorded.height - tree.height) <= 1,
                    "\(identifier): recorded \(recorded), tree \(tree)")
                try #require(recorded.x >= half.from && recorded.x + recorded.width <= half.to,
                    "\(identifier) at \(recorded) is not in the \(side) half \(half)")
            }
        }
        try await step("raw coordinate tap") {
            try await rawTap()
            // The page's own window point is offset from the screen point by the window's place: nothing in the
            // left half, the bar and more in the right half, and the same offset as the page's own geometry.
            let window = try app.documents.read(), screen = try documents.read()
            let windowEnd = try #require(window.windowTouchTrace.last), screenEnd = try #require(screen.windowTouchTrace.last)
            try #require(windowEnd.contactID == screenEnd.contactID)
            let offset = screenEnd.x - windowEnd.x
            let windowTap = try #require(window.geometry["feature.tap"]), screenTap = try #require(screen.geometry["feature.tap"])
            try #require(abs(offset - (screenTap.x - windowTap.x)) <= 0.5 && abs(screenEnd.y - windowEnd.y) <= 0.5)
            try #require(side == "left" ? abs(offset) <= 0.5 : offset >= middle - 0.5,
                "window \(windowEnd.x),\(windowEnd.y), screen \(screenEnd.x),\(screenEnd.y), middle \(middle)")
        }
        try await step("selected pad padTap") { try await selectedPadAction(.tap) }
        for verb in ["swipe", "drag"] {
            for selected in [false, true] {
                try await step("\(selected ? "selected" : "plain") \(verb)") { try await motion(verb, selected: selected) }
            }
        }
        try await step("selected pinch") { try await pair(.pinch) }
        try await step("agent tap by ref") { try await agentTap() }
        try await step("agent hold by ref") { try await agentHold() }
        try await step("agent pinch by ref") { try await agentPinch() }
        try await reset()
        try await step("agent type --focus by ref") { try await agentFocusAndType() }
        try await reset()
        try await step("agent drag by ref on the list") { try await agentDrag() }
        try await reset()
        try await step("agent swipe by ref on the page") { try await agentSwipe() }
        try documents.read().requireClear()
    }
}

// MARK: - Page state

extension DuoLayoutPage {
    /// A toolbar button by id; waits for its own contact to end so the next `before` read includes it.
    func showSection(_ identifier: String) async throws {
        let before = try documents.read()
        _ = try await app.app.run(["tap", "--id", identifier, "--element-type", "Button"])
        _ = try await documents.waitFor("\(identifier) contact released") {
            $0.count("windowTouchEnded") == before.count("windowTouchEnded") + 1 && $0.activeWindowTouches == 0
        }
    }

    /// The page's own Reset: values, offsets and counters back to their launch state, contacts kept.
    func reset() async throws {
        let before = try documents.read()
        _ = try await app.app.run(["tap", "--id", "feature.reset", "--element-type", "Button"])
        let after = try await documents.waitFor("controls reset and released") {
            $0.count("windowTouchEnded") == before.count("windowTouchEnded") + 1 && $0.activeWindowTouches == 0
                && $0.pageOffsetY == 0 && $0.listOffsetY == 0 && $0.canvasOffsetX == 0 && $0.canvasOffsetY == 0
                && abs($0.slider - 50) < 0.001 && !$0.switchOn && $0.text.isEmpty && !$0.textFocused
                && $0.pinchScale == 1 && $0.rotationRadians == 0 && $0.panX == 0 && $0.panY == 0
        }
        try after.requireClear()
    }

    func tree() async throws -> [UIElement] {
        try UIStateParser.parseDescribeUIRoots(try await app.app.run(["describe-ui"]).output)
    }
}

// MARK: - Coordinate, selected and pair input on the button and the pad

extension DuoLayoutPage {
    func rawTap() async throws {
        let frame = try await app.frame("feature.tap")
        let point = (frame.x + frame.width / 2, frame.y + frame.height / 2)
        let before = try documents.read()
        _ = try await app.app.run(["tap", "-x", String(point.0), "-y", String(point.1)])
        let after = try await documents.waitFor("one raw coordinate Button callback") {
            $0.count("tap") == before.count("tap") + 1 && $0.activeWindowTouches == 0
        }
        try app.requireContact(after, since: before, start: point, end: point)
    }

    fileprivate func selectedPadAction(_ action: DuoLayoutPadAction) async throws {
        let frame = try await app.frame("feature.pad")
        let point = (frame.x + frame.width / 2, frame.y + frame.height / 2)
        let before = try documents.read()
        let requestedHoldDuration: TimeInterval = 0.7
        let arguments: [String]
        switch action {
        case .tap: arguments = ["tap", "-x", String(point.0), "-y", String(point.1)]
        case .hold: arguments = ["touch", "-x", String(point.0), "-y", String(point.1), "--down", "--up", "--delay", String(requestedHoldDuration)]
        case .doubleTap: arguments = ["gesture", "double-tap", "-x", String(point.0), "-y", String(point.1)]
        }
        let result = try await app.selected(arguments)
        try #require(result.outcome == "enqueuedAndDrained")
        let after = try await documents.waitFor("one real \(action.rawValue) callback and release") {
            $0.count(action.rawValue) == before.count(action.rawValue) + 1 && $0.activeWindowTouches == 0
                && $0.recognizerTrace.last(where: { $0.name == action.rawValue })?.state == 3
                && (action != .hold || $0.count("padTap") == before.count("padTap") + 1)
        }
        try app.requireContact(after, since: before, start: point, end: point, contacts: action == .doubleTap ? 2 : 1)
        try controlsRecognizer(after, before: before, name: action.rawValue, discrete: action != .hold,
            padTapAfterHold: action == .hold)
        if action == .hold {
            let trace = Array(after.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
            let first = try #require(trace.first), last = try #require(trace.last)
            let timestampTolerance: TimeInterval = 0.02
            try #require(last.timestamp - first.timestamp >= requestedHoldDuration - timestampTolerance)
        }
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
    }

    func motion(_ verb: String, selected: Bool) async throws {
        let frame = try await app.frame("feature.pad")
        try #require(frame.width > 220 && frame.height > 80)
        let start = (frame.x + frame.width / 2 - 80, frame.y + frame.height / 2)
        let end = (start.0 + 160, start.1)
        let before = try documents.read()
        let arguments = [verb, "--start-x", String(start.0), "--start-y", String(start.1),
            "--end-x", String(end.0), "--end-y", String(end.1)]
        if selected {
            let result = try await app.selected(arguments)
            try #require(result.outcome == "enqueuedAndDrained" && result.enqueuedEventCount > 2)
        } else {
            _ = try await app.app.run(arguments)
        }
        let after = try await documents.waitFor("one real completed pan and release") {
            $0.count("pan") == before.count("pan") + 1 && $0.activeWindowTouches == 0
                && $0.recognizerTrace.last(where: { $0.name == "pan" })?.state == 3
        }
        try app.requireContact(after, since: before, start: start, end: end)
        try controlsRecognizer(after, before: before, name: "pan")
        try #require(after.panX > 120 && abs(after.panY) <= 2)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
        try #require(after.pageOffsetY == before.pageOffsetY && after.listOffsetY == before.listOffsetY)
    }

    fileprivate func pair(_ action: DuoLayoutPairAction) async throws {
        let frame = try await app.frame("feature.pad")
        let x = frame.x + frame.width / 2
        let y = frame.y + frame.height / 2
        let radius: Double
        switch action { case .pinch: radius = 26; case .rotate: radius = 25; default: radius = 24 }
        let starts = [PlaygroundPairPoint(x: x - radius, y: y), PlaygroundPairPoint(x: x + radius, y: y)]
        var ends = starts
        var arguments = ["gesture", action.rawValue, "-x", String(x), "-y", String(y)]
        let counter: String
        switch action {
        case .pinch:
            arguments += ["--radius", "26", "--scale", "1.5", "--duration", "0.6", "--delta", "3"]
            ends = [PlaygroundPairPoint(x: x - 39, y: y), PlaygroundPairPoint(x: x + 39, y: y)]
            counter = "pinch"
        case .rotate:
            arguments += ["--radius", "25", "--degrees", "45", "--duration", "0.6", "--delta", "3"]
            let distance = 25 / sqrt(2.0)
            ends = [PlaygroundPairPoint(x: x - distance, y: y - distance), PlaygroundPairPoint(x: x + distance, y: y + distance)]
            counter = "rotation"
        case .twoFingerTap, .twoFingerHold:
            arguments = ["gesture", action.rawValue, "-x", String(starts[0].x), "-y", String(y), "--x2", String(starts[1].x), "--y2", String(y)]
            if action == .twoFingerHold { arguments += ["--hold", "0.7"] }
            counter = action == .twoFingerTap ? "twoFingerTap" : "twoFingerHold"
        }
        let before = try documents.read()
        let receipt = try await app.selected(arguments)
        try #require(receipt.outcome == "enqueuedAndDrained")
        if action == .twoFingerTap || action == .twoFingerHold {
            try #require(receipt.enqueuedEventCount == 2)
        } else {
            try #require(receipt.enqueuedEventCount > 2)
        }
        let after = try await documents.waitFor("one complete \(counter) and both releases") {
            $0.count(counter) == before.count(counter) + 1 && $0.activeWindowTouches == 0
                && $0.recognizerTrace.last(where: { $0.name == counter })?.state == 3
        }
        try layoutPairTrace(after, before: before, starts: starts, ends: ends,
            rotationCenter: action == .rotate ? PlaygroundPairPoint(x: x, y: y) : nil)
        try layoutPairRecognizers(after, before: before, action: action)
        if action == .pinch { try #require(after.pinchScale > 1.1 && after.pinchScale < 1.5) }
        if action == .rotate { try #require(abs(after.rotationRadians - Double.pi / 4) <= 0.15) }
        if action == .twoFingerHold {
            let events = Array(after.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
            let first = try #require(events.first), last = try #require(events.last)
            try #require(last.timestamp - first.timestamp >= 0.5)
        }
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
        try #require(after.pageOffsetY == before.pageOffsetY && after.listOffsetY == before.listOffsetY)
    }
}

// MARK: - The former Duo core checks, on this page

extension DuoLayoutPage {
    /// The button is exposed with a usable frame, and a plain tap by its id reaches it.
    func findAndTap() async throws {
        let roots = try await tree()
        let button = try #require(UIStateParser.findElement(in: roots, withIdentifier: "feature.tap"))
        try #require(button.type == "Button")
        let frame = try #require(button.frame)
        let finite = [frame.x, frame.y, frame.width, frame.height].allSatisfy(\.isFinite)
        try #require(finite && frame.width > 0 && frame.height > 0)
        let before = try documents.read()
        _ = try await app.app.run(["tap", "--id", "feature.tap"])
        let after = try await documents.waitFor("one Button callback from tap --id") {
            $0.count("tap") == before.count("tap") + 1 && $0.activeWindowTouches == 0
        }
        try requireReleasedContacts(after, before: before, count: 1)
        try #require(after.slider == before.slider && after.switchOn == before.switchOn && after.text == before.text)
    }

    /// A plain slider by id reaches 75 and then 40 in the app's value and in its accessibility value.
    func plainSlider() async throws {
        for percent in [75.0, 40.0] {
            let before = try documents.read()
            _ = try await app.app.run(["slider", "--id", "feature.slider", "--value", String(Int(percent)), "--element-type", "Slider"])
            let after = try await documents.waitFor("slider at \(percent) percent and released") {
                abs($0.slider - percent) <= 0.07 && $0.activeWindowTouches == 0
            }
            try #require(after.count("sliderChanged") > before.count("sliderChanged"))
            try #require(after.text == before.text && after.switchOn == before.switchOn && after.count("tap") == before.count("tap"))
            let slider = try #require(UIStateParser.findElement(in: try await tree(), withIdentifier: "feature.slider"))
            let axPercent = try #require(layoutSliderPercent(slider.value ?? ""))
            try #require(abs(axPercent - percent) <= 0.07)
        }
    }

    /// A plain tap by id on the switch turns it on, and a second one off.
    func switchBothWays() async throws {
        try await showSection("feature.showText")
        let control = try #require(UIStateParser.findElement(in: try await tree(), withIdentifier: "feature.switch"))
        try #require(!(try documents.read().switchOn))
        for expected in [true, false] {
            let before = try documents.read()
            _ = try await app.app.run(["tap", "--id", "feature.switch", "--element-type", control.type])
            let after = try await documents.waitFor("switch \(expected ? "on" : "off") and released") {
                $0.switchOn == expected && $0.count("switchChanged") == before.count("switchChanged") + 1
                    && $0.activeWindowTouches == 0
            }
            try requireReleasedContacts(after, before: before, count: 1)
            try #require(after.text == before.text && after.slider == before.slider && after.count("tap") == before.count("tap"))
        }
    }

    /// Plain typing, Backspace, Shift+A and Command+A edit the focused field, and no modifier stays held.
    func editTextWithKeys() async throws {
        try await showSection("feature.showText")
        let initial = try documents.read()
        try #require(initial.text.isEmpty && !initial.textFocused)
        _ = try await app.app.run(["tap", "--id", "feature.text", "--element-type", "TextField"])
        _ = try await documents.waitFor("focused text field") {
            $0.textFocused && $0.count("textFocused") == initial.count("textFocused") + 1 && $0.activeWindowTouches == 0
        }
        func send(_ arguments: [String], expecting text: String? = nil) async throws {
            _ = try await app.app.run(arguments)
            guard let text else { return }
            _ = try await documents.waitFor("field text \(text)") { $0.text == text && $0.textFocused }
        }
        try await send(["type", "AXe keys 123"], expecting: "AXe keys 123")
        try await send(["key", "42"], expecting: "AXe keys 12")
        try await send(["key-combo", "--modifiers", "225", "--key", "4"], expecting: "AXe keys 12A")
        try await send(["key-combo", "--modifiers", "227", "--key", "4"])
        try await send(["key", "42"], expecting: "")
        try await send(["type", "Keys released"], expecting: "Keys released")
        try await showSection("feature.dismissKeyboard")
        let after = try await documents.waitFor("keyboard dismissed") { !$0.textFocused && $0.activeWindowTouches == 0 }
        try #require(after.text == "Keys released" && after.text.count == 13)
        try #require(after.slider == initial.slider && after.switchOn == initial.switchOn && after.count("tap") == initial.count("tap"))
    }

    /// A selected slider by id reaches an interior value by a held contact, and releases it.
    func interiorSlider(context: DuoContext) async throws {
        let before = try documents.read()
        try #require(abs(before.slider - 50) <= 0.07)
        let result = try await app.app.run(["slider", "--id", "feature.slider", "--element-type", "Slider",
            "--expected-pid", String(app.pid), "--value", "63.25"] + app.selection())
        try #require(result.exitCode == 0)
        let receipt = try layoutReceipt(result.output)
        try #require(receipt.outcome == "reached" && receipt.cleanup == "notNeeded" && receipt.error == nil
            && receipt.quarantine == nil && receipt.context == context)
        let percentage = try DuoLayoutSliderEnvelope.decode(result.output)
        try #require(percentage.ax?.kind == "sliderPercentage")
        let value = try #require(percentage.ax?.sliderValue)
        try value.requireReached(target: 63.25, initial: before.slider, events: receipt.enqueuedEventCount)
        let after = try await documents.waitFor("slider at 63.25 percent with release") {
            abs($0.slider - 63.25) <= 0.07 && $0.activeWindowTouches == 0
        }
        let contacts = try layoutAddedContacts(after, before: before, count: 1)
        let rows = try #require(contacts.first)
        try #require(rows.count >= 3 && rows.count <= receipt.enqueuedEventCount)
        let slider = try #require(UIStateParser.findElement(in: try await tree(), withIdentifier: "feature.slider"))
        let percent = try #require(layoutSliderPercent(slider.value ?? ""))
        try #require(abs(percent - 63.25) <= 0.07 && after.count("sliderChanged") > before.count("sliderChanged"))
    }
}

// MARK: - Scrolling: the nested list, the page and the canvas

extension DuoLayoutPage {
    func nestedList() async throws {
        try await showSection("feature.showList")
        let frame = try await app.frame("feature.list")
        let before = try documents.read()
        let originalRows = try await rowFrames()
        let x = frame.x + frame.width / 2
        let y = frame.y + frame.height / 2
        try await scrollMotion(start: (x, y + 40), end: (x, y - 40))
        let down = try await documents.waitFor("list content moved down 70 points and released") {
            abs($0.listOffsetY - 70) <= 2 && $0.activeWindowTouches == 0
        }
        try #require(down.pageOffsetY == before.pageOffsetY)
        try verifyRows(try await rowFrames(), original: originalRows, displacement: down.listOffsetY - before.listOffsetY)
        try await scrollMotion(start: (x, y - 40), end: (x, y + 40))
        let up = try await documents.waitFor("list returned to its initial offset and released") {
            abs($0.listOffsetY) <= 2 && $0.activeWindowTouches == 0
        }
        try #require(up.pageOffsetY == before.pageOffsetY)
        try verifyRows(try await rowFrames(), original: originalRows, displacement: up.listOffsetY - before.listOffsetY)
        try controlsScrollUnchanged(up, before: before)
        try up.requireClear()
        try app.preserveState("nested-final-" + position.rawValue)
    }

    func pageScroll() async throws {
        let frame = try await app.frame("feature.mainScroll")
        let before = try documents.read()
        try #require(before.pageOffsetY == 0)
        let x = frame.x + 4 // A visible page gutter, outside the nested controls.
        let y = frame.y + frame.height / 2
        for (forward, expected) in [(true, 50.0), (true, 100.0), (false, 50.0)] {
            let start = (x, y + (forward ? 30 : -30))
            let end = (x, y + (forward ? -30 : 30))
            try await scrollMotion(start: start, end: end)
            let after = try await documents.waitFor("settled page offset \(expected)") {
                abs($0.pageOffsetY - expected) <= 2 && $0.activeWindowTouches == 0
            }
            try #require(after.listOffsetY == before.listOffsetY && after.canvasOffsetX == before.canvasOffsetX && after.canvasOffsetY == before.canvasOffsetY)
            try controlsScrollUnchanged(after, before: before)
            try after.requireClear()
        }
        try app.preserveState("page-final-" + position.rawValue)
    }

    func fourWayCanvas() async throws {
        try await showSection("feature.showCanvas")
        let frame = try await app.frame("feature.canvas")
        let catalogue = app.catalogue.activePanel
        let width = catalogue.boundsWidth
        let height = catalogue.boundsHeight
        let x = max(frame.x + 110, min(frame.x + frame.width / 2, width - 110))
        let y = max(frame.y + 110, min(frame.y + frame.height / 2, height - 110))
        let before = try documents.read()
        try #require(before.canvasOffsetX == 0 && before.canvasOffsetY == 0)
        for (dx, dy) in [(-160.0, 0.0), (160.0, 0.0), (0.0, -160.0), (0.0, 160.0)] {
            let prior = try documents.read()
            let start = (x - dx / 2, y - dy / 2)
            let end = (x + dx / 2, y + dy / 2)
            try await scrollMotion(start: start, end: end)
            let after = try await documents.waitFor("real canvas displacement and release") {
                let xChange = $0.canvasOffsetX - prior.canvasOffsetX
                let yChange = $0.canvasOffsetY - prior.canvasOffsetY
                return $0.activeWindowTouches == 0 && (dx < 0 ? xChange > 100 : dx > 0 ? xChange < -100 : dy < 0 ? yChange > 100 : yChange < -100)
            }
            try #require(after.pageOffsetY == before.pageOffsetY && after.listOffsetY == before.listOffsetY)
            try controlsScrollUnchanged(after, before: before)
            try after.requireClear()
        }
        try app.preserveState("canvas-final-" + position.rawValue)
    }

    private func rowFrames() async throws -> [UIElement.Frame] {
        let roots = try await tree()
        return try (1...30).map { index in
            let id = String(format: "feature.row.%02d", index)
            let element = try #require(UIStateParser.findElement(in: roots, withIdentifier: id))
            return try #require(element.frame)
        }
    }

    private func verifyRows(_ actual: [UIElement.Frame], original: [UIElement.Frame], displacement: Double) throws {
        try #require(actual.count == 30 && original.count == 30)
        for (new, old) in zip(actual, original) {
            try #require(abs(new.y - (old.y - displacement)) <= 0.5)
            try #require(abs(new.x - old.x) <= 0.5 && abs(new.width - old.width) <= 0.5 && abs(new.height - old.height) <= 0.5)
        }
    }

    /// A slow selected swipe whose one contact must start, follow and end exactly where requested.
    private func scrollMotion(start: (Double, Double), end: (Double, Double)) async throws {
        let before = try documents.read()
        _ = try await app.selected(["swipe", "--start-x", String(start.0), "--start-y", String(start.1),
            "--end-x", String(end.0), "--end-y", String(end.1), "--duration", "1", "--delta", "5"])
        let after = try await documents.waitFor("scroll touch released") {
            $0.activeWindowTouches == 0 && $0.windowTouchTrace.count > before.windowTouchTrace.count
        }
        try app.requireContact(after, since: before, start: start, end: end)
    }
}

// MARK: - Agent mode, by reference, judged by the app's record

extension DuoLayoutPage {
    /// An agent capture of this page, named by the Playground's process, at this display.
    func agentCapture() async throws -> (capture: AgentPlaygroundTimedCapture, context: DuoContext) {
        let started = ProcessInfo.processInfo.systemUptime
        let output = try await app.app.run(["describe-ui", "--agent", "--expected-pid", String(app.pid)])
        let result = try layoutAgentResult(output.output)
        try #require(!result.didError, "Agent capture failed: \(output.output)")
        let capture = try #require(result.data.capture)
        let timed = try AgentPlaygroundTimedCapture(capture: capture, requestStartedUptime: started)
        try timed.requireUnexpired("after capture readback")
        try #require(capture.rs == "1" && capture.applicationPID == app.pid)
        try #require(UUID(uuidString: capture.udid) == UUID(uuidString: app.app.udid))
        let context = try DuoLayoutAgentContext.decode(output.output)
        try context.requireMatch(app.catalogue)
        return (timed, context)
    }

    /// `--agent --expected-pid --snapshot-id --ref` for the one element with this id in a fresh capture.
    func reference(_ identifier: String) async throws -> (arguments: [String], capture: AgentPlaygroundTimedCapture) {
        let capture = try await agentCapture().capture
        let rows = try (capture.capture.targets + capture.capture.scroll + capture.capture.text).map(AgentPlaygroundRow.init)
        let refs = Set(rows.filter { $0.identifier == identifier }.map(\.ref))
        let ref = try #require(refs.count == 1 ? refs.first : nil, "Expected one current agent ref for \(identifier).")
        try capture.requireUnexpired("before agent action")
        return (["--agent", "--expected-pid", String(app.pid), "--snapshot-id", capture.capture.snapshotID.uuidString, "--ref", ref], capture)
    }

    @discardableResult
    func requireAgentAction(_ output: CommandOutput, kind: String, events: Int? = nil) throws -> AgentPlaygroundResult {
        try #require(output.exitCode == 0, "Agent \(kind) failed: \(output.output)")
        let result = try layoutAgentResult(output.output)
        try #require(!result.didError)
        let action = try #require(result.data.action)
        try #require(action.kind == kind && action.outcome == "enqueuedAndDrained")
        try #require(action.cleanup == "notNeeded" && !action.replayed)
        if let events { try #require(action.enqueuedEventCount == events) } else { try #require(action.enqueuedEventCount > 0) }
        return result
    }

    func agentTap() async throws {
        try await showSection("feature.showPad")
        let frame = try await app.frame("feature.tap")
        let point = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let (arguments, capture) = try await reference("feature.tap")
        let before = try documents.read()
        try requireAgentAction(try await app.app.run(["tap"] + arguments), kind: "tap", events: 2)
        let after = try await documents.waitFor("one agent Button callback and release") {
            $0.count("tap") == before.count("tap") + 1 && $0.activeWindowTouches == 0
        }
        let rows = try #require(try layoutAddedContacts(after, before: before, count: 1).first)
        let first = try #require(rows.first), last = try #require(rows.last)
        try #require(hypot(first.x - point.x, first.y - point.y) <= 2 && hypot(last.x - point.x, last.y - point.y) <= 2)
        try #require(after.slider == before.slider && after.switchOn == before.switchOn
            && after.text == before.text && after.listOffsetY == before.listOffsetY)
        try capture.requireUnexpired("after agent tap")
    }

    func agentHold() async throws {
        let frame = try await app.frame("feature.pad")
        let point = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let (arguments, capture) = try await reference("feature.pad")
        let before = try documents.read()
        try requireAgentAction(try await app.app.run(["touch", "--down", "--up", "--delay", "0.7"] + arguments), kind: "hold", events: 2)
        let after = try await documents.waitFor("one agent long press and release") {
            $0.count("longPress") == before.count("longPress") + 1 && $0.activeWindowTouches == 0
        }
        let rows = try #require(try layoutAddedContacts(after, before: before, count: 1, minimumHold: 0.65).first)
        let first = try #require(rows.first), last = try #require(rows.last)
        try #require(hypot(first.x - point.x, first.y - point.y) <= 2 && hypot(last.x - point.x, last.y - point.y) <= 2)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn
            && after.count("tap") == before.count("tap") && after.pageOffsetY == before.pageOffsetY)
        try capture.requireUnexpired("after agent hold")
    }

    func agentPinch() async throws {
        let frame = try await app.frame("feature.pad")
        let radius = min(28, frame.height / 4)
        let (arguments, capture) = try await reference("feature.pad")
        let before = try documents.read()
        try requireAgentAction(try await app.app.run(["gesture", "pinch", "--radius", String(radius), "--scale", "1.5",
            "--duration", "0.6", "--delta", "5"] + arguments), kind: "pinch")
        let after = try await documents.waitFor("one agent pinch and both releases") {
            $0.count("pinch") == before.count("pinch") + 1 && $0.activeWindowTouches == 0
        }
        let groups = try layoutAddedContacts(after, before: before, count: 2).sorted { ($0.first?.x ?? 0) < ($1.first?.x ?? 0) }
        let cx = frame.x + frame.width / 2
        let cy = frame.y + frame.height / 2
        for (index, rows) in groups.enumerated() {
            let direction = index == 0 ? -1.0 : 1.0
            let first = try #require(rows.first), last = try #require(rows.last)
            try #require(rows.contains { $0.phase == "windowTouchMoved" })
            try #require(hypot(first.x - (cx + direction * radius), first.y - cy) <= 2)
            try #require(hypot(last.x - (cx + direction * radius * 1.5), last.y - cy) <= 2)
        }
        try #require(groups.flatMap { $0 }.map(\.activeTouches).max() == 2)
        try #require(after.pinchScale > 1.2 && after.pinchScale != before.pinchScale)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn
            && after.count("tap") == before.count("tap") && after.listOffsetY == before.listOffsetY
            && abs(after.pageOffsetY - before.pageOffsetY) < 1 && after.panX == before.panX && after.panY == before.panY
            && after.rotationRadians == before.rotationRadians)
        try capture.requireUnexpired("after agent pinch")
    }

    /// `type --focus` by the field's ref taps the field and types into it; an agent tap then dismisses the keyboard.
    func agentFocusAndType() async throws {
        let text = "Duo agent 27"
        try await showSection("feature.showText")
        let before = try documents.read()
        try #require(before.text.isEmpty && !before.textFocused)
        let (arguments, _) = try await reference("feature.text")
        let output = try await app.app.run(["type", text, "--focus"] + arguments)
        let reply = try DuoLayoutFocusReply.decode(output.output)
        try #require(output.exitCode == 0 && !reply.didError, "Agent type --focus failed: \(output.output)")
        let batch = try #require(reply.data.batch)
        try #require(batch.totalSteps == 2 && batch.completedSteps == 2 && !batch.replayed)
        try #require(batch.steps.map(\.action) == ["tap", "type"] && batch.steps.allSatisfy { $0.status == "completed" })
        let typed = try await documents.waitFor("typed text in the focused field", timeout: 12) {
            $0.text == text && $0.textFocused && $0.activeWindowTouches == 0
        }
        try #require(typed.count("textFocused") == before.count("textFocused") + 1)
        try #require(typed.count("tap") == before.count("tap") && typed.slider == before.slider && typed.switchOn == before.switchOn)
        let (dismiss, _) = try await reference("feature.dismissKeyboard")
        try requireAgentAction(try await app.app.run(["tap"] + dismiss), kind: "tap", events: 2)
        let after = try await documents.waitFor("keyboard dismissed by an agent tap") {
            !$0.textFocused && $0.activeWindowTouches == 0
        }
        try #require(after.text == text)
    }

    /// As PlaygroundAgentDragTests does: from the list's middle 50 points up, moving only the list.
    func agentDrag() async throws {
        try await showSection("feature.showList")
        let frame = try await app.frame("feature.list")
        let start = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let end = (x: start.x, y: start.y - 50)
        let (arguments, capture) = try await reference("feature.list")
        let before = try documents.read()
        try requireAgentAction(try await app.app.run(["drag", "--end-x", String(end.x), "--end-y", String(end.y),
            "--duration", "0.7", "--steps", "30"] + arguments), kind: "drag")
        let after = try await documents.waitFor("agent list movement and released contact") {
            $0.listOffsetY > before.listOffsetY + 5 && $0.activeWindowTouches == 0
        }
        let rows = try #require(try layoutAddedContacts(after, before: before, count: 1).first)
        try #require(rows.contains { $0.phase == "windowTouchMoved" })
        let first = try #require(rows.first), last = try #require(rows.last)
        try #require(hypot(first.x - start.x, first.y - start.y) <= 2 && hypot(last.x - end.x, last.y - end.y) <= 2)
        try #require(abs(after.pageOffsetY - before.pageOffsetY) < 1)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
        try #require(after.panX == before.panX && after.panY == before.panY
            && after.pinchScale == before.pinchScale && after.rotationRadians == before.rotationRadians)
        try capture.requireUnexpired("after agent drag")
    }

    /// An agent swipe up by the page's ref scrolls the page. The stroke starts below the page's middle; on a
    /// short page that is the pad at the top of the page, so the page is shown further down until a stroke
    /// can start on the page's own content with room left to scroll.
    func agentSwipe() async throws {
        var chosen: Double?
        for section in [nil, "feature.showText", "feature.showTargets"] {
            if let section { try await showSection(section) }
            chosen = layoutPageSwipeDistance(page: try await app.frame("feature.mainScroll"), record: try documents.read())
            if chosen != nil { break }
        }
        let distance = try #require(chosen, "Every agent swipe stroke on the page would start on a nested control.")
        let before = try documents.read()
        let (arguments, capture) = try await reference("feature.mainScroll")
        try requireAgentAction(try await app.app.run(["swipe", "--direction", "up", "--distance", String(distance)] + arguments),
            kind: "swipe")
        let after = try await documents.waitFor("agent page scroll and release") {
            $0.pageOffsetY > before.pageOffsetY + 20 && $0.activeWindowTouches == 0
        }
        _ = try layoutAddedContacts(after, before: before, count: 1)
        try #require(after.listOffsetY == before.listOffsetY && after.canvasOffsetX == before.canvasOffsetX
            && after.canvasOffsetY == before.canvasOffsetY)
        try controlsScrollUnchanged(after, before: before)
        try capture.requireUnexpired("after agent swipe")
    }
}

// MARK: - The long list, for the whole-screen scroll presets

/// The default `gesture scroll-up` follows the rotated screen: it reveals a new row, which a tap by id selects.
private func defaultScrollPreset() async throws {
    let app = try CorePlaygroundSession()
    let before = try await app.open("long-scroll-test", readyID: "long-scroll-test-scroll-view")
    let list = try app.frame(of: app.element("long-scroll-test-scroll-view", in: before))
    let previous = try #require(app.visibleRows(in: before, listFrame: list).max())
    // These are the public defaults. Do not repair their coordinates in this check.
    try await app.run(["gesture", "scroll-up"])
    _ = try await app.waitFor("a newly revealed list row after default scroll") {
        app.visibleRows(in: $0, listFrame: list).contains { $0 > previous }
    }
    // A tap while the list still coasts only stops the scroll, so tap once it has settled.
    try await TestHelpers.waitForSettledAccessibility(simulatorUDID: app.simulatorUDID,
        description: "long scroll list after default scroll")
    let after = try await app.state()
    let row = try #require(app.visibleRows(in: after, listFrame: list).filter { $0 > previous }.min())
    try await app.run(["tap", "--id", "long-scroll-test-row-\(row)"])
    try await app.waitForValue("long-scroll-test-state", equals: "Row \(row)")
}

/// `gesture scroll-up` with the screen size given reveals a new row, which a tap by id selects.
private func explicitSizeScrollPreset() async throws {
    let app = try CorePlaygroundSession()
    let initial = try await app.open("long-scroll-test", readyID: "long-scroll-test-scroll-view")
    let applicationFrame = try app.frame(of: initial)
    let listFrame = try app.frame(of: app.element("long-scroll-test-scroll-view", in: initial))
    let initialLastRow = try #require(app.visibleRows(in: initial, listFrame: listFrame).max(),
        "The list has no visible rows before scrolling.")
    var revealedRow: Int?
    for _ in 0..<5 {
        try await app.run(["gesture", "scroll-up", "--screen-width", String(applicationFrame.width),
            "--screen-height", String(applicationFrame.height), "--duration", "0.5", "--post-delay", "0.4"])
        let state = try await app.waitForRest("the list to stop scrolling") { app.rowFrames(in: $0) }
        if let row = app.visibleRows(in: state, listFrame: listFrame).filter({ $0 > initialLastRow }).min() {
            revealedRow = row
            break
        }
    }
    let row = try #require(revealedRow, "Five scroll commands did not reveal a row after row \(initialLastRow).")
    try await app.run(["tap", "--id", "long-scroll-test-row-\(row)"])
    try await app.waitForValue("long-scroll-test-state", equals: "Row \(row)")
}

// MARK: - Helpers

/// The page's record as the checks read it: in window points, as the page records its contacts and
/// geometry, or with the page's screen copies in their place, for a window that does not start at the
/// screen's origin. Every check then compares the record with points read from the accessibility tree,
/// which are screen points.
struct DuoLayoutDocuments {
    let reader: PlaygroundDocumentReader<PlaygroundControlsDocument>
    let screenCoordinates: Bool
    private let pid: Int32
    private let generation: UUID

    init(reader: PlaygroundDocumentReader<PlaygroundControlsDocument>, screenCoordinates: Bool) throws {
        let initial = try reader.read()
        self.reader = reader
        self.screenCoordinates = screenCoordinates
        pid = initial.pid
        generation = initial.generation
    }

    func read() throws -> PlaygroundControlsDocument {
        guard screenCoordinates else { return try reader.read() }
        let data = try Data(contentsOf: reader.url)
        let window = try JSONDecoder().decode(PlaygroundControlsDocument.self, from: data)
        guard window.pid == pid, window.generation == generation else {
            throw TestError.unexpectedState("Playground document changed process or page generation: \(reader.url.path)")
        }
        return try Self.screenDocument(data)
    }

    /// The record with each contact's and each view's screen copy in place of its window value.
    static func screenDocument(_ data: Data) throws -> PlaygroundControlsDocument {
        guard case .object(var root) = try JSONDecoder().decode(LayoutJSON.self, from: data),
              case .array(let trace) = root["windowTouchTrace"], let screenGeometry = root["screenGeometry"] else {
            throw TestError.unexpectedState("The page record has no screen copies of its contacts and geometry.")
        }
        root["windowTouchTrace"] = .array(try trace.map { row in
            guard case .object(var contact) = row, let x = contact["screenX"], let y = contact["screenY"] else {
                throw TestError.unexpectedState("A recorded contact has no screen point.")
            }
            contact["x"] = x
            contact["y"] = y
            return .object(contact)
        })
        root["geometry"] = screenGeometry
        return try JSONDecoder().decode(PlaygroundControlsDocument.self, from: JSONEncoder().encode(LayoutJSON.object(root)))
    }

    func waitFor(_ description: String, timeout: TimeInterval = 10,
                 matches: (PlaygroundControlsDocument) throws -> Bool) async throws -> PlaygroundControlsDocument {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            let value = try read()
            if try matches(value) { return value }
            try await Task.sleep(nanoseconds: 100_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("Timed out waiting for \(description) in \(reader.url.path).")
    }
}

/// A JSON value, to move the record's screen copies into the fields the checks read.
private enum LayoutJSON: Codable {
    case object([String: LayoutJSON]), array([LayoutJSON]), string(String), integer(Int64), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([LayoutJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: LayoutJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// AXe lays an agent swipe out inside the area (RuntimeSnapshotBuilder.swipePoints): it starts below the
/// area's middle by half the stroke. A start on the pad, the list or the canvas moves that instead of the
/// page, so this picks a stroke of at least 60 points whose start is on the page's own content, or nil.
/// The page must also have at least 40 points left to scroll: its content ends with the targets section.
func layoutPageSwipeDistance(page: UIElement.Frame, record: PlaygroundControlsDocument) -> Double? {
    func round(_ value: Double) -> Double { (value + 0.5).rounded(.down) }
    guard let visible = record.geometry["feature.mainScroll"], let content = record.geometry["feature.targets"],
          content.y + content.height - (visible.y + visible.height) >= 40 else { return nil }
    let inset = max(1, min(max(page.height * 0.15, 24), page.height / 3))
    let top = round(page.y + inset), bottom = round(page.y + page.height - inset)
    let x = round(page.x + page.width / 2)
    let nested = ["feature.pad", "feature.list", "feature.canvas"].compactMap { record.geometry[$0] }
    return [0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9].first { distance in
        let stroke = min(page.height * distance, bottom - top)
        let start = (x, round((top + bottom) / 2 + stroke / 2))
        return stroke >= 60 && !nested.contains { rect in
            start.0 >= rect.x - 4 && start.0 <= rect.x + rect.width + 4 && start.1 >= rect.y - 8 && start.1 <= rect.y + rect.height + 8
        }
    }
}

func layoutAddedContacts(_ after: PlaygroundControlsDocument, before: PlaygroundControlsDocument,
                         count: Int, minimumHold: Double = 0) throws -> [[PlaygroundControlsContact]] {
    try after.requireClear()
    let oldIDs = Set(before.windowTouchTrace.map(\.contactID))
    let added = after.windowTouchTrace.filter { !oldIDs.contains($0.contactID) }
    let groups = Dictionary(grouping: added, by: \.contactID).values.sorted {
        ($0.first?.timestamp ?? 0) < ($1.first?.timestamp ?? 0)
    }
    try #require(groups.count == count)
    for rows in groups {
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        try #require(first.phase == "windowTouchBegan" && last.phase == "windowTouchEnded")
        try #require(rows.filter { $0.phase == "windowTouchBegan" }.count == 1)
        try #require(rows.filter { $0.phase == "windowTouchEnded" || $0.phase == "windowTouchCancelled" }.count == 1)
        try #require(last.timestamp - first.timestamp >= minimumHold)
        try #require(rows.dropFirst().dropLast().allSatisfy { $0.phase == "windowTouchMoved" })
        let ordered = zip(rows, rows.dropFirst()).allSatisfy { $0.0.timestamp <= $0.1.timestamp }
        try #require(ordered)
    }
    return groups
}

func layoutSliderPercent(_ raw: String) -> Double? {
    guard let number = Double(raw.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) else {
        return nil
    }
    return raw.contains("%") || number > 1 ? number : number * 100
}

func layoutReceipt(_ output: String) throws -> PlaygroundControlsReceipt {
    for line in output.split(separator: "\n") where line.first == "{" {
        if let receipt = try? JSONDecoder().decode(PlaygroundControlsReceipt.self, from: Data(line.utf8)) { return receipt }
    }
    throw TestError.invalidJSON("No selected input receipt: \(output)")
}

func layoutAgentResult(_ output: String) throws -> AgentPlaygroundResult {
    for line in output.split(separator: "\n") where line.first == "{" {
        if let result = try? JSONDecoder().decode(AgentPlaygroundResult.self, from: Data(line.utf8)) { return result }
    }
    throw TestError.invalidJSON("No agent result envelope: \(output)")
}

private struct DuoLayoutAgentContext: Decodable {
    struct Capture: Decodable { let context: DuoContext? }
    struct Payload: Decodable { let context: DuoContext?; let capture: Capture? }
    let data: Payload

    static func decode(_ output: String) throws -> DuoContext {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)),
               let context = value.data.context ?? value.data.capture?.context { return context }
        }
        throw TestError.invalidJSON("No measured context in agent capture: \(output)")
    }
}

/// The reply of `type --focus`: a two-step batch, a tap and then the typing.
private struct DuoLayoutFocusReply: Decodable {
    struct Step: Decodable { let action: String; let status: String }
    struct Batch: Decodable {
        let totalSteps: Int
        let completedSteps: Int
        let replayed: Bool
        let steps: [Step]
    }
    struct Payload: Decodable { let batch: Batch? }
    let didError: Bool
    let data: Payload

    static func decode(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) { return value }
        }
        throw TestError.invalidJSON("No agent type --focus reply: \(output)")
    }
}

/// The accessibility half of a selected slider receipt.
private struct DuoLayoutSliderEnvelope: Decodable {
    struct AX: Decodable { let kind: String; let sliderValue: Percentage? }
    struct Percentage: Decodable {
        let phase: String
        let outcome: String
        let reason: String?
        let delivery: String
        let requestedPercent: Double
        let initialValue: Double?
        let finalValue: Double?
        let nativeTarget: Double?
        let domainMinimum: Double?
        let domainMaximum: Double?
        let tolerance: Double?
        let moves: Int
        let pickupReadPhases: Int
        let elapsedSeconds: Double
        let replayed: Bool

        func requireReached(target: Double, initial: Double, events: Int) throws {
            try #require(phase == "physicalOwnedValue" && outcome == "reached" && reason == nil
                && delivery == "enqueuedAndDrained" && requestedPercent == target && !replayed)
            try #require(domainMinimum == 0 && domainMaximum == 100)
            let nativeTarget = try #require(self.nativeTarget)
            try #require(nativeTarget.isFinite && abs(nativeTarget - target) <= 0.000000001)
            let tolerance = try #require(self.tolerance)
            let initialValue = try #require(self.initialValue)
            let finalValue = try #require(self.finalValue)
            try #require(abs(tolerance - 0.07) < 0.000000001 && abs(initialValue - initial) <= tolerance
                && abs(finalValue - target) <= tolerance)
            try #require(moves > 0 && events == moves + 2 && pickupReadPhases == 6)
            try #require(elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds <= 15)
        }
    }
    let ax: AX?

    static func decode(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)), value.ax != nil { return value }
        }
        throw TestError.invalidJSON("No slider result: \(output)")
    }
}

private func layoutPairTrace(_ after: PlaygroundControlsDocument, before: PlaygroundControlsDocument,
                             starts: [PlaygroundPairPoint], ends: [PlaygroundPairPoint],
                             rotationCenter: PlaygroundPairPoint? = nil) throws {
    let groups = try controlsContactGroups(after, before: before, expected: 2)
        .sorted { ($0.first?.x ?? 0) < ($1.first?.x ?? 0) }
    try #require(starts.count == 2 && ends.count == 2)
    let added = Array(after.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
    try #require(added.map(\.activeTouches).max() == 2)
    for (index, rows) in groups.enumerated() {
        let first = try #require(rows.first), last = try #require(rows.last)
        let start = (starts[index].x, starts[index].y), end = (ends[index].x, ends[index].y)
        try controlsNear(first, point: start)
        try controlsNear(last, point: end)
        for row in rows {
            if let center = rotationCenter {
                try #require(abs(hypot(row.x - center.x, row.y - center.y) - 25) <= 0.5)
            } else { try controlsOnLine(row, start: start, end: end) }
        }
        if start != end { try #require(rows.contains { $0.phase == "windowTouchMoved" }) }
    }
    let firstEnd = try #require(groups[0].last), secondStart = try #require(groups[1].first)
    let secondEnd = try #require(groups[1].last), firstStart = try #require(groups[0].first)
    try #require(firstEnd.timestamp >= secondStart.timestamp && secondEnd.timestamp >= firstStart.timestamp)
}

// This normal pad permits these exact recognizers to run together.
private func layoutPairRecognizers(_ after: PlaygroundControlsDocument, before: PlaygroundControlsDocument,
                                   action: DuoLayoutPairAction) throws {
    let expectedNames: [String]
    switch action {
    case .pinch: expectedNames = ["pinch", "twoFingerHold", "twoFingerTap"]
    case .rotate: expectedNames = ["rotation", "twoFingerHold", "twoFingerTap"]
    case .twoFingerTap: expectedNames = ["twoFingerTap"]
    case .twoFingerHold: expectedNames = ["twoFingerHold", "twoFingerTap"]
    }
    try #require(after.pid == before.pid && after.generation == before.generation)
    try #require(Array(after.recognizerTrace.prefix(before.recognizerTrace.count)) == before.recognizerTrace)
    let records = Array(after.recognizerTrace.dropFirst(before.recognizerTrace.count))
    let contacts = Array(after.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
    try #require(contacts.allSatisfy { $0.hitView == "feature.pad" })
    // The pad's two-finger hold (0.5 s, UIKit's 10 pt allowable movement) begins during a 0.6 s pinch
    // or rotation only when the fingers have moved less than 10 pt at 0.5 s. A linear pinch has moved
    // about 10.8 pt by then, so delivery timing decides it; the hold is optional for those gestures.
    let optionalNames: Set<String> = action == .pinch || action == .rotate ? ["twoFingerHold"] : []
    let recordedNames = Set(records.map(\.name))
    try #require(recordedNames.isSubset(of: Set(expectedNames))
        && Set(expectedNames).subtracting(optionalNames).isSubset(of: recordedNames))
    var previousTime = before.recognizerTrace.last?.timestamp ?? 0
    for record in records {
        let finite = [record.timestamp, record.x, record.y].allSatisfy(\.isFinite)
        try #require(finite)
        try #require(record.timestamp >= previousTime && record.touches == 2)
        try #require([1, 2, 3].contains(record.state))
        previousTime = record.timestamp
    }
    for name in expectedNames where recordedNames.contains(name) {
        let matching = records.filter { $0.name == name }
        let first = try #require(matching.first), last = try #require(matching.last)
        let discrete = name == "twoFingerTap"
        try #require(first.state == (discrete ? 3 : 1) && last.state == 3)
        try #require(matching.filter { $0.state == 1 }.count == (discrete ? 0 : 1))
        try #require(matching.filter { $0.state == 3 }.count == 1)
        if discrete { try #require(matching.count == 1) }
        try #require(after.count(name) == before.count(name) + 1)
    }
    if action != .twoFingerTap, recordedNames.contains("twoFingerHold") {
        let holdStart = try #require(records.first { $0.name == "twoFingerHold" })
        let holdEnd = try #require(records.last { $0.name == "twoFingerHold" })
        let tap = try #require(records.first { $0.name == "twoFingerTap" })
        try #require(holdStart.timestamp <= tap.timestamp && tap.timestamp <= holdEnd.timestamp)
        if action == .pinch || action == .rotate {
            let primaryName = action == .pinch ? "pinch" : "rotation"
            let primaryStart = try #require(records.first { $0.name == primaryName })
            let primaryEnd = try #require(records.last { $0.name == primaryName })
            try #require(primaryStart.timestamp <= holdStart.timestamp && holdEnd.timestamp <= primaryEnd.timestamp)
        }
    }
    let allowedCounters = Set(expectedNames + ["touchBegan", "touchMoved", "touchEnded",
        "windowTouchBegan", "windowTouchMoved", "windowTouchEnded"])
    for name in Set(after.counts.keys).union(before.counts.keys) where !allowedCounters.contains(name) {
        try #require(after.count(name) == before.count(name))
    }
    try #require(after.geometry == before.geometry)
    try #require(after.textFocused == before.textFocused && after.advancedSliders == before.advancedSliders)
    try #require(after.canvasOffsetX == before.canvasOffsetX && after.canvasOffsetY == before.canvasOffsetY)
    try #require(after.panX == before.panX && after.panY == before.panY)
    if action != .pinch { try #require(after.pinchScale == before.pinchScale) }
    if action != .rotate { try #require(after.rotationRadians == before.rotationRadians) }
    try #require(after.waitTargetVisible == before.waitTargetVisible && after.waitDuplicateVisible == before.waitDuplicateVisible)
    try #require(after.targetAppearedUptime == before.targetAppearedUptime && after.scheduleGeneration == before.scheduleGeneration)
}
