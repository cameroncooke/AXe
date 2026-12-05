import Foundation
import Testing

@Suite("Playground Agent Complete Touch E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentTouchTests {
    /// One launch: the refusals send no input, then each accepted touch fires one callback that the
    /// next check counts from. The field hold comes last because it leaves the edit menu open.
    @Test("Complete reference touches release contacts and enforce target rules")
    func completeTouch() async throws {
        let position: DuoPosition = isDuoPlaygroundE2EEnabled ? .inner270 : .outer0
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "touch", position: position)
        let point = try await centre("feature.tap", session)

        try await refuse("wrongPID: another process refuses contextChanged", session, code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
        }
        try await refuse("mixedCoordinates: a ref with -x/-y refuses", session, message: touchAdmissionDiagnostic) {
            $0 += ["-x", "20", "-y", "20"]
        }
        try await refuse("downOnly: a touch without --up refuses", session, message: touchAdmissionDiagnostic) {
            $0.removeAll { $0 == "--up" }
        }
        try await refuse("upOnly: a touch without --down refuses", session, message: touchAdmissionDiagnostic) {
            $0.removeAll { $0 == "--down" }
        }
        try await refuse("retainedToken: a contact token refuses", session, message: touchAdmissionDiagnostic) {
            $0 += ["--contact-token", UUID().uuidString]
        }
        for (name, delay) in [("zeroDelay", "0"), ("negativeDelay", "-0.1"), ("excessiveDelay", "10.1"), ("nonFiniteDelay", "nan")] {
            try await refuse("\(name): --delay=\(delay) refuses", session, message: "Agent query and timing limits are invalid") {
                $0 += ["--delay=\(delay)"]
            }
        }
        for selected in [true, false] {
            try await refuse((selected ? "selectedBatch" : "legacyBatch") + ": an agent touch batch step refuses", session,
                message: "Agent mode requires standalone commands") { arguments in
                arguments = ["batch", "--step", arguments.joined(separator: " ")] + (selected ? session.selectedFlags : [])
            }
        }
        try await agentCheck("stale: an agent tap and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = try touchArguments(capture, session, identifier: "feature.tap")
            let tapBefore = try session.document.read()
            let tap = try await session.command(["tap"] + (try session.contextArguments(capture, identifier: "feature.tap")))
            try session.requireHIDSuccess(tap, kind: "tap", events: 2)
            _ = try await session.document.waitFor("stale set-up tap released") {
                $0.count("tap") == tapBefore.count("tap") + 1 && $0.activeWindowTouches == 0
            }
            _ = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after complete reference touch check")
        }
        try await agentCheck("normal: an agent ref touch fires one Button callback at the element centre") {
            let capture = try await session.capture()
            let arguments = try touchArguments(capture, session, identifier: "feature.tap")
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try await requireButtonTouch(result, before: before, point: point, route: .agent, session)
            try capture.requireUnexpired("after complete reference touch check")
        }
        try await agentCheck("freshReference: a refused attempt keeps the snapshot and the same ref then touches") {
            let capture = try await session.capture()
            let arguments = try touchArguments(capture, session, identifier: "feature.tap")
            let beforeRefusal = try session.document.read()
            let refused = try await session.command(arguments + ["-x", "20", "-y", "20"], allowFailure: true)
            try session.requireRefusal(refused, before: beforeRefusal, message: touchAdmissionDiagnostic)
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try await requireButtonTouch(result, before: before, point: point, route: .agent, session)
            try capture.requireUnexpired("after complete reference touch check")
        }
        let coordinates = ["touch", "--down", "--up", "-x", String(point.x), "-y", String(point.y)]
        try await agentCheck("rawCompatibility: a plain coordinate touch keeps empty stdout and taps the Button") {
            let before = try session.document.read()
            let result = try await session.rawCommand(coordinates)
            try await requireButtonTouch(result, before: before, point: point, route: .raw, session)
        }
        try await agentCheck("selectedCompatibility: a selected coordinate touch returns its measured context and taps") {
            let before = try session.document.read()
            let result = try await session.command(coordinates + session.selectedFlags)
            try await requireButtonTouch(result, before: before, point: point, route: .selected, session)
        }
        try await agentCheck("fieldLongHold: a 0.7 s agent hold on the focused field opens the native edit menu") {
            try await session.focusField()
            _ = try await session.rawCommand(["type", "holdproof"])
            _ = try await session.document.waitFor("long-hold text seed") { $0.text == "holdproof" }
            let field = try await centre("feature.text", session)
            let capture = try await session.capture()
            let arguments = try touchArguments(capture, session, identifier: "feature.text") + ["--delay", "0.7"]
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try #require(result.exitCode == 0)
            try session.requireHIDSuccess(result, kind: "hold", events: 2)
            let after = try await session.document.waitFor("released focused field hold") { $0.activeWindowTouches == 0 }
            _ = try session.contacts(after: before, in: after, count: 1, minimumHold: 0.65)
            try #require(after.text == "holdproof" && after.textFocused)
            let menu = try await session.core.waitFor("normal Select and Select All text actions") { state in
                let labels = Set(session.core.elements(in: state).compactMap(\.label))
                return labels.contains("Select") && labels.contains("Select All")
            }
            try #require(session.core.elements(in: menu).contains { $0.label == "Select All" })
            try requireContactNear(field, before: before, session)
            try capture.requireUnexpired("after complete reference touch check")
        }
    }

    private enum Route { case agent, raw, selected }

    private func centre(_ identifier: String, _ session: PlaygroundAgentFeatureSession) async throws -> (x: Double, y: Double) {
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element(identifier, in: state))
        return (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
    }

    private func touchArguments(_ capture: AgentPlaygroundTimedCapture, _ session: PlaygroundAgentFeatureSession,
                                identifier: String) throws -> [String] {
        ["touch", "--down", "--up"] + (try session.contextArguments(capture, identifier: identifier))
    }

    /// A refusal before input on a fresh capture of the Button leaves the app's input state unchanged.
    private func refuse(_ name: String, _ session: PlaygroundAgentFeatureSession, code: String? = nil, message: String? = nil,
                        _ change: (inout [String]) throws -> Void) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            var arguments = try touchArguments(capture, session, identifier: "feature.tap")
            try change(&arguments)
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: code, message: message)
            try capture.requireUnexpired("after complete reference touch check")
        }
    }

    private func requireButtonTouch(_ result: CommandOutput, before: PlaygroundControlsDocument, point: (x: Double, y: Double),
                                    route: Route, _ session: PlaygroundAgentFeatureSession) async throws {
        try #require(result.exitCode == 0)
        switch route {
        case .agent: try session.requireHIDSuccess(result, kind: "hold", events: 2)
        case .selected: try session.requireSelectedSuccess(result, events: 2)
        case .raw: break
        }
        try await session.requireButtonTap(after: before)
        try requireContactNear(point, before: before, session)
    }

    private func requireContactNear(_ point: (x: Double, y: Double), before: PlaygroundControlsDocument,
                                    _ session: PlaygroundAgentFeatureSession) throws {
        let after = try session.document.read()
        for rows in try session.contacts(after: before, in: after, count: 1) {
            let first = try #require(rows.first)
            let last = try #require(rows.last)
            try #require(hypot(first.x - point.x, first.y - point.y) <= 2)
            try #require(hypot(last.x - point.x, last.y - point.y) <= 2)
        }
    }
}

private let touchAdmissionDiagnostic = "Agent touch requires --ref, --down and --up, without coordinates or a contact token."
