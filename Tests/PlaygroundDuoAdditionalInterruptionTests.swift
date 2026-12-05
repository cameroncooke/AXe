import Darwin
import Foundation
import Testing

enum PlaygroundInterruptedMotion: String, CaseIterable { case swipe, drag }
enum PlaygroundMotionStop: String, CaseIterable { case fold, rotate, interrupt }

/// Every raw motion and selected pair stop in one launch: the signal stops first, then the turns, each from
/// the orientation the one before it left, then the folds, reopening the phone between them.
@Suite("Playground Duo Additional Input Interruption", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoAdditionalInterruptionTests {
    @Test("Raw long swipes and drags and selected two-finger holds and twists stop on signal, turn and fold")
    func motionAndPairStops() async throws {
        var app = try await prepareDuoControls(.inner90)
        for gesture in PlaygroundInterruptedMotion.allCases {
            try await controlsCheck("raw \(gesture.rawValue) stopped by SIGINT") {
                _ = try await rawMotion(app, gesture: gesture, stop: .interrupt)
            }
        }
        for gesture in PlaygroundInterruptedMotion.allCases {
            try await controlsCheck("raw \(gesture.rawValue) stopped by a turn") {
                app = PlaygroundControlsSession(copying: app, catalogue: try await rawMotion(app, gesture: gesture, stop: .rotate))
            }
        }
        for twist in [false, true] {
            try await controlsCheck("selected \(twist ? "twist" : "two-finger hold") stopped by a turn") {
                app = PlaygroundControlsSession(copying: app, catalogue: try await selectedPair(app, twist: twist, change: .rotate))
            }
        }
        let folds: [(name: String, run: (PlaygroundControlsSession) async throws -> DuoCatalogue)] = [
            ("raw swipe stopped by a fold", { try await rawMotion($0, gesture: .swipe, stop: .fold) }),
            ("raw drag stopped by a fold", { try await rawMotion($0, gesture: .drag, stop: .fold) }),
            ("selected two-finger hold stopped by a fold", { try await selectedPair($0, twist: false, change: .fold) }),
            ("selected twist stopped by a fold", { try await selectedPair($0, twist: true, change: .fold) }),
        ]
        for (index, fold) in folds.enumerated() {
            if index > 0 {
                // Set-up only: open the phone again with the same app in front; no input is held.
                let opened = try await DuoPlaygroundSession().setPose(.open, boot: app.catalogue.bootIdentity)
                app = PlaygroundControlsSession(copying: app, catalogue: opened)
            }
            try await controlsCheck(fold.name) {
                app = PlaygroundControlsSession(copying: app, catalogue: try await fold.run(app))
            }
        }
    }

    /// Returns the measured display after the stop: the same one for a signal.
    private func rawMotion(_ app: PlaygroundControlsSession, gesture: PlaygroundInterruptedMotion,
                           stop: PlaygroundMotionStop) async throws -> DuoCatalogue {
        let frame = try await app.frame("feature.pad")
        let start = (frame.x + frame.width / 2 - 80, frame.y + frame.height / 2)
        let end = (start.0 + 160, start.1)
        var arguments = [gesture.rawValue, "--start-x", String(start.0), "--start-y", String(start.1),
            "--end-x", String(end.0), "--end-y", String(end.1), "--duration", "8"]
        arguments += gesture == .drag ? ["--steps", "160"] : ["--delta", "1"]
        let before = try app.documents.read()
        let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: arguments + ["--verbose", "--udid", app.app.udid],
            directory: app.artifacts, name: "raw-motion-\(gesture.rawValue)-\(stop.rawValue)")
        func requireStoppedInput() async throws {
            try await process.wait(timeout: 15)
            struct RawMotionExit: Encodable {
                let gesture: String
                let stop: String
                let exitCode: Int32
            }
            let exit = RawMotionExit(gesture: gesture.rawValue, stop: stop.rawValue, exitCode: process.exitCode)
            try JSONEncoder().encode(exit).write(
                to: app.artifacts.appendingPathComponent("raw-motion-exit-\(gesture.rawValue)-\(stop.rawValue).json"), options: .withoutOverwriting)
            try #require(process.exitCode != 0)
            let diagnostics = try process.diagnostics()
            if stop == .interrupt && diagnostics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // SIGINT can close the client before it receives the broker cleanup reply.
                // The physical release and no-late-input checks below remain required.
                try #require(process.exitCode == SIGINT)
            } else {
                try requireRawDuoRelease(try process.receipt(DuoCLIResponse.self), diagnostics: diagnostics,
                    changedLayout: stop != .interrupt)
            }
            let released = try await app.documents.waitFor("raw contact released after interruption") { $0.activeWindowTouches == 0 }
            try requireReleasedContacts(released, before: before, count: 1)
            let trace = released.windowTouchTrace.dropFirst(before.windowTouchTrace.count)
            let reachedEnd = trace.contains { $0.phase == "windowTouchMoved" && hypot($0.x - end.0, $0.y - end.1) <= 3 }
            try #require(!reachedEnd, "Interrupted input reached its old endpoint.")
            try await Task.sleep(nanoseconds: 500_000_000)
            try #require(try app.documents.read().windowTouchTrace.count == released.windowTouchTrace.count)
        }
        do {
            try process.start()
            _ = try await app.documents.waitFor("real moving raw contact before interruption") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.dropFirst(before.windowTouchTrace.count).contains {
                    $0.phase == "windowTouchMoved" && $0.x > start.0 + 2 && $0.x < end.0 - 10
                }
            }
            try #require(process.isRunning)
            var after = app.catalogue
            if stop == .interrupt { try process.signal(SIGINT) }
            else {
                after = try await changeDuoControls(app, change: stop == .fold ? .fold : .rotate,
                    afterInputRelease: stop == .fold ? { try await requireStoppedInput() } : nil)
            }
            if stop != .fold { try await requireStoppedInput() }
            try await app.freshTap()
            await process.finish()
            return after
        } catch { await process.finish(); throw error }
    }

    /// Returns the measured display after the change.
    private func selectedPair(_ app: PlaygroundControlsSession, twist: Bool, change: PlaygroundDuoChange) async throws -> DuoCatalogue {
        let frame = try await app.frame("feature.pad")
        let x = frame.x + frame.width / 2
        let y = frame.y + frame.height / 2
        let starts = [PlaygroundPairPoint(x: x - 32, y: y), PlaygroundPairPoint(x: x + 32, y: y)]
        var arguments: [String]
        if twist { arguments = ["gesture", "rotate", "-x", String(x), "-y", String(y), "--radius", "32", "--degrees", "60", "--duration", "8", "--delta", "0.5"] }
        else { arguments = ["gesture", "two-finger-hold", "-x", String(starts[0].x), "-y", String(y), "--x2", String(starts[1].x), "--y2", String(y), "--hold", "8"] }
        let before = try app.documents.read()
        let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: arguments + app.selection() + ["--udid", app.app.udid],
            directory: app.artifacts, name: "selected-pair-\(twist ? "twist" : "hold")-\(change.rawValue)")
        do {
            try process.start()
            _ = try await app.documents.waitFor("both real contacts before layout change") { value in
                let groups = Dictionary(grouping: value.windowTouchTrace.dropFirst(before.windowTouchTrace.count), by: \.contactID)
                guard value.activeWindowTouches == 2, groups.count == 2 else { return false }
                if !twist { return true }
                return groups.values.allSatisfy { rows in
                    guard let first = rows.first else { return false }
                    return rows.contains { $0.phase == "windowTouchMoved" && hypot($0.x - first.x, $0.y - first.y) > 2 }
                }
            }
            try #require(process.isRunning)
            let changed = try await changeDuoControls(app, change: change)
            try await process.wait(timeout: 15)
            try #require(process.exitCode != 0)
            let receipt = try process.receipt(PlaygroundControlsReceipt.self)
            try #require(receipt.outcome == "failedNoReplay" && receipt.error?.contains("staleContext") == true)
            try #require(receipt.cleanup == "releaseEnqueuedAndDrained" && receipt.quarantine == nil && receipt.enqueuedEventCount >= 1)
            let original = try #require(receipt.context)
            try original.requireMatch(app.catalogue)
            let released = try await app.documents.waitFor("both original contacts released") { $0.activeWindowTouches == 0 }
            try requireReleasedContacts(released, before: before, count: 2)
            if twist {
                let dy = 32 * sin(Double.pi / 3)
                let ends = [PlaygroundPairPoint(x: x - 16, y: y - dy), PlaygroundPairPoint(x: x + 16, y: y + dy)]
                let groups = Dictionary(grouping: released.windowTouchTrace.dropFirst(before.windowTouchTrace.count), by: \.contactID).values.sorted { ($0.first?.x ?? 0) < ($1.first?.x ?? 0) }
                for (index, rows) in groups.enumerated() {
                    let reached = rows.contains { $0.phase == "windowTouchMoved" && hypot($0.x - ends[index].x, $0.y - ends[index].y) <= 3 }
                    try #require(!reached)
                }
            } else { try #require(receipt.enqueuedEventCount == 1) }
            try await Task.sleep(nanoseconds: 500_000_000)
            try #require(try app.documents.read().windowTouchTrace.count == released.windowTouchTrace.count)
            try await app.freshTap()
            await process.finish()
            return changed
        } catch { await process.finish(); throw error }
    }
}

/// The `--verbose` receipt proves the owned release; the plain error only says input stopped.
private func requireRawDuoRelease(_ receipt: DuoCLIResponse, diagnostics: String, changedLayout: Bool) throws {
    let reason = try #require(receipt.error, "No native owned release receipt: \(diagnostics)")
    try #require(receipt.enqueuedEventCount > 0 && receipt.cleanup == "releaseEnqueuedAndDrained",
        "No native owned release receipt: \(diagnostics)")
    try #require(diagnostics.contains("Error: Input stopped.") || diagnostics.contains("Error: The screen changed during input."))
    if changedLayout { try #require(reason.contains("staleContext")) }
    else { try #require(reason.contains("cancelled") || reason.contains("CancellationError")) }
}
