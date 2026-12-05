import Darwin
import Foundation
import Testing

/// Retained single contacts on the Duo's own layouts, in two launches. The first holds contacts at
/// inner90 with no layout change; the second leaves a retained contact idle across every layout change,
/// each change starting where the one before it ended, so no check turns or opens the phone back.
/// The raw down, move and up at outer0 is the iPhone's check (`PlaygroundInputHandoverTests`) again.
@Suite("Playground Duo Retained Single Input", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoRetainedInputTests {
    @Test("Retained contacts at inner90 move, refuse other owners, release on exit and on the idle deadline")
    func heldContacts() async throws {
        let app = try await prepareDuoControls(.inner90)
        try await controlsCheck("raw down, move and up keep one real finger") {
            let frame = try await app.frame("feature.pad")
            let start = (frame.x + frame.width / 2 - 30, frame.y + frame.height / 2)
            let end = (start.0 + 60, start.1)
            let before = try app.documents.read()
            _ = try await app.app.run(["touch", "-x", String(start.0), "-y", String(start.1), "--down"])
            _ = try await app.documents.waitFor("one retained raw contact") { $0.activeWindowTouches == 1 }
            _ = try await app.app.run(["touch", "-x", String(end.0), "-y", String(end.1), "--down"])
            _ = try await app.documents.waitFor("same raw finger moved") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.last?.phase == "windowTouchMoved"
                    && abs(($0.windowTouchTrace.last?.x ?? 0) - end.0) <= 2
            }
            _ = try await app.app.run(["touch", "-x", String(end.0), "-y", String(end.1), "--up"])
            let after = try await app.documents.waitFor("raw retained finger released") { $0.activeWindowTouches == 0 }
            try app.requireContact(after, since: before, start: start, end: end)
            try await app.freshTap()
        }
        try await controlsCheck("selected owner rejects a wrong token while preserving the original contact") {
            let point = try await padCentre(app)
            let before = try app.documents.read()
            let begin = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
            let token = try #require(begin.token)
            try #require(begin.outcome == "retained" && begin.enqueuedEventCount == 1)
            let held = try await app.documents.waitFor("original selected contact held") { $0.activeWindowTouches == 1 }
            let refusal = try await app.selected(["touch", "-x", String(point.0 + 20), "-y", String(point.1), "--down", "--contact-token", UUID().uuidString], allowFailure: true)
            try #require(refusal.error != nil && refusal.enqueuedEventCount == 0 && refusal.cleanup == "notNeeded" && refusal.quarantine == nil)
            let unchanged = try app.documents.read()
            try #require(unchanged.activeWindowTouches == 1 && unchanged.windowTouchTrace.count == held.windowTouchTrace.count)
            let ended = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--up", "--contact-token", token.uuidString])
            try #require(ended.outcome == "endedAndDrained" && ended.token == nil)
            let after = try await app.documents.waitFor("original contact released") { $0.activeWindowTouches == 0 }
            try app.requireContact(after, since: before, start: point, end: point)
            try await app.freshTap()
        }
        try await controlsCheck("a selected request cannot release a raw retained owner") {
            let point = try await padCentre(app)
            let before = try app.documents.read()
            _ = try await app.app.run(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
            let held = try await app.documents.waitFor("one held raw owner") { $0.activeWindowTouches == 1 }
            let wrong = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--up", "--contact-token", UUID().uuidString], allowFailure: true)
            try #require(wrong.error != nil && wrong.enqueuedEventCount == 0 && wrong.cleanup == "notNeeded" && wrong.quarantine == nil)
            let unchanged = try app.documents.read()
            try #require(unchanged.activeWindowTouches == 1 && unchanged.windowTouchTrace.count == held.windowTouchTrace.count)
            _ = try await app.app.run(["touch", "-x", String(point.0), "-y", String(point.1), "--up"])
            let released = try await app.documents.waitFor("original raw owner released normally") { $0.activeWindowTouches == 0 }
            try app.requireContact(released, since: before, start: point, end: point)
            try await app.freshTap()
        }
        try await controlsCheck("a stopped client releases its actual held touch") {
            let point = try await padCentre(app)
            let before = try app.documents.read()
            let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(),
                arguments: ["touch", "-x", String(point.0), "-y", String(point.1), "--down", "--up", "--delay", "8", "--udid", app.app.udid],
                directory: app.artifacts, name: "stopped-client")
            do {
                try process.start()
                _ = try await app.documents.waitFor("real touch DOWN before stopping its client") { $0.activeWindowTouches == 1 }
                try #require(process.isRunning)
                try process.signal(SIGTERM)
                try await process.wait(timeout: 15)
                try #require(process.exitCode != 0)
                let released = try await app.documents.waitFor("owned release after client exit") { $0.activeWindowTouches == 0 }
                try requireReleasedContacts(released, before: before, count: 1)
                try await Task.sleep(nanoseconds: 500_000_000)
                try #require(try app.documents.read().windowTouchTrace.count == released.windowTouchTrace.count)
                try await app.freshTap()
            } catch { await process.finish(); throw error }
            await process.finish()
        }
        try await controlsCheck("a retained raw contact is held at 30 seconds and released by the idle deadline") {
            let point = try await padCentre(app)
            let before = try app.documents.read()
            _ = try await app.app.run(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
            _ = try await app.documents.waitFor("retained raw contact began") { $0.activeWindowTouches == 1 }
            let started = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(nanoseconds: 30_000_000_000)
            let held = try app.documents.read()
            try #require(held.activeWindowTouches == 1)
            let released = try await app.documents.waitFor("existing60-second idle release", timeout: 40) { $0.activeWindowTouches == 0 }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            try #require(elapsed >= 55 && elapsed <= 70)
            try requireReleasedContacts(released, before: before, count: 1)
            try await app.freshTap()
        }
    }

    /// One launch across seven layout changes: inner90, turned twice, folded, the outer panel turned,
    /// opened, folded and opened again. Each check binds the display the previous change measured.
    @Test("Idle retained input releases when the phone turns, closes or opens; old displays and tokens are refused")
    func idleLayoutChanges() async throws {
        var app = try await prepareDuoControls(.inner90)
        try await controlsCheck("selected retained contact released by a turn") {
            app = try await selectedIdle(app, change: .rotate)
        }
        try await controlsCheck("raw retained contact released by a turn") {
            app = try await rawIdle(app, change: .rotate)
        }
        try await controlsCheck("raw retained contact released by a fold") {
            app = try await rawIdle(app, change: .fold)
        }
        // The outer case below turns outer0 to outer90; the fold may have left the outer panel turned.
        app = PlaygroundControlsSession(copying: app, catalogue: try await turnOuter(app.catalogue, to: 0))
        try await controlsCheck("selected retained outer contact released by an outer0 to 90 turn") {
            let point = try await padCentre(app)
            let before = try app.documents.read()
            let begin = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
            let token = try #require(begin.token)
            _ = try await app.documents.waitFor("one actual retained outer contact") { $0.activeWindowTouches == 1 }
            let turned = try await changeDuoControls(app, change: .rotate)
            let rotation = try turned.activePanel.rotationDegrees()
            try #require(rotation == 90 && turned.activePanel.identity == app.catalogue.activePanel.identity)
            let released = try await app.documents.waitFor("outer retained contact released while idle") { $0.activeWindowTouches == 0 }
            try requireReleasedContacts(released, before: before, count: 1)
            let old = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--down", "--contact-token", token.uuidString], allowFailure: true)
            try #require(old.error != nil && old.enqueuedEventCount == 0 && old.quarantine == nil && old.cleanup != "uncertain")
            try #require(try app.documents.read().windowTouchTrace.count == released.windowTouchTrace.count)
            try await app.freshTap()
            app = PlaygroundControlsSession(copying: app, catalogue: turned)
        }
        try await controlsCheck("the inactive inner screen refuses a selected slider at closed outer90") {
            let before = try app.documents.read()
            let inner = try #require(app.catalogue.panels.first { $0.identity != app.catalogue.activePanel.identity })
            let output = try await app.app.run(["slider", "--id", "feature.slider", "--endpoint", "maximum", "--element-type", "Slider", "--expected-pid", String(app.pid),
                "--input-mode", "selected", "--screen-id", String(inner.identity.displayID), "--screen-uuid", inner.identity.uniqueID.uuidString, "--verbose"], allowFailure: true)
            try Data(output.output.utf8).write(to: app.artifacts.appendingPathComponent("inactive-slider-receipt.txt"))
            let receiptLine = output.output.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
            let receipt = try JSONDecoder().decode(DuoCLIResponse.self, from: Data(receiptLine.utf8))
            try #require(output.exitCode != 0 && receipt.outcome == "failedBeforeInput" && receipt.enqueuedEventCount == 0 && receipt.cleanup == "notNeeded" && receipt.quarantine == nil)
            try #require(receipt.ax?.failure == .setupFailed)
            let after = try app.documents.read()
            try #require(after.slider == before.slider && after.counts == before.counts && after.windowTouchTrace.count == before.windowTouchTrace.count)
            try await app.freshTap()
        }
        try await controlsCheck("opening preserves the app, rejects the old display and focuses a freshly found field") {
            let initial = try app.documents.read()
            var opened = try await changeDuoControls(app, change: .open)
            print("Catalogue after opening before rotation: \(String(reflecting: opened))")
            let simulator = try DuoPlaygroundSession()
            for _ in 0..<4 {
                if try opened.activePanel.rotationDegrees() == 90 { break }
                opened = try await simulator.rotateRight(catalogue: opened)
            }
            let rotation = try opened.activePanel.rotationDegrees()
            try #require(rotation == 90)
            let stale = try await app.selected(["tap", "--id", "feature.text", "--element-type", "TextField", "--expected-pid", String(app.pid)], allowFailure: true)
            try #require(stale.error != nil && stale.outcome == "failedBeforeInput" && stale.enqueuedEventCount == 0 && stale.cleanup == "notNeeded")
            try #require(try app.documents.read().windowTouchTrace.count == initial.windowTouchTrace.count)
            let current = PlaygroundControlsSession(copying: app, catalogue: opened)
            // show() can return before the app records its own tap; a `before` read in that gap counts
            // the toolbar contact as the field's (seen once in the baseline). Wait for it first.
            let beforeShow = try current.documents.read()
            try await current.show("feature.showText")
            let before = try await current.documents.waitFor("the Show Text tap recorded and released") {
                $0.windowTouchTrace.count > beforeShow.windowTouchTrace.count && $0.activeWindowTouches == 0
            }
            let frame = try await current.frame("feature.text")
            let point = (frame.x + frame.width / 2, frame.y + frame.height / 2)
            let receipt = try await current.selected(["tap", "--id", "feature.text", "--element-type", "TextField", "--tap-style", "physical", "--expected-pid", String(app.pid)])
            try #require(receipt.enqueuedEventCount == 2 && receipt.cleanup == "notNeeded")
            let focused = try await current.documents.waitFor("the moved field focused in the same app") { $0.textFocused && $0.activeWindowTouches == 0 }
            try #require(focused.pid == initial.pid && focused.generation == initial.generation && focused.text == initial.text)
            try current.requireContact(focused, since: before, start: point, end: point)
            try await current.resetForNextCheck()
            app = current
        }
        try await controlsCheck("selected retained contact released by a fold") {
            app = try await selectedIdle(app, change: .fold)
        }
        try await controlsCheck("selected retained contact released by opening") {
            app = try await selectedIdle(app, change: .open)
        }
    }

    /// A selected retained contact left idle is released by the change; its old token is refused for
    /// both down and up afterwards. Returns the session bound to the new display.
    private func selectedIdle(_ app: PlaygroundControlsSession, change: PlaygroundDuoChange) async throws -> PlaygroundControlsSession {
        let point = try await padCentre(app)
        let before = try app.documents.read()
        let began = try await app.selected(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
        let token = try #require(began.token)
        _ = try await app.documents.waitFor("one live original contact") { $0.activeWindowTouches == 1 }
        let changed = try await changeDuoControls(app, change: change)
        let released = try await app.documents.waitFor("automatic release before any old move or end") { $0.activeWindowTouches == 0 }
        try requireReleasedContacts(released, before: before, count: 1)
        for flag in ["--down", "--up"] {
            let old = try await app.selected(["touch", "-x", String(point.0 + 20), "-y", String(point.1), flag, "--contact-token", token.uuidString], allowFailure: true)
            try #require(old.error != nil && old.enqueuedEventCount == 0 && old.quarantine == nil && old.cleanup != "uncertain")
        }
        let afterRefusals = try app.documents.read()
        try #require(afterRefusals.windowTouchTrace.count == released.windowTouchTrace.count)
        try await app.freshTap()
        return PlaygroundControlsSession(copying: app, catalogue: changed)
    }

    /// A raw retained contact left idle is released by the change, and a later raw up is a
    /// no-owned-contact operation that must not touch the new screen.
    private func rawIdle(_ app: PlaygroundControlsSession, change: PlaygroundDuoChange) async throws -> PlaygroundControlsSession {
        let point = try await padCentre(app)
        let before = try app.documents.read()
        _ = try await app.app.run(["touch", "-x", String(point.0), "-y", String(point.1), "--down"])
        _ = try await app.documents.waitFor("one actual retained raw contact") { $0.activeWindowTouches == 1 }
        let changed = try await changeDuoControls(app, change: change)
        let released = try await app.documents.waitFor("automatic raw release before another touch command") { $0.activeWindowTouches == 0 }
        try requireReleasedContacts(released, before: before, count: 1)
        _ = try await app.app.run(["touch", "-x", String(point.0), "-y", String(point.1), "--up"])
        let after = try app.documents.read()
        try #require(after.windowTouchTrace.count == released.windowTouchTrace.count && after.activeWindowTouches == 0)
        try await app.freshTap()
        return PlaygroundControlsSession(copying: app, catalogue: changed)
    }

    private func padCentre(_ app: PlaygroundControlsSession) async throws -> (Double, Double) {
        let frame = try await app.frame("feature.pad")
        return (frame.x + frame.width / 2, frame.y + frame.height / 2)
    }

    /// Turns the closed outer panel right until it reaches `rotation`, with the app in front.
    private func turnOuter(_ catalogue: DuoCatalogue, to rotation: Int) async throws -> DuoCatalogue {
        let simulator = try DuoPlaygroundSession()
        var current = try await simulator.catalogue(boot: catalogue.bootIdentity)
        try #require(current.activePanel.identity.displayID == 1)
        for _ in 0..<3 {
            if try current.activePanel.rotationDegrees() == rotation { break }
            current = try await simulator.rotateRight(catalogue: current)
        }
        try #require(try current.activePanel.rotationDegrees() == rotation)
        return current
    }
}
