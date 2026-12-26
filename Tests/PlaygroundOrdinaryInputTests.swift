import Foundation
import Testing

let isOrdinaryPlaygroundE2EEnabled = isE2EEnabled && !isDuoPlaygroundE2EEnabled

/// Plain AXe commands, without selected or agent options, on an ordinary iPhone or iPad. Every
/// check reads the effect back from the Playground's own accessibility state.
@Suite("Playground Ordinary Input E2E", .serialized, .enabled(if: isOrdinaryPlaygroundE2EEnabled))
struct PlaygroundOrdinaryInputTests {
    /// iOS 27.2 labels the back button with the menu's title; iOS 27.3 labels it "Back".
    static let backButtonLabels: Set<String> = ["AXe Playground", "Back"]

    /// One Tap Test launch. The screen leaves a marker at every tap and a marker takes the touches that
    /// land on it, so every tap here goes to a point at least 45 pt across or 25 pt down from the earlier ones.
    @Test("describe-ui --point, coordinate taps at centre, delayed and edge points, then a label tap on the back button")
    func tapScreen() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("tap-test", readyID: "tap-test-screen")

        // describe-ui --point at the back button returns that one leaf element with its tree frame.
        let button = try #require(UIStateParser.findElement(in: state, withIdentifier: "BackButton"))
        let backFrame = try app.core.frame(of: button)
        let output = try await app.run(["describe-ui", "--point",
            "\(backFrame.x + backFrame.width / 2),\(backFrame.y + backFrame.height / 2)"])
        let roots = try UIStateParser.parseDescribeUIRoots(output)
        let element = try #require(roots.first)
        try #require(roots.count == 1 && element.identifier == "BackButton" && element.type == "Button")
        try #require(element.label.map(Self.backButtonLabels.contains) == true
            && element.roleDescription == "back button" && element.enabled == true)
        let pointFrame = try #require(element.frame)
        try #require(pointFrame.x == backFrame.x && pointFrame.y == backFrame.y
            && pointFrame.width == backFrame.width && pointFrame.height == backFrame.height)
        try #require(element.children?.isEmpty == true)

        // Coordinate taps land at their points, one of them after pre and post delays.
        let area = try app.frame("tap-test-screen", in: state)
        let points = [(0.3, 0.5), (0.5, 0.6), (0.7, 0.7)].map { app.core.point(in: area, x: $0.0, y: $0.1) }
        for (index, point) in points.enumerated() {
            try await app.run(["tap", "-x", String(point.x), "-y", String(point.y)])
            try await app.waitForTap(count: index + 1, at: point)
        }
        let delayed = app.core.point(in: area, x: 0.5, y: 0.8)
        let elapsed = try await app.timed(["tap", "-x", String(delayed.x), "-y", String(delayed.y),
            "--pre-delay", "0.5", "--post-delay", "0.5"])
        try #require(elapsed >= 1, "The pre and post delays took \(elapsed) seconds.")
        try await app.waitForTap(count: 4, at: delayed)

        // Four points 8 pt inside the app's left, right and bottom edges.
        let inset = 8.0
        let edges = [
            (area.x + inset, area.y + area.height * 0.6), (area.x + area.width - inset, area.y + area.height * 0.6),
            (area.x + area.width * 0.3, area.y + area.height - inset),
            (area.x + area.width - inset, area.y + area.height - inset),
        ].map { (x: Int($0.0.rounded()), y: Int($0.1.rounded())) }
        for (index, point) in edges.enumerated() {
            try await app.run(["tap", "-x", String(point.x), "-y", String(point.y)])
            try await app.waitForTap(count: 5 + index, at: point)
        }

        // A label tap on the navigation back button returns to the menu.
        let label = try #require(button.label)
        try #require(Self.backButtonLabels.contains(label), "Unexpected back button label \(label).")
        try await app.run(["tap", "--label", label])
        try await app.waitForMenu()
    }

    @Test("A SwiftUI TabView exposes radio-button tabs and a label tap selects one")
    func tabView() async throws {
        let app = try OrdinaryPlaygroundSession()
        // The screen's identifier covers its text elements, so read the state from labels.
        let state = try await app.open("tab-view-test", readyID: "tab-view-test-screen")
        try #require(UIStateParser.findElementByLabel(in: state, label: "Current Tab: Home") != nil)
        for label in ["Home", "Settings"] {
            let tab = try #require(UIStateParser.findElementByLabel(in: state, label: label), "No \(label) tab.")
            try #require(tab.type == "RadioButton" && tab.frame != nil)
        }
        let settings = app.core.elements(in: state).filter { $0.label == "Settings" && $0.type == "RadioButton" }
        if settings.count == 1 {
            try await app.run(["tap", "--label", "Settings", "--element-type", "RadioButton"])
        } else {
            // An iPad shows the tabs twice; a label tap refuses the ambiguous match before input.
            let refused = try await app.attempt(["tap", "--label", "Settings", "--element-type", "RadioButton"])
            try #require(refused.exitCode != 0 && refused.output.contains("Multiple (\(settings.count)) accessibility elements matched"),
                "An ambiguous label tap was not refused: \(refused.output)")
            let center = app.core.point(in: try app.core.frame(of: settings[0]), x: 0.5, y: 0.5)
            try await app.run(["tap", "-x", String(center.x), "-y", String(center.y)])
        }
        try await app.waitForLabel("Current Tab: Settings")
    }

    @Test("A toolbar segmented picker's label tap selects a segment; its generated back button returns to the menu")
    func toolbarPicker() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("toolbar-picker-test", readyID: "toolbar-picker-test-body")
        try #require(app.core.value("toolbar-picker-test-state", in: state) == "All")
        for label in ["All", "Unread", "Read"] {
            try #require(UIStateParser.findElementByLabel(in: state, label: label)?.type == "RadioButton")
        }
        try #require(UIStateParser.findElement(in: state, withIdentifier: "BackButton")?.type == "Button")
        try await app.run(["tap", "--label", "Unread", "--element-type", "RadioButton"])
        try await app.core.waitForValue("toolbar-picker-test-state", equals: "Unread")
        try await app.run(["tap", "--id", "BackButton"])
        try await app.waitForMenu()
    }

    @Test("SwiftUI and UIKit switches change by identifier both ways, by label, and by a physical coordinate tap")
    func switches() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("switch-test", readyID: "uikit-weather-alerts-switch")
        // An identifier tap with the element type describe-ui reports turns each switch on, then off again.
        for kind in ["swiftui", "uikit"] {
            let switchID = "\(kind)-weather-alerts-switch", stateID = "\(kind)-weather-alerts-state"
            let switchType = try app.core.element(switchID, in: state).type
            try #require(app.core.value(stateID, in: state) == "Off")
            for expected in ["On", "Off"] {
                try await app.run(["tap", "--id", switchID, "--element-type", switchType])
                try await app.core.waitForValue(stateID, equals: expected)
            }
        }
        // A label tap with no element type turns each switch on.
        for kind in ["SwiftUI", "UIKit"] {
            try await app.run(["tap", "--label", "\(kind) Weather Alerts"])
            try await app.core.waitForValue("\(kind.lowercased())-weather-alerts-state", equals: "On")
        }
        // A physical coordinate tap at the UIKit switch's centre turns it off again.
        let frame = try app.frame("uikit-weather-alerts-switch", in: try await app.core.state())
        let center = app.core.point(in: frame, x: 0.5, y: 0.5)
        try await app.run(["tap", "-x", String(center.x), "-y", String(center.y), "--tap-style", "physical"])
        try await app.core.waitForValue("uikit-weather-alerts-state", equals: "Off")
        // A plain coordinate tap flips it too: it rests on the screen for a moment. Lifted in the
        // frame it went down in, the switch ignored it about five times in six.
        try await app.run(["tap", "-x", String(center.x), "-y", String(center.y)])
        try await app.core.waitForValue("uikit-weather-alerts-state", equals: "On")
    }

    @Test("A discovered button is tapped by identifier; a slider found by its label reaches both ends and two interior values")
    func sliderScreen() async throws {
        let app = try OrdinaryPlaygroundSession()
        let initial = try await app.open("slider-value-test", readyID: "slider-value-slider")
        let button = try app.core.element("slider-value-button", in: initial)
        try #require(button.type == "Button")
        _ = try app.core.frame(of: button)
        try #require(app.core.value("slider-value-state", in: initial) == "Initial")
        try await app.run(["tap", "--id", "slider-value-button"])
        try await app.core.waitForValue("slider-value-state", equals: "Tapped")

        for percent in [0.0, 1.5, 100.0, 78.25] {
            try await app.run(["slider", "--label", "Slider Value Slider", "--value", String(percent), "--element-type", "Slider"])
            _ = try await app.core.waitFor("slider at \(percent)% in AX and app state") { state in
                guard let exact = app.core.value("slider-exact-value-state", in: state).flatMap(Double.init),
                      let shown = app.core.value("slider-percent-state", in: state).flatMap(Double.init),
                      let axText = app.core.value("slider-value-slider", in: state),
                      let ax = app.core.sliderPercent(axText) else { return false }
                return abs(exact * 100 - percent) <= 0.07 && abs(shown - percent) <= 0.07 && abs(ax - percent) <= 0.07
            }
        }
    }

    /// One Swipe Test launch. The screen leaves markers at each swipe's ends and middle, and a marker
    /// takes the touches that start on it, so each swipe starts well away from the earlier ones.
    @Test("Swipes in four directions report their direction, both points and their duration")
    func swipes() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("swipe-test", readyID: "swipe-count")
        try #require(app.core.value("swipe-count", in: state) == "0")
        let frame = try app.core.frame(of: state)
        let swipes: [(direction: String, from: (Double, Double), to: (Double, Double))] = [
            ("Right", (0.15, 0.3), (0.55, 0.3)), ("Left", (0.85, 0.45), (0.45, 0.45)),
            ("Down", (0.25, 0.38), (0.25, 0.62)), ("Up", (0.7, 0.62), (0.7, 0.42)),
        ]
        for (index, swipe) in swipes.enumerated() {
            let start = app.core.point(in: frame, x: swipe.from.0, y: swipe.from.1)
            let end = app.core.point(in: frame, x: swipe.to.0, y: swipe.to.1)
            let elapsed = try await app.timed(["swipe", "--start-x", String(start.x), "--start-y", String(start.y),
                "--end-x", String(end.x), "--end-y", String(end.y), "--duration", "0.8"])
            try #require(elapsed >= 0.8, "The 0.8-second swipe took \(elapsed) seconds.")
            _ = try await app.core.waitFor("swipe \(index + 1), \(swipe.direction), from \(start) to \(end)") { state in
                app.core.value("swipe-count", in: state) == String(index + 1)
                    && app.core.label("last-swipe-direction", in: state) == "Direction: \(swipe.direction)"
                    && app.core.coordinate("last-swipe-start", in: state, isNear: start)
                    && app.core.coordinate("last-swipe-end", in: state, isNear: end)
            }
        }
    }

    @Test("Scroll presets are recognised in each direction, with duration and delays")
    func scrollPresets() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("gesture-presets", readyID: "gesture-presets-screen")
        for (index, name) in ["scroll-up", "scroll-down", "scroll-left", "scroll-right"].enumerated() {
            var arguments = ["gesture", name]
            var minimum = 0.0
            if name == "scroll-up" { arguments += ["--duration", "1.5"]; minimum = 1.5 }
            if name == "scroll-down" { arguments += ["--pre-delay", "0.5", "--post-delay", "0.5"]; minimum = 1 }
            let elapsed = try await app.timed(arguments)
            try #require(elapsed >= minimum, "\(arguments) took \(elapsed) seconds.")
            // The screen's identifier covers its text elements, so read the gesture from labels.
            _ = try await app.core.waitFor("gesture \(index + 1), \(name)") { state in
                UIStateParser.findElementByLabel(in: state, label: "Latest Gesture: \(name)") != nil
                    && UIStateParser.findElementByLabel(in: state, label: "Detected: \(index + 1)") != nil
            }
        }
    }

    @Test("The left and right edge presets are recognised by the screen-edge recognisers")
    func screenEdgePresets() async throws {
        try await checkScreenEdgePresets()
    }

    /// One Touch Control launch. The screen leaves a marker at every touch event and a marker takes the
    /// touches that start on it, so each touch starts at least 55 pt across or 25 pt down from earlier ones.
    @Test("A drag, a moved held touch and a held long press report their points on the Touch Control screen")
    func touchScreen() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("touch-control", readyID: "touch-event-count")
        try #require(app.core.value("touch-event-count", in: state) == "0")
        let frame = try app.frame("touch-control-screen", in: state)

        // drag sends a touch-down at its start, movement along the path and a release at its end.
        let start = app.core.point(in: frame, x: 0.25, y: 0.45), end = app.core.point(in: frame, x: 0.25, y: 0.7)
        try await app.run(["drag", "--start-x", String(start.x), "--start-y", String(start.y),
            "--end-x", String(end.x), "--end-y", String(end.y), "--duration", "0.4", "--steps", "12"])
        _ = try await app.core.waitFor("drag start \(start), movement and release \(end)") { state in
            let points = app.core.elements(in: state).compactMap { element -> (x: Int, y: Int)? in
                guard let value = element.value, value.hasPrefix("down:") else { return nil }
                return CoordinateParser.parseNamedCoordinates(from: value)
            }
            let hasStart = points.contains { app.core.isNear($0, start) }
            let hasMovement = points.contains { abs($0.x - start.x) <= 2 && $0.y > start.y + 5 && $0.y < end.y - 5 }
            return hasStart && hasMovement && app.core.coordinate("last-touch-up-coordinates", in: state, isNear: end)
        }

        // A touch down, a second down at another point (moving the held contact) and an up there.
        let moveStart = app.core.point(in: frame, x: 0.62, y: 0.45), moveEnd = app.core.point(in: frame, x: 0.85, y: 0.6)
        try await app.run(["touch", "-x", String(moveStart.x), "-y", String(moveStart.y), "--down"])
        try await app.waitForCoordinate("last-touch-down-coordinates", near: moveStart)
        try await app.run(["touch", "-x", String(moveEnd.x), "-y", String(moveEnd.y), "--down"])
        try await app.waitForCoordinate("last-touch-down-coordinates", near: moveEnd)
        try await app.run(["touch", "-x", String(moveEnd.x), "-y", String(moveEnd.y), "--up"])
        try await app.waitForCoordinate("last-touch-up-coordinates", near: moveEnd)

        // A held touch with --delay is one more long press at its point. The moved touch above can be
        // held long enough to count as one too, so count from here.
        let current = try await app.core.state()
        let pressesBefore = try #require(app.core.value("long-press-count", in: current).flatMap { Int($0) })
        let point = app.core.point(in: frame, x: 0.55, y: 0.8)
        let elapsed = try await app.timed(["touch", "-x", String(point.x), "-y", String(point.y), "--down", "--up", "--delay", "1"])
        try #require(elapsed >= 1, "The 1-second hold took \(elapsed) seconds.")
        try await app.core.waitForValue("long-press-count", equals: String(pressesBefore + 1))
        // The app records a long press before its first drag change at the view's centre, so
        // the touch coordinates, not the long-press coordinates, show where the hold was.
        try await app.waitForCoordinate("last-touch-down-coordinates", near: point)
        try await app.waitForCoordinate("last-touch-up-coordinates", near: point)
    }

    @Test("An alert's destructive button is found and tapped by its label")
    func alert() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("alert-test", readyID: "alert-test-show-alert")
        try await app.run(["tap", "--id", "alert-test-show-alert"])
        let state = try await app.waitForPresented { UIStateParser.findElementByLabel(in: $0, label: "Delete Draft?") != nil }
        try #require(UIStateParser.findElementByLabel(in: state, label: "Delete")?.type == "Button")
        try await app.run(["tap", "--label", "Delete", "--element-type", "Button"])
        try await app.core.waitForValue("alert-test-state", equals: "Deleted")
    }

    @Test("A sheet's buttons run its action and close it")
    func sheet() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("sheet-test", readyID: "sheet-test-open-sheet")
        try await app.run(["tap", "--id", "sheet-test-open-sheet"])
        _ = try await app.waitForPresented { UIStateParser.findElementByLabel(in: $0, label: "Run Sheet Action") != nil }
        try await app.run(["tap", "--label", "Run Sheet Action", "--element-type", "Button"])
        try await app.core.waitForValue("sheet-test-state", equals: "Sheet action tapped")
        try await app.run(["tap", "--label", "Close Sheet", "--element-type", "Button"])
        _ = try await app.core.waitFor("the sheet to close") { UIStateParser.findElementByLabel(in: $0, label: "Run Sheet Action") == nil }
    }

    @Test("A long press opens a context menu and its action is tapped by label")
    func contextMenu() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("context-menu-test", readyID: "context-menu-test-target")
        let point = app.core.point(in: try app.frame("context-menu-test-target", in: state), x: 0.5, y: 0.5)
        try await app.run(["touch", "-x", String(point.x), "-y", String(point.y), "--down", "--up", "--delay", "1"])
        _ = try await app.waitForPresented { UIStateParser.findElementByLabel(in: $0, label: "Favorite") != nil }
        try await app.run(["tap", "--label", "Favorite"])
        try await app.core.waitForValue("context-menu-test-state", equals: "Favorited")
    }

    @Test("A modal flow's navigation link and nested button are tapped by identifier")
    func modalNavigation() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("modal-navigation-test", readyID: "modal-navigation-test-open")
        try await app.run(["tap", "--id", "modal-navigation-test-open"])
        _ = try await app.waitForPresented { UIStateParser.findElement(in: $0, withIdentifier: "modal-navigation-test-detail-link") != nil }
        try await app.run(["tap", "--id", "modal-navigation-test-detail-link"])
        _ = try await app.waitForPresented { UIStateParser.findElement(in: $0, withIdentifier: "modal-navigation-test-complete") != nil }
        try await app.run(["tap", "--id", "modal-navigation-test-complete"])
        try await app.core.waitForValue("modal-navigation-test-state", equals: "Completed")
    }
}

/// Batches of plain steps: sources, failure handling, the accessibility cache and waits.
@Suite("Playground Ordinary Batch E2E", .serialized, .enabled(if: isOrdinaryPlaygroundE2EEnabled))
struct PlaygroundOrdinaryBatchTests {
    /// One Tap Test launch. Each source taps its own row: the screen leaves a marker at every tap and a
    /// marker takes the touches that land on it.
    @Test("Steps from --step, --file and --stdin run in order")
    func sources() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("tap-test", readyID: "tap-test-screen")
        let area = try app.frame("tap-test-screen", in: state)
        for (index, source) in ["step", "file", "stdin"].enumerated() {
            let row = 0.45 + 0.15 * Double(index)
            let first = app.core.point(in: area, x: 0.3, y: row), second = app.core.point(in: area, x: 0.7, y: row + 0.05)
            let steps = ["tap -x \(first.x) -y \(first.y)", "sleep 0.2", "tap -x \(second.x) -y \(second.y)"]
            switch source {
            case "step":
                try await app.run(["batch"] + steps.flatMap { ["--step", $0] })
            case "file":
                let file = try app.artifact("batch-steps.txt")
                try steps.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
                try await app.run(["batch", "--file", file.path])
            default:
                let result = try await app.attempt(["batch", "--stdin"], input: steps.joined(separator: "\n") + "\n")
                try #require(result.exitCode == 0, "batch --stdin failed: \(result.output)")
            }
            try await app.waitForTap(count: 2 * (index + 1), at: second)
        }
    }

    /// The State Target appears when the trigger is tapped and stays, so a launch can show the
    /// per-batch miss only once; the delayed target hides again on every trigger.
    @Test("A per-batch cache misses an element that appears mid-batch; without a wait a delayed element's step fails")
    func cacheMissAndNoWait() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("batch-test", readyID: "batch-test-screen")
        let missed = try await app.attempt(["batch", "--ax-cache", "perBatch", "--step", "tap --label 'Trigger State Change'",
            "--step", "tap --label 'State Target'"])
        try #require(missed.exitCode != 0 && missed.output.contains("Step 2 failed:"), "Unexpected batch result: \(missed.output)")
        let state = try await app.core.state()
        try #require(UIStateParser.findElementByLabel(in: state, label: "Current State: State target tapped") == nil)

        let unwaited = try await app.attempt(["batch", "--ax-cache", "perStep", "--wait-timeout", "0", "--poll-interval", "0.1",
            "--step", "tap --label 'Trigger Delayed Element'", "--step", "tap --label 'Delayed Target'"])
        try #require(unwaited.exitCode != 0 && unwaited.output.contains("Step 2 failed:"), "Unexpected batch result: \(unwaited.output)")
    }

    /// The wait runs first, while the delayed target has never been shown, so the per-batch tree read
    /// before the trigger cannot hold it. The State Target is still hidden for the per-step check.
    @Test("--wait-timeout waits for a delayed element; --continue-on-error runs the later steps, which a per-step cache finds")
    func waitAndContinueOnError() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("batch-test", readyID: "batch-test-screen")
        let waited = try await app.attempt(["batch", "--wait-timeout", "5", "--poll-interval", "0.1",
            "--step", "tap --label 'Trigger Delayed Element'", "--step", "tap --label 'Delayed Target'"])
        try #require(waited.exitCode == 0, "batch failed: \(waited.output)")
        try await app.waitForLabel("Current State: Delayed target tapped")

        // No wait here: the per-step tree read alone finds the target that the trigger reveals.
        let result = try await app.attempt(["batch", "--continue-on-error", "--ax-cache", "perStep",
            "--step", "unknown-command", "--step", "tap --label 'Trigger State Change'", "--step", "tap --label 'State Target'"])
        try #require(result.exitCode != 0 && result.output.contains("Batch completed with 1 failure(s):")
            && result.output.contains("unknown-command"), "Unexpected batch result: \(result.output)")
        try await app.waitForLabel("Current State: State target tapped")
    }

    @Test("A login flow with typing and a loading transition completes with a wait")
    func loginFlow() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("batch-login-flow", readyID: "batch-login-screen")
        let steps = ["type 'cam@example.com'", "tap --label Continue", "type 'supersecret'", "tap --label 'Sign In'",
                     "tap --label 'Open Settings'", "tap --label 'Toggle Preference'"]
        let result = try await app.attempt(["batch", "--ax-cache", "perStep", "--wait-timeout", "6",
            "--poll-interval", "0.1"] + steps.flatMap { ["--step", $0] })
        try #require(result.exitCode == 0, "batch failed: \(result.output)")
        try await app.waitForLabel("Current Screen: Settings")
        try await app.waitForLabel("Settings Opened")
    }

    @Test("Label steps toggle both switches; a step's tap style overrides the batch's")
    func switchesAndTapStyle() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("switch-test", readyID: "uikit-weather-alerts-switch")
        try await app.run(["batch", "--ax-cache", "perStep", "--step", "tap --label 'SwiftUI Weather Alerts'",
            "--step", "tap --label 'UIKit Weather Alerts'"])
        try await app.core.waitForValue("swiftui-weather-alerts-state", equals: "On")
        try await app.core.waitForValue("uikit-weather-alerts-state", equals: "On")
        try await app.run(["batch", "--tap-style", "simulator", "--step", "tap --label 'SwiftUI Weather Alerts' --tap-style automatic"])
        try await app.core.waitForValue("swiftui-weather-alerts-state", equals: "Off")
    }
}

struct OrdinaryPlaygroundSession {
    let core: CorePlaygroundSession
    let udid: String
    let axe: String

    init() throws {
        core = try CorePlaygroundSession()
        udid = core.simulatorUDID
        axe = try TestHelpers.getAxePath()
    }

    /// Opens a fresh screen and waits until its accessibility tree stops changing: on iOS 27.2 a new
    /// app handles touches late for a few seconds after the first read.
    func open(_ screen: String, readyID: String) async throws -> UIElement {
        _ = try await core.open(screen, readyID: readyID)
        try await TestHelpers.waitForSettledAccessibility(simulatorUDID: udid, description: "screen \(screen)")
        return try await core.state()
    }

    @discardableResult
    func run(_ arguments: [String]) async throws -> String { try await core.run(arguments) }

    /// Runs a command that may fail, optionally with text on standard input.
    func attempt(_ arguments: [String], input: String? = nil, timeout: TimeInterval = 60) async throws -> CommandOutput {
        var command = ([axe] + arguments + ["--udid", udid]).map(shellQuote).joined(separator: " ")
        if let input { command = "printf '%s' " + shellQuote(input) + " | " + command }
        let result = try await CommandRunner.run(command, allowFailure: true, timeout: timeout)
        return CommandOutput(output: result.output, exitCode: result.exitCode)
    }

    func timed(_ arguments: [String]) async throws -> TimeInterval {
        let started = Date()
        try await run(arguments)
        return Date().timeIntervalSince(started)
    }

    func frame(_ identifier: String, in state: UIElement) throws -> UIElement.Frame {
        try core.frame(of: core.element(identifier, in: state))
    }

    func artifact(_ name: String) throws -> URL {
        let root = ProcessInfo.processInfo.environment["AXE_E2E_ARTIFACT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let directory = root.appendingPathComponent("ordinary-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    func waitForLabel(_ label: String) async throws {
        _ = try await core.waitFor("label '\(label)'") { UIStateParser.findElementByLabel(in: $0, label: label) != nil }
    }

    func waitForMenu() async throws {
        _ = try await core.waitFor("the Playground menu") { state in
            UIStateParser.findElementContainingLabel(in: state, containing: "Touch & Gestures") != nil
                && UIStateParser.findElement(in: state, withIdentifier: "tap-test-screen") == nil
                && UIStateParser.findElement(in: state, withIdentifier: "toolbar-picker-test-body") == nil
        }
    }

    func waitForTap(count: Int, at point: (x: Int, y: Int)) async throws {
        // The Tap Test screen's identifier covers its text elements, so read its labels.
        _ = try await core.waitFor("tap \(count) at \(point)") { state in
            guard UIStateParser.findElementByLabel(in: state, label: "Tap Count: \(count)") != nil,
                  let location = UIStateParser.findElementContainingLabel(in: state, containing: "Tap Location: ")?.value,
                  let tapped = Self.point(location) else { return false }
            return core.isNear(tapped, point)
        }
    }

    func waitForCoordinate(_ identifier: String, near point: (x: Int, y: Int)) async throws {
        _ = try await core.waitFor("\(identifier) near \(point)") { state in
            UIStateParser.findElement(in: state, withIdentifier: identifier)?.value.flatMap(Self.point)
                .map { core.isNear($0, point) } ?? false
        }
    }

    /// Reads `x:N,y:N`. The app formats numbers with grouping, so an iPad point can read `y:1,105`.
    static func point(_ value: String) -> (x: Int, y: Int)? {
        guard let range = value.range(of: ",y:"), value.hasPrefix("x:"),
              let x = Int(value[value.index(value.startIndex, offsetBy: 2)..<range.lowerBound].replacingOccurrences(of: ",", with: "")),
              let y = Int(value[range.upperBound...].replacingOccurrences(of: ",", with: "")) else { return nil }
        return (x, y)
    }

    /// A presented alert, sheet or menu is in the tree at its final frame while it still animates
    /// in, and a tap then is ignored. Wait for the element, then for two identical screenshots.
    func waitForPresented(_ matches: (UIElement) -> Bool) async throws -> UIElement {
        let state = try await core.waitFor("the presented content", matches: matches)
        let first = try artifact("still-a.png"), second = try artifact("still-b.png")
        var previous: Data?
        let deadline = Date().addingTimeInterval(10)
        repeat {
            let url = previous == nil ? first : second
            try? FileManager.default.removeItem(at: url)
            try await run(["screenshot", "--output", url.path])
            let current = try Data(contentsOf: url)
            if let previous, previous == current { return try await core.state() }
            previous = current
            try await Task.sleep(nanoseconds: 150_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("The screen did not stop changing after presenting: \(state.type)")
    }
}

func checkScreenEdgePresets(inputOptions: [String] = []) async throws {
    let app = try OrdinaryPlaygroundSession()
    _ = try await app.open("gesture-presets", readyID: "gesture-presets-screen")
    for edge in ["left", "right"] {
        try await app.run(["gesture", "swipe-from-\(edge)-edge"] + inputOptions)
        // Read Recent, not Latest: the same stroke also registers as a drag.
        try await app.waitForLabel("edge-\(edge)")
    }
}
