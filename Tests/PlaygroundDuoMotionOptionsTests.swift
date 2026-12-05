import Foundation
import Testing

/// One launch at inner90: the one-point swipes, then the timed drags and swipes, each through both routes.
/// Reset returns the pad to its launch values between checks, so each pan is measured from zero.
@Suite("Playground Duo Motion Options", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoMotionOptionsTests {
    @Test("One-point swipes stay finite; timed swipes and drags keep their timing, spacing and endpoints")
    func motionOptions() async throws {
        try await withDuoPlaygroundScreen(pose: .open, rotation: 90) {
            let app = try await PlaygroundControlsSession()
            for selected in [false, true] {
                try await controlsCheck((selected ? "selected" : "raw") + " one-point swipe") {
                    try await onePoint(app, selected: selected)
                    try await app.resetForNextCheck()
                }
            }
            // The selected swipe ends with the tabletop swipe, so it runs last.
            for verb in ["drag", "swipe"] {
                for selected in [false, true] {
                    try await controlsCheck((selected ? "selected " : "raw ") + verb + " with timing and spacing") {
                        try await options(app, verb: verb, selected: selected)
                        try await app.resetForNextCheck()
                    }
                }
            }
        }
    }

    private func onePoint(_ app: PlaygroundControlsSession, selected: Bool) async throws {
        let frame = try await app.frame("feature.pad")
        let start = (frame.x + frame.width / 2, frame.y + frame.height / 2)
        let end = (start.0 + 1, start.1)
        let before = try app.documents.read()
        let arguments = ["swipe", "--start-x", String(start.0), "--start-y", String(start.1), "--end-x", String(end.0), "--end-y", String(end.1), "--duration", "0.3", "--delta", "50"]
        if selected { _ = try await app.selected(arguments) } else { _ = try await app.app.run(arguments) }
        let after = try await app.documents.waitFor("one-point physical movement and release") { $0.activeWindowTouches == 0 && $0.count("touchMoved") > before.count("touchMoved") }
        try app.requireContact(after, since: before, start: start, end: end)
    }

    private func options(_ app: PlaygroundControlsSession, verb: String, selected: Bool) async throws {
        let frame = try await app.frame("feature.pad")
        let start = (frame.x + frame.width / 2 - 80, frame.y + frame.height / 2)
        let end = (start.0 + 160, start.1)
        let before = try app.documents.read()
        try #require(before.panX == 0 && before.panY == 0)
        var args = [verb, "--start-x", String(start.0), "--start-y", String(start.1), "--end-x", String(end.0), "--end-y", String(end.1),
            "--duration", "1", "--pre-delay", "0.2", "--post-delay", "0.3"]
        args += verb == "drag" ? ["--steps", "8"] : ["--delta", "20"]
        let started = ProcessInfo.processInfo.systemUptime
        if selected { _ = try await app.selected(args) } else { _ = try await app.app.run(args) }
        try #require(ProcessInfo.processInfo.systemUptime - started >= 1.5)
        let after = try await app.documents.waitFor("one completed timed pan") {
            $0.count("pan") == before.count("pan") + 1 && $0.activeWindowTouches == 0
                && $0.recognizerTrace.last(where: { $0.name == "pan" })?.state == 3
        }
        try app.requireContact(after, since: before, start: start, end: end)
        let trace = Array(after.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
        let first = try #require(trace.first)
        let last = try #require(trace.last)
        try #require(last.timestamp - first.timestamp >= 0.9)
        try #require(after.panX > 120 && abs(after.panY) <= 2)
        try controlsRecognizer(after, before: before, name: "pan")
        if verb == "swipe" && selected {
            try await app.resetForNextCheck()
            try await tabletopSwipe(app)
        }
    }

    private func tabletopSwipe(_ app: PlaygroundControlsSession) async throws {
        let device = try DuoPlaygroundSession()
        let half = try await device.setPose(.tabletop, boot: app.catalogue.bootIdentity)
        let rotation = try half.activePanel.rotationDegrees()
        try #require(rotation == 90 && half.activePanel.identity == app.catalogue.activePanel.identity)
        let current = PlaygroundControlsSession(copying: app, catalogue: half)
        let frame = try await current.frame("feature.pad")
        let start = (frame.x + frame.width / 2 - 40, frame.y + frame.height / 2)
        let end = (start.0 + 80, start.1)
        let before = try current.documents.read()
        let receipt = try await current.selected(["swipe", "--start-x", String(start.0), "--start-y", String(start.1),
            "--end-x", String(end.0), "--end-y", String(end.1), "--duration", "0.4", "--delta", "10"])
        // Down, a move every 20 ms over 0.4 s (closer than the 10-point delta), up.
        try #require(receipt.enqueuedEventCount == 22 && receipt.outcome == "enqueuedAndDrained")
        let after = try await current.documents.waitFor("the prior tabletop 80-point swipe and release") {
            $0.count("pan") == before.count("pan") + 1 && $0.activeWindowTouches == 0
                && $0.recognizerTrace.last(where: { $0.name == "pan" })?.state == 3
        }
        try current.requireContact(after, since: before, start: start, end: end)
        try controlsRecognizer(after, before: before, name: "pan")
        try #require(after.panX > 20 && abs(after.panY) <= 0.5)
        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
        try #require(after.listOffsetY == before.listOffsetY && after.pageOffsetY == before.pageOffsetY)
        try current.preserveState("tabletop80-point-swipe")
        _ = try await device.setPose(.open, boot: app.catalogue.bootIdentity)
    }

}
