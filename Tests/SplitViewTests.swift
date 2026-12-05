import ArgumentParser
import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

@Suite("Split view strokes")
struct SplitViewStrokeTests {
    private static let duo = CGSize(width: 951, height: 669)

    @Test("Snapping to a side starts on the bottom edge, rests in the middle and ends at that side")
    func snap() {
        let left = SplitViewStroke.snap(toLeft: true, in: Self.duo)
        #expect(left.fromBottomEdge)
        #expect(left.samples.first?.point == CGPoint(x: 475.5, y: 668))
        #expect(left.samples.first?.time == 0)
        // The stroke that worked on the simulator: up in 0.5 s, 0.5 s at rest, 0.65 s across, 0.6 s at rest.
        #expect(left.samples.map(\.time) == [0, 0.5, 1.0, 1.65, 2.25])
        #expect(left.samples[1].point == left.samples[2].point)
        #expect(left.samples[3].point == left.samples[4].point)
        #expect((left.samples.last?.point.x ?? 100) < 40)
        let right = SplitViewStroke.snap(toLeft: false, in: Self.duo)
        #expect((right.samples.last?.point.x ?? 0) > 911)
        #expect(right.samples[1].point == left.samples[1].point)
    }

    @Test("A stroke is sampled about every 16 ms, keeps its rests and ends on its last point")
    func steps() {
        let stroke = SplitViewStroke(samples: [
            .init(point: CGPoint(x: 0, y: 0), time: 0),
            .init(point: CGPoint(x: 100, y: 0), time: 0.16),
            .init(point: CGPoint(x: 100, y: 0), time: 0.66),
        ], fromBottomEdge: false)
        let steps = stroke.steps
        #expect(steps.first?.point == .zero)
        #expect(steps.last?.point == CGPoint(x: 100, y: 0))
        #expect(steps.last?.delayAfter == 0)
        #expect(abs(steps.reduce(0) { $0 + $1.delayAfter } - 0.66) < 0.001)
        #expect(steps.allSatisfy { $0.delayAfter <= 0.0161 })
        // The moving part advances by equal amounts.
        #expect(abs(steps[1].point.x - 10) < 0.001)
    }

    @Test("A typed stroke needs points in time order from zero")
    func parse() throws {
        let stroke = try SplitViewStroke.parse("475,668@0 475,360@0.5 30,340@1.2", fromBottomEdge: true)
        #expect(stroke.samples.count == 3)
        #expect(stroke.samples[2].point == CGPoint(x: 30, y: 340))
        #expect(throws: (any Error).self) { try SplitViewStroke.parse("475,668@0", fromBottomEdge: true) }
        #expect(throws: (any Error).self) { try SplitViewStroke.parse("475,668@0.1 30,340@1", fromBottomEdge: true) }
        #expect(throws: (any Error).self) { try SplitViewStroke.parse("475,668@0 30,340@1 40,340@0.5", fromBottomEdge: true) }
        #expect(throws: (any Error).self) { try SplitViewStroke.parse("475@0 30,340@1", fromBottomEdge: true) }
    }

    @Test("The command takes its actions, and a side only where one is needed")
    func arguments() throws {
        for arguments in [["left"], ["right"], ["swap"], ["pin"], ["unpin"], ["status"], ["home", "right"], ["full", "left"]] {
            #expect(throws: Never.self) { try SplitView.parse(arguments + ["--udid", "x"]) }
        }
        for arguments in [["home"], ["full"], ["left", "right"], ["swap", "left"], ["middle"], ["full", "top"]] {
            #expect(throws: (any Error).self) { try SplitView.parse(arguments + ["--udid", "x"]) }
        }
    }

    /// The divider as the iPhone Duo simulator reported it with Settings left and Reminders right.
    private static let actions = ["Full Screen Settings", "Full Screen Reminders", "Dismiss Settings", "Dismiss Reminders",
                                  "Swap Positions", "Pin Apps", "Switch Left", "Switch Right"]

    @Test("The divider's value and actions give the pinned state and the app in each half")
    func state() {
        let separate = SplitViewState(value: "Not Pinned", actions: Self.actions, loneAppOnLeft: true)
        #expect(separate.split && !separate.pinned)
        #expect(separate.left == "Settings" && separate.right == "Reminders")
        #expect(separate.textLines == ["Split view: Settings | Reminders"])
        let pinned = SplitViewState(value: "Pinned", actions: Self.actions.map { $0 == "Pin Apps" ? "Unpin Apps" : $0 },
                                    loneAppOnLeft: false)
        #expect(pinned.pinned && pinned.left == "Settings")
        #expect(pinned.textLines == ["Split view: Settings | Reminders (pinned)"])
        #expect(SplitViewState.none.textLines == ["No split view"])
        // The home screen in one half: the divider names one app, and the caller says which half it is in.
        let one = ["Full Screen Settings", "Dismiss Settings", "Swap Positions", "Pin Apps"]
        #expect(SplitViewState.appCount(in: one) == 1)
        #expect(SplitViewState(value: "Not Pinned", actions: one, loneAppOnLeft: true).textLines == ["Split view: Settings | home screen"])
        let onRight = SplitViewState(value: "Not Pinned", actions: one, loneAppOnLeft: false)
        #expect(onRight.left == nil && onRight.right == "Settings")
        #expect(onRight.textLines == ["Split view: home screen | Settings"])
    }

    @Test("Each action maps to the divider action that does it")
    func dividerActions() throws {
        let separate = SplitViewState(value: "Not Pinned", actions: Self.actions, loneAppOnLeft: true)
        let pinned = SplitViewState(value: "Pinned", actions: Self.actions, loneAppOnLeft: true)
        func action(_ arguments: [String], in state: SplitViewState) throws -> String? {
            try SplitView.parse(arguments + ["--udid", "x"]).dividerAction(in: state)
        }
        #expect(try action(["swap"], in: separate) == "Swap Positions")
        #expect(try action(["full", "left"], in: separate) == "Full Screen Settings")
        #expect(try action(["full", "right"], in: separate) == "Full Screen Reminders")
        #expect(try action(["home", "right"], in: separate) == "Dismiss Reminders")
        #expect(try action(["pin"], in: separate) == "Pin Apps")
        #expect(try action(["unpin"], in: pinned) == "Unpin Apps")
        // Already in the asked state: nothing to do.
        #expect(try action(["pin"], in: pinned) == nil)
        #expect(try action(["unpin"], in: separate) == nil)
        // An app alone in the right half is the right one, and the left half has none.
        let onRight = SplitViewState(value: "Not Pinned", actions: ["Full Screen Settings", "Swap Positions"], loneAppOnLeft: false)
        #expect(try action(["full", "right"], in: onRight) == "Full Screen Settings")
        #expect(throws: (any Error).self) { try action(["full", "left"], in: onRight) }
    }

    @Test("With the home screen in one half the gestures a person uses replace the divider's actions")
    func loneApp() throws {
        let size = CGSize(width: 951, height: 669)
        let onRight = SplitViewState(value: nil, actions: ["Full Screen Reminders", "Dismiss Reminders", "Swap Positions"], loneAppOnLeft: false)
        func stroke(_ arguments: [String], in state: SplitViewState) throws -> SplitViewStroke? {
            try SplitView.parse(arguments + ["--udid", "x"]).loneAppStroke(in: state, size: size)
        }
        // Full screen: the bar goes to the edge away from the app. Measured on the simulator.
        let full = try #require(try stroke(["full", "right"], in: onRight))
        #expect(!full.fromBottomEdge)
        #expect(full.samples.first?.point == CGPoint(x: 475.5, y: 334.5))
        #expect(full.samples.last?.point.x == 6)
        // Home: a quick swipe up from the bottom edge of the app's half.
        let home = try #require(try stroke(["home", "right"], in: onRight))
        #expect(home.fromBottomEdge)
        #expect(home.samples.allSatisfy { $0.point.x > 482 })
        #expect((home.samples.last?.time ?? 1) <= 0.4)
        // Swap: the home gesture from the app's half carried to the other side.
        let swap = try #require(try stroke(["swap"], in: onRight))
        #expect(swap.fromBottomEdge)
        #expect((swap.samples.first?.point.x ?? 0) > 482)
        #expect((swap.samples.last?.point.x ?? 100) < 40)
        // The half with no app cannot be made full screen or sent home, and one app cannot be pinned.
        #expect(throws: (any Error).self) { try stroke(["full", "left"], in: onRight) }
        #expect(throws: (any Error).self) { try stroke(["home", "left"], in: onRight) }
        #expect(throws: (any Error).self) { try stroke(["pin"], in: onRight) }
        // An app in each half: the divider's actions do it.
        let both = SplitViewState(value: "Not Pinned", actions: Self.actions, loneAppOnLeft: true)
        #expect(try stroke(["swap"], in: both) == nil)
        #expect(try stroke(["full", "left"], in: both) == nil)
    }

    @Test("An action is done when the screen shows what it asked for")
    func done() throws {
        let before = SplitViewState(value: "Not Pinned", actions: Self.actions, loneAppOnLeft: true)
        let swapped = SplitViewState(value: "Not Pinned", actions: ["Full Screen Reminders", "Full Screen Settings"], loneAppOnLeft: true)
        func command(_ arguments: [String]) throws -> SplitView { try SplitView.parse(arguments + ["--udid", "x"]) }
        // The divider is gone while the halves change places.
        #expect(try !command(["swap"]).isDone(.none, from: before))
        #expect(try !command(["swap"]).isDone(before, from: before))
        #expect(try command(["swap"]).isDone(swapped, from: before))
        #expect(try command(["full", "left"]).isDone(.none, from: before))
        #expect(try !command(["full", "left"]).isDone(before, from: before))
        let rightHome = SplitViewState(value: "Not Pinned", actions: ["Full Screen Settings"], loneAppOnLeft: true)
        #expect(try command(["home", "right"]).isDone(rightHome, from: before))
        #expect(try !command(["home", "left"]).isDone(rightHome, from: before))
        #expect(try command(["left"]).isDone(rightHome, from: .none))
        #expect(try !command(["right"]).isDone(rightHome, from: .none))
        #expect(try !command(["left"]).isDone(.none, from: .none))
        let pinned = SplitViewState(value: "Pinned", actions: Self.actions, loneAppOnLeft: true)
        #expect(try command(["pin"]).isDone(pinned, from: before))
        #expect(try command(["unpin"]).isDone(before, from: pinned))
    }

    /// Reads that return the given states in turn, then the last one for good.
    @MainActor
    private final class Reads {
        private var states: [SplitViewState]
        private(set) var count = 0
        init(_ states: [SplitViewState]) { self.states = states }
        func next() -> SplitViewState {
            count += 1
            return states.count > 1 ? states.removeFirst() : states[0]
        }
    }

    @Test("A read that misses the divider just after a change does not refuse the next action")
    @MainActor
    func missedDividerRead() async throws {
        let both = SplitViewState(value: "Not Pinned", actions: Self.actions, loneAppOnLeft: true)
        let pinned = SplitViewState(value: "Pinned", actions: Self.actions, loneAppOnLeft: true)
        let reads = Reads([.none, both, pinned])
        var performed: [String] = []
        let after = try await SplitView.parse(["pin", "--udid", "x"]).run(confirmWithin: .seconds(1),
            state: { reads.next() }, perform: { performed.append($0) }, send: { _ = try $0(Self.duo) })
        #expect(after == pinned)
        #expect(performed == [SplitViewState.pin])
    }

    @Test("A screen that is not split is still refused, after reading it again for a second")
    @MainActor
    func notSplit() async throws {
        let reads = Reads([.none])
        await #expect(throws: CLIOutputFailure.self) {
            try await SplitView.parse(["pin", "--udid", "x"]).run(confirmWithin: .seconds(1),
                state: { reads.next() }, perform: { _ in Issue.record("Nothing should be performed.") },
                send: { _ = try $0(Self.duo) })
        }
        // One read, then one about every 150 ms for a second.
        #expect((2...8).contains(reads.count))
    }
}

@Suite("Split view on an iPad")
struct SplitViewPadTests {
    private static let screen = CGSize(width: 820, height: 1180)
    private static func window(_ name: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> PadWindow {
        PadWindow(name: name, frame: CGRect(x: x, y: y, width: width, height: height))
    }

    @Test("Tiled windows are a split view; a filled or floating window is not")
    func state() {
        let left = Self.window("Playground", 0, 0, 405, 1057), right = Self.window("Settings", 415, 0, 405, 1057)
        #expect(PadWindow.state(of: [left, right], screen: Self.screen) == SplitViewState(left: "Playground", right: "Settings"))
        #expect(PadWindow.state(of: [right, left], screen: Self.screen) == SplitViewState(left: "Playground", right: "Settings"))
        #expect(PadWindow.state(of: [left], screen: Self.screen) == SplitViewState(left: "Playground", right: nil))
        #expect(PadWindow.state(of: [right], screen: Self.screen) == SplitViewState(left: nil, right: "Settings"))
        #expect(PadWindow.state(of: [Self.window("Playground", 0, 0, 820, 1180)], screen: Self.screen) == .none)
        #expect(PadWindow.state(of: [Self.window("Playground", 189, 153, 442, 760)], screen: Self.screen) == .none)
        #expect(PadWindow.state(of: [], screen: Self.screen) == .none)
        // Measured: Settings tiled left in front of the Playground, which fills the screen behind it.
        #expect(PadWindow.state(of: [left, Self.window("Settings", 0, 0, 820, 1180)], screen: Self.screen)
            == SplitViewState(left: "Playground", right: "Settings"))
    }

    @Test("A window set aside for the home screen is read from its card; a minimised window's card is not on screen")
    func windowsFromHomeScreen() throws {
        let roots = try JSONDecoder().decode([AccessibilityElement].self, from: Data("""
        [{"type": "Application", "AXLabel": " ", "frame": {"x": 0, "y": 0, "width": 820, "height": 1180}, "children": [
          {"type": "GenericElement", "AXLabel": "AxePlayground", "AXUniqueId": "card:com.example.Playground:sceneID:1",
           "frame": {"x": -261, "y": 114, "width": 303, "height": 824}},
          {"type": "GenericElement", "AXLabel": "Settings", "AXUniqueId": "card:com.apple.Preferences:sceneID:2",
           "frame": {"x": 415, "y": 0, "width": 405, "height": 1057}}]}]
        """.utf8))
        let windows = PadWindow.windows(in: roots, screen: Self.screen)
        #expect(windows == [Self.window("AxePlayground", -261, 114, 303, 824)])
        #expect(PadWindow.state(of: windows, screen: Self.screen) == SplitViewState(left: "AxePlayground", right: nil))
        // The same on the other side: 42 points of the window show at the right edge.
        #expect(PadWindow.state(of: [Self.window("AxePlayground", 778, 114, 303, 824)], screen: Self.screen)
            == SplitViewState(left: nil, right: "AxePlayground"))
    }

    @Test("Applications in the tree are windows at their frames")
    func windowsFromApplications() throws {
        let roots = try JSONDecoder().decode([AccessibilityElement].self, from: Data("""
        [{"type": "Application", "AXLabel": "AxePlayground", "frame": {"x": 0, "y": 0, "width": 405, "height": 1057}},
         {"type": "Application", "AXLabel": "Settings", "frame": {"x": 415, "y": 0, "width": 405, "height": 1057}},
         {"type": "Application", "frame": {"x": 0, "y": 0, "width": 0, "height": 0}}]
        """.utf8))
        #expect(PadWindow.windows(in: roots, screen: Self.screen)
            == [Self.window("AxePlayground", 0, 0, 405, 1057), Self.window("Settings", 415, 0, 405, 1057)])
        #expect(Self.window("Settings", 415, 0, 405, 1057).controlPoints == [CGPoint(x: 456, y: 54), CGPoint(x: 456, y: 32)])
    }

    @Test("A window set aside for the home screen is brought back by a tap on the strip still showing")
    func slidAsidePoint() {
        // Measured: the card of a window slid off the left side, 42 points of it on screen.
        #expect(Self.window("AxePlayground", -261, 114, 303, 824).slidAsidePoint(on: Self.screen) == CGPoint(x: 21, y: 526))
        #expect(Self.window("AxePlayground", 778, 114, 303, 824).slidAsidePoint(on: Self.screen) == CGPoint(x: 799, y: 526))
        // A window on screen needs no tap, and one wholly off screen offers nowhere to tap.
        #expect(Self.window("AxePlayground", 0, 0, 405, 1057).slidAsidePoint(on: Self.screen) == nil)
        #expect(Self.window("AxePlayground", -400, 114, 303, 824).slidAsidePoint(on: Self.screen) == nil)
    }
}


@Suite("Split view halves for a bound application")
struct SplitViewBoundApplicationTests {
    private static let display = CGSize(width: 951, height: 669)
    private static let right = CGPoint(x: 482, y: 0)

    @Test("The frontmost application has the left half, and the right when the home screen has the left")
    func halves() {
        // Measured on the iPhone Duo simulator: Playground 57759, Settings 57789, SpringBoard 57439.
        let (app, other, home): (Int32, Int32, Int32) = (57759, 57789, 57439)
        func halves(_ other: Int32?, _ leading: Int32?, _ trailing: Int32?) -> [Int32?] {
            let found = FBAXSplitView.halves(frontmost: app, other: other, springBoard: home, inLeading: leading, inTrailing: trailing)
            return [found.leading, found.trailing]
        }
        #expect(halves(other, app, other) == [app, other])
        // The home screen in a half: that half is nobody's.
        #expect(halves(nil, app, home) == [app, nil])
        #expect(halves(nil, home, app) == [nil, app])
        // A keyboard or a web page's process in the middle of a half settles nothing.
        #expect(halves(other, 999, other) == [app, other])
        #expect(halves(other, nil, nil) == [app, other])
        #expect(halves(nil, home, 999) == [nil, app])
        // The frontmost application found in the right half only is there, whatever the other half holds.
        #expect(halves(other, other, app) == [other, app])
        // Both halves showing the home screen hold no app.
        let none = FBAXSplitView.halves(frontmost: home, other: nil, springBoard: home, inLeading: home, inTrailing: home)
        #expect(none.leading == nil && none.trailing == nil)
    }

    @Test("A right-half frame moves to the half's corner; the app's own frame and an empty one stay")
    func placed() {
        let frame = CGRect(x: 20, y: 100, width: 200, height: 44)
        #expect(FBAXSplitView.placed(frame, inHalfAt: Self.right, display: Self.display) == CGRect(x: 502, y: 100, width: 200, height: 44))
        #expect(FBAXSplitView.placed(frame, inHalfAt: .zero, display: Self.display) == frame)
        let application = CGRect(origin: .zero, size: Self.display)
        #expect(FBAXSplitView.placed(application, inHalfAt: Self.right, display: Self.display) == application)
        #expect(FBAXSplitView.placed(.zero, inHalfAt: Self.right, display: Self.display) == .zero)
        // A window that fills its half is not the application's frame.
        let window = CGRect(x: 0, y: 0, width: 469, height: 669)
        #expect(FBAXSplitView.placed(window, inHalfAt: Self.right, display: Self.display).minX == 482)
    }
}

@Suite("iPad window menus in landscape")
struct PadLandscapeFrameTests {
    private static let screen = CGSize(width: 1210, height: 834)

    @Test("A frame SpringBoard reports in portrait is turned to hold the point it was found at")
    func interfaceFrame() {
        // A menu item found at (300, 160) on a screen turned once: SpringBoard reports it in the 834 x 1210 panel.
        let portrait = CGRect(x: 140, y: 880, width: 40, height: 60)
        let found = PadWindow.interfaceFrame(portrait, holding: CGPoint(x: 300, y: 160), quarterTurns: 1, screen: Self.screen)
        #expect(found == CGRect(x: 270, y: 140, width: 60, height: 40))
        // Turned the other way the same portrait frame is elsewhere.
        let other = PadWindow.interfaceFrame(portrait, holding: CGPoint(x: 910, y: 674), quarterTurns: 3, screen: Self.screen)
        #expect(other == CGRect(x: 880, y: 654, width: 60, height: 40))
        // An app's frame already holds the point, and an upright screen turns nothing.
        let app = CGRect(x: 280, y: 150, width: 60, height: 40)
        #expect(PadWindow.interfaceFrame(app, holding: CGPoint(x: 300, y: 160), quarterTurns: 1, screen: Self.screen) == app)
        #expect(PadWindow.interfaceFrame(portrait, holding: CGPoint(x: 300, y: 160), quarterTurns: 0, screen: Self.screen) == portrait)
        // A frame that holds the point neither way is left as it came.
        #expect(PadWindow.interfaceFrame(portrait, holding: CGPoint(x: 5, y: 5), quarterTurns: 1, screen: Self.screen) == portrait)
    }
}

@Suite("Rotating a one-screen simulator")
struct RotateOneScreenTests {
    @Test("A quarter turn goes the way Simulator's Rotate menu does; an iPhone skips upside-down portrait")
    func turned() throws {
        func turn(_ rotation: Int, left: Bool, pad: Bool) -> Int? { Rotate.turned(from: rotation, left: left, isPad: pad)?.rotation }
        #expect(turn(0, left: true, pad: true) == 90)
        #expect(turn(90, left: true, pad: true) == 180)
        #expect(turn(180, left: true, pad: true) == 270)
        #expect(turn(270, left: true, pad: true) == 0)
        #expect(turn(0, left: false, pad: true) == 270)
        #expect(turn(270, left: false, pad: true) == 180)
        #expect(turn(90, left: true, pad: false) == 270)
        #expect(turn(270, left: false, pad: false) == 90)
        #expect(turn(90, left: false, pad: false) == 0)
        #expect(Rotate.turned(from: 0, left: true, isPad: false)?.orientation == .landscapeLeft)
        #expect(Rotate.turned(from: 0, left: false, isPad: false)?.orientation == .landscapeRight)
        #expect(Rotate.turned(from: 90, left: false, isPad: true)?.orientation == .portrait)
    }
}

@Suite("Old scene windows")
struct OldSceneWindowTests {
    @Test("A window is an old scene's only when it was read whole and three lookups were answered from windows listed before it")
    func evidence() {
        #expect(FBAXSplitView.isOldSceneWindow(answersFromEarlierWindows: 3, readWhole: true))
        // The main window under PencilKit's tool options: every answer is from the picker's window, listed after it.
        #expect(!FBAXSplitView.isOldSceneWindow(answersFromEarlierWindows: 0, readWhole: true))
        // Two answers from an earlier window are what a control or two under another window gives.
        #expect(!FBAXSplitView.isOldSceneWindow(answersFromEarlierWindows: 2, readWhole: true))
        // An answer may belong to a part of the window that was not read.
        #expect(!FBAXSplitView.isOldSceneWindow(answersFromEarlierWindows: 6, readWhole: false))
    }

    @Test("Controls are looked up across a window, not only at its start")
    func spread() {
        let asked = (0..<FBAXSplitView.windowReadLimit).filter(FBAXSplitView.asksControl)
        #expect(asked == [0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144])
    }
}
