import Foundation
import Testing

@Suite("Playground Agent Pinch E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentPinchTests {
    /// One launch: the refusals send no input, then the agent pinch; Reset puts the pinch scale back
    /// to 1 so the selected pinch has to raise it again.
    @Test("Area reference pinch releases both moving contacts")
    func pinch() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "pinch")
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element("feature.pad", in: state))
        let radius = min(28, frame.height / 4)
        let gesture = ["--radius", String(radius), "--scale", "1.5", "--duration", "0.6", "--delta", "5"]
        func agentArguments(_ capture: AgentPlaygroundTimedCapture) throws -> [String] {
            ["gesture", "pinch"] + gesture + (try session.contextArguments(capture, identifier: "feature.pad"))
        }
        func refuse(_ name: String, code: String? = nil, message: String? = nil,
                    _ change: (inout [String]) throws -> Void) async throws {
            try await agentCheck(name) {
                let capture = try await session.capture()
                var arguments = try agentArguments(capture)
                try change(&arguments)
                let before = try session.document.read()
                let result = try await session.command(arguments, allowFailure: true)
                try session.requireRefusal(result, before: before, code: code, message: message)
                try capture.requireUnexpired("after reference pinch check")
            }
        }
        try await refuse("wrongPID: another process refuses contextChanged", code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
        }
        try await refuse("mixedCoordinates: an area ref with -x/-y refuses",
            message: "Agent pinch accepts an area reference, radius, scale, duration, delta and delays only") {
            $0 += ["-x", "20", "-y", "20"]
        }
        for selected in [false, true] {
            try await refuse((selected ? "selectedBatch" : "legacyBatch") + ": an agent pinch batch step refuses",
                message: "Agent mode requires standalone commands") { arguments in
                arguments = ["batch", "--step", arguments.joined(separator: " ")] + (selected ? session.selectedFlags : [])
            }
        }
        try await agentCheck("outsideArea: an end radius outside the pad refuses pinchTargetMismatch before input") {
            let endRadius = frame.width / 2 + 4
            let centerX = frame.x + frame.width / 2
            try #require(centerX - endRadius > 0 && centerX + endRadius < session.initialContext.logicalWidth)
            let outsideRadius = endRadius / 1.5
            try #require(outsideRadius > 0 && outsideRadius < frame.width / 2)
            let capture = try await session.capture()
            var arguments = try agentArguments(capture)
            let index = try #require(arguments.firstIndex(of: "--radius"))
            arguments[index + 1] = String(outsideRadius)
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try #require(result.exitCode != 0)
            let envelope = try session.decodeAgent(result.output)
            // The path guard's typed refusal reaches the agent with its own code and message.
            try #require(envelope.didError && envelope.error?.code == "pinchTargetMismatch")
            let action = try #require(envelope.data.action)
            try #require(action.kind == "pinch" && action.outcome == "failedBeforeInput"
                && action.enqueuedEventCount == 0 && action.cleanup == "notNeeded" && !action.replayed)
            try #require(result.output.contains("outside the selected area"))
            let after = try session.document.read()
            try #require(after.inputState == before.inputState)
            try capture.requireUnexpired("after reference pinch check")
        }
        try await agentCheck("stale: an agent tap and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = try agentArguments(capture)
            let tapBefore = try session.document.read()
            let tap = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
                "--id", "feature.tap", "--element-type", "Button"])
            try session.requireHIDSuccess(tap, kind: "tap", events: 2)
            _ = try await session.document.waitFor("stale set-up tap released") {
                $0.count("tap") == tapBefore.count("tap") + 1 && $0.activeWindowTouches == 0
            }
            _ = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after reference pinch check")
        }
        try await agentCheck("normal: an agent area-ref pinch moves two contacts apart and scales the pad") {
            let capture = try await session.capture()
            let arguments = try agentArguments(capture)
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try session.requireHIDSuccess(result, kind: "pinch")
            try await requirePinch(before: before, frame: frame, radius: radius, session)
            try capture.requireUnexpired("after reference pinch check")
        }
        try await agentCheck("reset the pinch scale to 1") {
            let reset = try await session.resetControls()
            let current = try await session.core.state()
            let pad = try session.core.frame(of: session.core.element("feature.pad", in: current))
            try #require(pad.x == frame.x && pad.y == frame.y && pad.width == frame.width && pad.height == frame.height)
            try #require(reset.pinchScale == 1)
        }
        try await agentCheck("selectedCompatibility: a selected coordinate pinch completes with its measured context") {
            let before = try session.document.read()
            let result = try await session.command(["gesture", "pinch", "-x", String(frame.x + frame.width / 2),
                "-y", String(frame.y + frame.height / 2)] + gesture + session.selectedFlags)
            try #require(result.exitCode == 0)
            let receipt = try session.rawReceipt(result.output)
            try receipt.requireCompleted()
            try #require(receipt.outcome == "enqueuedAndDrained" && receipt.cleanup == "notNeeded"
                && receipt.enqueuedEventCount > 0 && receipt.context == session.initialContext)
            try await requirePinch(before: before, frame: frame, radius: radius, session)
        }
    }

    private func requirePinch(before: PlaygroundControlsDocument, frame: UIElement.Frame, radius: Double,
                              _ session: PlaygroundAgentFeatureSession) async throws {
        let after = try await session.document.waitFor("real pinch callback and both releases") {
            $0.count("pinch") == before.count("pinch") + 1 && $0.activeWindowTouches == 0
        }
        let groups = try session.contacts(after: before, in: after, count: 2)
            .sorted { ($0.first?.x ?? 0) < ($1.first?.x ?? 0) }
        let cx = frame.x + frame.width / 2
        let cy = frame.y + frame.height / 2
        for (index, rows) in groups.enumerated() {
            let direction = index == 0 ? -1.0 : 1.0
            let first = try #require(rows.first)
            let last = try #require(rows.last)
            try #require(rows.contains { $0.phase == "windowTouchMoved" })
            try #require(hypot(first.x - (cx + direction * radius), first.y - cy) <= 2)
            try #require(hypot(last.x - (cx + direction * radius * 1.5), last.y - cy) <= 2)
        }
        let allContacts = groups.flatMap { $0 }
        try #require(allContacts.map(\.activeTouches).max() == 2)
        try #require(after.pinchScale > 1.05)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
        try #require(after.count("tap") == before.count("tap") && after.listOffsetY == before.listOffsetY
            && abs(after.pageOffsetY - before.pageOffsetY) < 1 && after.panX == before.panX && after.panY == before.panY
            && after.rotationRadians == before.rotationRadians
            && after.canvasOffsetX == before.canvasOffsetX && after.canvasOffsetY == before.canvasOffsetY)
    }
}
