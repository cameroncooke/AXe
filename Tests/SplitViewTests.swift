import ArgumentParser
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
}
