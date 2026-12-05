import Foundation
import Testing

@Suite("Playground Agent Type E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentTypeTests {
    /// One launch. The unfocused-field refusal and the coordinate tap run on the launch page; the
    /// typing checks then share one focused field, each appending exactly "q7" to the text before it.
    @Test("Agent typing uses a fresh focused field, preserves exact file/stdin text, and taps a snapshot point")
    func type() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "agent-type")
        try await agentCheck("unfocused: an agent ref to the unfocused field refuses unsupportedReference") {
            let capture = try await session.capture()
            let arguments = ["type", "q7"] + (try session.contextArguments(capture, identifier: "feature.text"))
            let before = try session.document.read()
            try #require(!before.textFocused)
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "unsupportedReference")
            try capture.requireUnexpired("after agent type check")
        }
        try await agentCheck("coordinateTap: an agent tap at a snapshot point fires one real Button callback") {
            let state = try await session.core.state()
            let frame = try session.core.frame(of: session.core.element("feature.tap", in: state))
            let capture = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
                "--snapshot-id", capture.capture.snapshotID.uuidString, "-x", String(frame.x + frame.width / 2),
                "-y", String(frame.y + frame.height / 2), "--tap-style", "physical"])
            try session.requireHIDSuccess(result, kind: "tap", events: 2)
            try await session.requireButtonTap(after: before)
            try capture.requireUnexpired("after agent point tap")
        }
        try await session.focusField()
        try await agentCheck("wrongPID: another process refuses contextChanged") {
            let capture = try await session.capture()
            var arguments = ["type", "q7"] + (try session.contextArguments(capture, identifier: "feature.text"))
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "contextChanged")
            try capture.requireUnexpired("after agent type check")
        }
        try await typed("reference: type q7 by agent ref enters exactly q7", session) { capture in
            (["type", "q7"] + (try session.contextArguments(capture, identifier: "feature.text")), nil)
        }
        try await typed("exactFocusID: type q7 --agent --focus-id enters exactly q7 without a snapshot", session) { _ in
            (["type", "q7", "--agent", "--expected-pid", String(session.pid), "--focus-id", "feature.text"], nil)
        }
        try await typed("file: type --file by agent ref enters the file's exact text", session) { capture in
            let source = session.artifacts.appendingPathComponent("agent-text.txt")
            try Data("q7".utf8).write(to: source)
            return (["type", "--file", source.path] + (try session.contextArguments(capture, identifier: "feature.text")), nil)
        }
        try await typed("stdin: type --stdin by agent ref enters exact stdin text", session) { capture in
            (["type", "--stdin"] + (try session.contextArguments(capture, identifier: "feature.text")), Data("q7".utf8))
        }
        try await agentCheck("stale: a plain edit and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = ["type", "q7"] + (try session.contextArguments(capture, identifier: "feature.text"))
            let current = try session.document.read().text
            _ = try await session.command(["type", "a"])
            _ = try await session.document.waitFor("real edit before stale type") { $0.text == current + "a" }
            _ = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after agent type check")
        }
    }

    /// An accepted agent type appends exactly "q7" with two callbacks, keeps focus and sends no touch.
    private func typed(_ name: String, _ session: PlaygroundAgentFeatureSession,
                       _ request: (AgentPlaygroundTimedCapture) throws -> ([String], Data?)) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            let (arguments, stdin) = try request(capture)
            let before = try session.document.read()
            try #require(before.textFocused)
            let result: CommandOutput
            if let stdin {
                // The session's command helper is bypassed for stdin, so request the canonical view here.
                let input = try PlaygroundStdinProcess(executable: TestHelpers.getAxePath(),
                    arguments: canonicalAgentArguments(arguments) + ["--udid", session.agent.udid],
                    data: stdin, directory: session.artifacts, name: "agent-type-stdin")
                do { try input.start(); result = try await input.wait(); await input.finish() }
                catch { await input.finish(); throw error }
            } else { result = try await session.command(arguments) }
            try session.requireHIDSuccess(result, kind: "typeText", events: 4)
            let expected = before.text + "q7"
            let after = try await session.document.waitFor("exact agent text") { $0.text == expected }
            try #require(after.count("textChanged") == before.count("textChanged") + 2 && after.textFocused)
            try #require(after.inputState.windowTouchTrace == before.inputState.windowTouchTrace && after.activeWindowTouches == 0)
            try capture.requireUnexpired("after agent type check")
        }
    }
}
