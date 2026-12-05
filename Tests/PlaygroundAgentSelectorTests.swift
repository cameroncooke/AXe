import Foundation
import Testing

@Suite("Playground Agent Selectors E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentSelectorTests {
    /// One launch: the refused selectors send nothing, then each selector taps the real counter once
    /// and the next one counts from there.
    @Test("Selectors tap the real counter, and missing, ambiguous or excluded selectors have no input effect")
    func selectors() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "selector")
        let raw = try await session.core.state()
        let target = try session.core.element("feature.tap", in: raw)
        let frame = try session.core.frame(of: target)
        try #require(target.type == "Button" && target.enabled == true)
        try #require(frame.x > 0.25 && frame.y > 0.25)
        let refusals: [(String, [String], String)] = [
            ("missingSelector: a missing partial label has no input effect",
             ["--label-contains", "AXe absent 7d53", "--element-type", "Button"], "targetMissing"),
            ("duplicateSelector: a pattern that matches two Buttons has no input effect",
             ["--label-regex", "^(Reset|Dismiss keyboard)$", "--element-type", "Button"], "targetAmbiguous"),
            ("excludedFrame: an excluded screen area has no input effect",
             ["--label-contains", "counter", "--element-type", "Button", "--frame", "minX=0,maxX=0.25,minY=0,maxY=0.25"], "targetMissing"),
        ]
        for (name, selector, code) in refusals {
            try await agentCheck(name) {
                let before = try session.document.read()
                let result = try await session.command(tap(session) + selector, allowFailure: true)
                try session.requireRefusal(result, before: before, code: code)
            }
        }
        let bounds = "minX=\(frame.x - 0.25),maxX=\(frame.x + frame.width + 0.25),"
            + "minY=\(frame.y - 0.25),maxY=\(frame.y + frame.height + 0.25)"
        let taps: [(String, [String])] = [
            ("substringTap: a partial label taps the real counter", ["--label-contains", "Tap coun", "--element-type", "Button"]),
            ("regexTap: a grouped text pattern taps the real counter", ["--label-regex", "^Tap coun(er|ter)$", "--element-type", "Button"]),
            ("decimalFrameTap: decimal screen bounds include the intended counter",
             ["--label-contains", "counter", "--element-type", "Button", "--frame", bounds]),
            ("exactIDCompatibility: exact identifier input remains available in agent mode", ["--id", "feature.tap"]),
            ("exactLabelCompatibility: exact label input remains available in agent mode", ["--label", "Tap counter", "--element-type", "Button"]),
        ]
        for (name, selector) in taps {
            try await agentCheck(name) {
                let before = try session.document.read()
                let result = try await session.command(tap(session) + selector)
                try session.requireHIDSuccess(result, kind: "tap", events: 2)
                try await session.requireButtonTap(after: before)
            }
        }
        try await agentCheck("referenceCompatibility: a saved current reference taps the same real counter") {
            let capture = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(tap(session) + ["--snapshot-id", capture.capture.snapshotID.uuidString,
                "--ref", try session.reference("feature.tap", in: capture.capture)])
            try session.requireHIDSuccess(result, kind: "tap", events: 2)
            try await session.requireButtonTap(after: before)
            try capture.requireUnexpired("after selector compatibility check")
        }
        print("Manual selector coverage: pid=\(session.pid), frame=\(frame)")
    }

    private func tap(_ session: PlaygroundAgentFeatureSession) -> [String] {
        ["tap", "--agent", "--expected-pid", String(session.pid)]
    }
}
