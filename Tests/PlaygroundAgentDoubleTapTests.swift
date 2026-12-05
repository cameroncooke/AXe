import Foundation
import Testing

@Suite("Playground Agent Double Tap E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentDoubleTapTests {
    /// One launch: the refusals send no input, the stale check scrolls the page and the targets are
    /// shown again for the one agent double tap, then the pad is shown for the selected one.
    @Test("Double tap invokes the real two-tap recognizer and releases both contacts")
    func doubleTap() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "double-tap")
        try await session.show("feature.showTargets")
        try await refuse("wrongPID: another process refuses contextChanged", session, code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
        }
        try await refuse("mixedCoordinates: a ref with -x/-y refuses", session,
            message: "Agent double-tap accepts a reference and timing only, without coordinates, geometry or dimension overrides.") {
            $0 += ["-x", "20", "-y", "20"]
        }
        for selected in [false, true] {
            try await refuse((selected ? "selectedBatch" : "legacyBatch") + ": an agent double tap batch step refuses", session,
                message: "Agent mode requires standalone commands") { arguments in
                arguments = ["batch", "--step", arguments.joined(separator: " ")] + (selected ? session.selectedFlags : [])
            }
        }
        try await agentCheck("stale: a page scroll and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = ["gesture", "double-tap"] + (try session.contextArguments(capture, identifier: "feature.doubleTapCounter"))
            try await session.show("feature.showList")
            _ = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after double-tap action or refusal")
        }
        try await session.show("feature.showTargets")
        try await agentCheck("normal: an agent ref double tap fires one recognizer callback and the counter reads 1") {
            let point = try await centre("feature.doubleTapCounter", session)
            let capture = try await session.capture()
            let arguments = ["gesture", "double-tap"] + (try session.contextArguments(capture, identifier: "feature.doubleTapCounter"))
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try session.requireHIDSuccess(result, kind: "doubleTap", events: 4)
            try await requireDoubleTap(callback: "buttonDoubleTap", before: before, point: point, session)
            try session.requireReturnedValueIfPresent(result, identifier: "feature.doubleTapCounter", expected: "1", action: "tap")
            let state = try await session.core.state()
            try #require(try session.core.element("feature.doubleTapCounter", in: state).value == "1")
            try capture.requireUnexpired("after double-tap action or refusal")
        }
        try await session.show("feature.showPad")
        try await agentCheck("selectedPad: a selected coordinate double tap fires the pad's recognizer") {
            let point = try await centre("feature.pad", session)
            let before = try session.document.read()
            let result = try await session.command(["gesture", "double-tap", "-x", String(point.x), "-y", String(point.y)]
                + session.selectedFlags)
            try session.requireSelectedSuccess(result, events: 4)
            try await requireDoubleTap(callback: "doubleTap", before: before, point: point, session)
        }
    }

    private func centre(_ identifier: String, _ session: PlaygroundAgentFeatureSession) async throws -> (x: Double, y: Double) {
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element(identifier, in: state))
        return (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
    }

    /// A refusal before input on a fresh capture of the counter leaves the app's input state unchanged.
    private func refuse(_ name: String, _ session: PlaygroundAgentFeatureSession, code: String? = nil, message: String? = nil,
                        _ change: (inout [String]) throws -> Void) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            var arguments = ["gesture", "double-tap"] + (try session.contextArguments(capture, identifier: "feature.doubleTapCounter"))
            try change(&arguments)
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: code, message: message)
            try capture.requireUnexpired("after double-tap action or refusal")
        }
    }

    private func requireDoubleTap(callback: String, before: PlaygroundControlsDocument, point: (x: Double, y: Double),
                                  _ session: PlaygroundAgentFeatureSession) async throws {
        let after = try await session.document.waitFor("one actual double-tap callback") {
            $0.count(callback) == before.count(callback) + 1 && $0.activeWindowTouches == 0
        }
        for rows in try session.contacts(after: before, in: after, count: 2, minimumHold: 0.04) {
            let first = try #require(rows.first)
            let last = try #require(rows.last)
            try #require(hypot(first.x - point.x, first.y - point.y) <= 2)
            try #require(hypot(last.x - point.x, last.y - point.y) <= 2)
        }
    }
}
