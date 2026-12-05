import Foundation
import Testing

@Suite("Playground Agent Drag E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentDragTests {
    /// One launch per position. The refusals send no input; each move then starts from the list at
    /// rest where the move before it left it, and the stale check's Reset ends the session.
    @Test("Reference drag and swipe move only the chosen list")
    func drag() async throws {
        let position: DuoPosition = isDuoPlaygroundE2EEnabled ? .inner270 : .outer0
        let session = try await DragSession.open(position)
        try await session.refuse("wrongPID: another process refuses contextChanged", code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.feature.pid + 1)
        }
        try await session.refuse("outsideDisplay: an end point off the display refuses invalidDragGeometry",
            code: "invalidDragGeometry") { arguments in
            let index = try #require(arguments.firstIndex(of: "--end-y"))
            arguments[index + 1] = "10000"
        }
        try await session.moves(includeAll: true)
        try await agentCheck("stale: Reset and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.feature.capture()
            let arguments = try session.dragArguments(capture, end: session.end)
            try await session.feature.show("feature.reset")
            _ = try await session.feature.capture()
            let before = try session.feature.document.read()
            let result = try await session.feature.command(arguments, allowFailure: true)
            try session.feature.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after reference drag check")
        }
        if isDuoPlaygroundE2EEnabled {
            // The outer screen repeats the two agent moves; no refusal there depends on the screen.
            try await DragSession.open(.outer0).moves(includeAll: false)
        }
    }
}

private struct DragSession {
    let feature: PlaygroundAgentFeatureSession
    let position: DuoPosition
    let start: (x: Double, y: Double)
    let end: (x: Double, y: Double)
    let aboveTarget: (x: Double, y: Double)

    static func open(_ position: DuoPosition) async throws -> Self {
        let feature = try await PlaygroundAgentFeatureSession.open(caseName: "drag-" + position.rawValue, position: position)
        try await feature.show("feature.showList")
        let state = try await feature.core.state()
        let frame = try feature.core.frame(of: feature.core.element("feature.list", in: state))
        let start = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let end = (x: start.x, y: start.y - 50)
        let aboveTarget = (x: start.x, y: frame.y - 20)
        try #require(end.y > 0 && aboveTarget.y > 0)
        return Self(feature: feature, position: position, start: start, end: end, aboveTarget: aboveTarget)
    }

    func dragArguments(_ capture: AgentPlaygroundTimedCapture, end: (x: Double, y: Double)) throws -> [String] {
        ["drag", "--end-x", String(end.x), "--end-y", String(end.y), "--duration", "0.7", "--steps", "30"]
            + (try feature.contextArguments(capture, identifier: "feature.list"))
    }

    func refuse(_ name: String, code: String, _ change: (inout [String]) throws -> Void) async throws {
        try await agentCheck(name) {
            let capture = try await feature.capture()
            var arguments = try dragArguments(capture, end: end)
            try change(&arguments)
            let before = try feature.document.read()
            let result = try await feature.command(arguments, allowFailure: true)
            try feature.requireRefusal(result, before: before, code: code)
            try capture.requireUnexpired("after reference drag check")
        }
    }

    func moves(includeAll: Bool) async throws {
        let at = " (" + position.rawValue + ")"
        try await move("normal: an agent drag moves only the list with exact end points" + at, exactEnd: end) { capture in
            try dragArguments(capture, end: end)
        }
        if includeAll {
            try await move("endOutsideTarget: an agent drag may end above the target frame" + at, exactEnd: aboveTarget) { capture in
                try dragArguments(capture, end: aboveTarget)
            }
            try await move("rawCompatibility: a plain coordinate drag still moves the list" + at, exactEnd: end, agentKind: nil) { _ in
                ["drag", "--start-x", String(start.x), "--start-y", String(start.y),
                 "--end-x", String(end.x), "--end-y", String(end.y), "--duration", "0.7", "--steps", "30"]
            }
        }
        try await move("referenceSwipe: an agent swipe with the list ref moves the list" + at, exactEnd: nil, agentKind: "swipe") { capture in
            ["swipe", "--direction", "up", "--distance", "0.5", "--duration", "0.7"]
                + (try feature.contextArguments(capture, identifier: "feature.list"))
        }
    }

    /// A list can decelerate after a move; the next move counts from a list at rest.
    private func listAtRest() async throws -> PlaygroundControlsDocument {
        var offset: Double?
        var equalReads = 0
        return try await feature.document.waitFor("list at rest and input released") { value in
            if value.listOffsetY == offset { equalReads += 1 } else { offset = value.listOffsetY; equalReads = 0 }
            return equalReads >= 2 && value.activeWindowTouches == 0
        }
    }

    private func move(_ name: String, exactEnd: (x: Double, y: Double)?, agentKind: String? = "drag",
                      _ request: (AgentPlaygroundTimedCapture) throws -> [String]) async throws {
        try await agentCheck(name) {
            _ = try await listAtRest()
            let capture = try await feature.capture()
            let arguments = try request(capture)
            let before = try feature.document.read()
            let result = try await feature.command(arguments)
            if let agentKind { try feature.requireHIDSuccess(result, kind: agentKind) }
            else { try #require(result.exitCode == 0) }
            let after = try await feature.document.waitFor("selected list movement and released contact") {
                $0.listOffsetY > before.listOffsetY + 5 && $0.activeWindowTouches == 0
            }
            let groups = try feature.contacts(after: before, in: after, count: 1)
            let rows = try #require(groups.first)
            try #require(rows.contains { $0.phase == "windowTouchMoved" })
            if let exactEnd {
                let first = try #require(rows.first)
                let last = try #require(rows.last)
                try #require(hypot(first.x - start.x, first.y - start.y) <= 2)
                try #require(hypot(last.x - exactEnd.x, last.y - exactEnd.y) <= 2)
            }
            try #require(abs(after.pageOffsetY - before.pageOffsetY) < 1)
            try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
            try #require(after.panX == before.panX && after.panY == before.panY
                && after.pinchScale == before.pinchScale && after.rotationRadians == before.rotationRadians)
            try capture.requireUnexpired("after reference drag check")
        }
    }
}
