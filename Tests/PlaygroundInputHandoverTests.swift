import CryptoKit
import Darwin
import Foundation
import Testing

/// Plain, selected and agent input taking turns on the Controls pad in one launch: a held contact of
/// one kind refuses the other kinds until its own UP, and each kind takes input after the others.
@Suite("Playground Input Handover E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundInputHandoverTests {
    @Test("Plain, selected and agent input hand over and refuse each other's held contacts")
    func inputHandover() async throws {
        let session = try await Self.open("handover")
        // The cold check stops the broker the launch started, so it runs first, before any plain input.
        if !isDuoPlaygroundE2EEnabled {
            try await controlsCheck("a cold broker refuses plain input while a selected contact is held") {
                try await Self.coldSelectedRetainedContactBlocksRaw(session)
            }
        }
        try await controlsCheck("a complete plain touch hands input to selected, plain and agent commands") {
            try await Self.completeRawSelectedAgentHandover(session)
        }
        try await controlsCheck("plain DOWN and MOVE keep one contact and refuse selected input until UP") {
            try await Self.rawRetainedContactBlocksSelected(session)
        }
        try await controlsCheck("a selected retained contact refuses plain input until its token UP") {
            try await Self.selectedRetainedContactBlocksRaw(session)
        }
    }

    private static func completeRawSelectedAgentHandover(_ session: PlaygroundAgentFeatureSession) async throws {
        let minimumRawHoldSeconds = 0.08
        do {
            let point = try await Self.point("feature.tap", in: session)
            let touch = ["touch", "--down", "--up"] + Self.coordinates(point)
            var before = try session.document.read()
            _ = try await session.rawCommand(touch)
            try await session.requireButtonTap(after: before)
            let firstRawAfter = try session.document.read()
            _ = try session.contacts(after: before, in: firstRawAfter, count: 1, minimumHold: minimumRawHoldSeconds)

            before = try session.document.read()
            let selected = try await session.command(touch + session.selectedFlags)
            try session.requireSelectedSuccess(selected, events: 2)
            try await session.requireButtonTap(after: before)

            before = try session.document.read()
            _ = try await session.rawCommand(touch)
            try await session.requireButtonTap(after: before)
            let secondRawAfter = try session.document.read()
            _ = try session.contacts(after: before, in: secondRawAfter, count: 1, minimumHold: minimumRawHoldSeconds)

            before = try session.document.read()
            let agent = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
                "--id", "feature.tap", "--element-type", "Button"])
            try session.requireHIDSuccess(agent, kind: "tap", events: 2)
            try await session.requireButtonTap(after: before)
        } catch {
            // Complete commands already attempted UP. Await readback without replaying input.
            await Self.requireReleasedAfterAttempt(session)
            throw error
        }
    }

    private static func rawRetainedContactBlocksSelected(_ session: PlaygroundAgentFeatureSession) async throws {
        let start = try await Self.point("feature.pad", in: session)
        let end = (x: start.x + 20, y: start.y)
        let initial = try session.document.read()
        var downAttempted = false
        var upAttempted = false
        var releasePoint = start
        do {
            downAttempted = true
            _ = try await session.rawCommand(["touch", "--down"] + Self.coordinates(start))
            let held = try await Self.heldContact(session, after: initial, at: start)
            let refused = try await session.command(["touch", "--down", "--up"]
                + Self.coordinates(start) + session.selectedFlags, allowFailure: true)
            let receipt = try session.rawReceipt(refused.output)
            // The broker holds the plain DOWN itself on every simulator in the matrix, so it refuses the
            // selected press before input rather than after failing to take the lease.
            try #require(refused.exitCode != 0 && receipt.outcome == "rejectedBeforeInput"
                && receipt.enqueuedEventCount == 0 && receipt.cleanup == "notNeeded"
                && receipt.error == "busy" && receipt.quarantine == nil)
            try Self.requireSameHeldContact(try session.document.read(), as: held)

            releasePoint = end
            _ = try await session.rawCommand(["touch", "--down"] + Self.coordinates(end))
            let moved = try await session.document.waitFor("the same raw contact moves") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.last?.phase == "windowTouchMoved"
                    && abs(($0.windowTouchTrace.last?.x ?? 0) - end.x) <= 2
                    && abs(($0.windowTouchTrace.last?.y ?? 0) - end.y) <= 2
            }
            try #require(moved.windowTouchTrace.last?.contactID == held.windowTouchTrace.last?.contactID)
            try #require(moved.count("windowTouchBegan") == initial.count("windowTouchBegan") + 1)

            upAttempted = true
            _ = try await session.rawCommand(["touch", "--up"] + Self.coordinates(end))
            let released = try await session.document.waitFor("raw UP releases its contact") { $0.activeWindowTouches == 0 }
            try Self.requireMovedPair(released, after: initial, start: start, end: end)
            _ = try await session.capture()
            let beforeTap = try session.document.read()
            let tapped = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
                "--id", "feature.tap", "--element-type", "Button"])
            try session.requireHIDSuccess(tapped, kind: "tap", events: 2)
            try await session.requireButtonTap(after: beforeTap)
        } catch {
            if downAttempted && !upAttempted {
                // Release only this possible contact. Do not repeat DOWN or a failed UP.
                await Self.cleanupRawContact(session, point: releasePoint)
            } else if upAttempted {
                await Self.requireReleasedAfterAttempt(session)
            }
            throw error
        }
    }

    private static func selectedRetainedContactBlocksRaw(_ session: PlaygroundAgentFeatureSession) async throws {
        // This check must not depend on a raw broker left by another check.
        let warmButton = try await Self.point("feature.tap", in: session)
        let beforeWarm = try session.document.read()
        _ = try await session.rawCommand(["touch", "--down", "--up"] + Self.coordinates(warmButton))
        try await session.requireButtonTap(after: beforeWarm)
        let point = try await Self.point("feature.pad", in: session)
        let initial = try session.document.read()
        var token: UUID?
        var upAttempted = false
        do {
            let down = try await session.command(["touch", "--down"]
                + Self.coordinates(point) + session.selectedFlags, allowFailure: true)
            let receipt = try session.rawReceipt(down.output)
            token = receipt.token
            try #require(down.exitCode == 0 && receipt.outcome == "retained"
                && receipt.enqueuedEventCount == 1 && receipt.cleanup == "notNeeded"
                && receipt.error == nil && receipt.quarantine == nil)
            let owned = try #require(token)
            let held = try await Self.heldContact(session, after: initial, at: point)
            try await Self.requireRawRefusal(["touch", "--down", "--up"] + Self.coordinates(point), in: session)
            try Self.requireSameHeldContact(try session.document.read(), as: held)

            upAttempted = true
            let up = try await session.command(["touch", "--up", "--contact-token", owned.uuidString]
                + Self.coordinates(point) + session.selectedFlags)
            let ended = try session.rawReceipt(up.output)
            try #require(up.exitCode == 0 && ended.outcome == "endedAndDrained"
                && ended.enqueuedEventCount == 2 && ended.cleanup == "notNeeded"
                && ended.error == nil && ended.quarantine == nil)
            let released = try await session.document.waitFor("selected token UP releases its contact") { $0.activeWindowTouches == 0 }
            let groups = try controlsContactGroups(released, before: initial, expected: 1)
            let rows = try #require(groups.first)
            let first = try #require(rows.first)
            let last = try #require(rows.last)
            try #require(first.contactID == held.windowTouchTrace.last?.contactID && last.contactID == first.contactID)
            try #require(hypot(first.x - point.x, first.y - point.y) <= 2
                && hypot(last.x - point.x, last.y - point.y) <= 2)
            // UIKit can omit a MOVE callback when the native MOVE keeps the same point.
            // The native receipt must still prove both MOVE and UP were drained.

            let button = try await Self.point("feature.tap", in: session)
            let beforeTap = try session.document.read()
            _ = try await session.rawCommand(["touch", "--down", "--up"] + Self.coordinates(button))
            try await session.requireButtonTap(after: beforeTap)
        } catch {
            if let token, !upAttempted {
                await Self.cleanupSelectedContact(session, token: token, point: point)
            } else if upAttempted {
                await Self.requireReleasedAfterAttempt(session)
            } else {
                Issue.record("Selected DOWN returned no usable token. Matching UP cannot be sent; input recovery remains unverified.")
            }
            throw error
        }
    }

    // MARK: - Cold broker (formerly PlaygroundColdInputHandoverTests)

    /// The selected DOWN starts a new broker, and the plain touch sent while it holds the contact is the
    /// first plain request that broker receives. Any broker already running for this CLI and simulator
    /// (started by this launch's agent reads, or left by an earlier test) is identified, proved idle and
    /// stopped first, so the check does not depend on what ran before it.
    private static func coldSelectedRetainedContactBlocksRaw(_ session: PlaygroundAgentFeatureSession) async throws {
        let setupDeadline = ProcessInfo.processInfo.systemUptime + 75
        let preparation = session.artifacts.appendingPathComponent("cold-preparation")
        try FileManager.default.createDirectory(at: preparation, withIntermediateDirectories: true)
        let udid = session.agent.udid
        try session.document.read().requireClear()
        // Every AXe read comes before the broker stops, so nothing but the DOWN can start the next one.
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element("feature.pad", in: state))
        let point = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let coordinates = ["-x", String(point.x), "-y", String(point.y)]
        // Read-only: no input is in flight or retained before any broker is stopped.
        try await Self.prepareColdBroker(deadline: setupDeadline, directory: preparation, name: "before-stop")
        let binary = try PlaygroundBroker.binary()
        for (index, broker) in try await PlaygroundBroker.all(binary: binary, udid: udid).enumerated() {
            try PlaygroundBroker.save(broker, in: preparation, name: "stopped-broker-\(index)")
            try await PlaygroundBroker.stop(broker)
        }
        let remaining = try await PlaygroundBroker.all(binary: binary, udid: udid)
        try #require(remaining.isEmpty, "A broker for this CLI and simulator is still running before the cold DOWN.")
        try await Self.prepareColdBroker(deadline: setupDeadline, directory: preparation, name: "before-down")
        let initial = try session.document.read()
        try initial.requireClear()
        try Self.requireSetupTime(setupDeadline)
        try #require(try await PlaygroundBroker.all(binary: binary, udid: udid).isEmpty,
            "A broker started before the cold DOWN.")
        var token: UUID?
        var upAttempted = false
        var raw: PlaygroundTestProcess?
        do {
            let down = try await session.command(["touch", "--down"] + coordinates + session.selectedFlags, allowFailure: true)
            let receipt = try session.rawReceipt(down.output)
            token = receipt.token
            try #require(down.exitCode == 0 && receipt.outcome == "retained" && receipt.enqueuedEventCount == 1
                && receipt.cleanup == "notNeeded" && receipt.error == nil && receipt.quarantine == nil)
            let owned = try #require(token)
            let started = try await PlaygroundBroker.only(binary: binary, udid: udid)
            try PlaygroundBroker.save(started, in: preparation, name: "broker-started-by-selected-down")
            let held = try await session.document.waitFor("selected contact before the first raw broker request") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.count > initial.windowTouchTrace.count
            }
            let began = Array(held.windowTouchTrace.dropFirst(initial.windowTouchTrace.count))
            try #require(began.count == 1 && began[0].phase == "windowTouchBegan" && began[0].hitView == "feature.pad")
            let name = "cold-raw-refusal-" + UUID().uuidString
            let argv = ["touch", "--down", "--up"] + coordinates + ["--udid", udid]
            try JSONEncoder().encode(argv).write(to: session.artifacts.appendingPathComponent(name + "-argv.json"))
            try Data(contentsOf: session.document.url).write(to: session.artifacts.appendingPathComponent(name + "-before.json"))
            let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: argv,
                directory: session.artifacts, name: name)
            raw = process
            try process.start()
            do {
                try await process.wait(timeout: 8)
            } catch {
                // Bound only this client. Do not let a startup wait reach the retained idle release.
                await Self.stopOwnedClient(process)
                let elapsed = ProcessInfo.processInfo.systemUptime - process.startedUptime
                let exitCode: Int32? = process.isRunning ? nil : process.exitCode
                try? JSONEncoder().encode(ColdRawRefusalRecord(exitCode: exitCode, elapsedSeconds: elapsed, timedOut: true))
                    .write(to: session.artifacts.appendingPathComponent(name + "-result.json"))
                try? Data(contentsOf: session.document.url).write(to: session.artifacts.appendingPathComponent(name + "-after-stop.json"))
                throw error
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - process.startedUptime
            let stdout = try process.output()
            let diagnostics = try process.diagnostics()
            try JSONEncoder().encode(ColdRawRefusalRecord(exitCode: process.exitCode, elapsedSeconds: elapsed, timedOut: false))
                .write(to: session.artifacts.appendingPathComponent(name + "-result.json"))
            try Data(contentsOf: session.document.url).write(to: session.artifacts.appendingPathComponent(name + "-after.json"))
            try #require(elapsed < 10 && process.exitCode != 0 && stdout.isEmpty
                && !diagnostics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            await process.finish()
            let stillHeld = try session.document.read()
            try #require(stillHeld.activeWindowTouches == 1 && stillHeld.windowTouchTrace == held.windowTouchTrace)
            try #require(stillHeld.pid == initial.pid && stillHeld.generation == initial.generation)
            try #require(try await PlaygroundBroker.only(binary: binary, udid: udid) == started,
                "The refused plain touch started or replaced a broker.")

            upAttempted = true
            let up = try await session.command(["touch", "--up", "--contact-token", owned.uuidString]
                + coordinates + session.selectedFlags)
            let ended = try session.rawReceipt(up.output)
            try #require(up.exitCode == 0 && ended.outcome == "endedAndDrained" && ended.enqueuedEventCount == 2
                && ended.cleanup == "notNeeded" && ended.error == nil && ended.quarantine == nil)
            let released = try await session.document.waitFor("matching selected UP after cold raw refusal") { $0.activeWindowTouches == 0 }
            let groups = try controlsContactGroups(released, before: initial, expected: 1)
            let rows = try #require(groups.first)
            try #require(rows.first?.contactID == began[0].contactID && rows.last?.contactID == began[0].contactID)
            let current = try await session.core.state()
            let button = try session.core.frame(of: session.core.element("feature.tap", in: current))
            let beforeTap = try session.document.read()
            _ = try await session.rawCommand(["touch", "--down", "--up", "-x", String(button.x + button.width / 2),
                "-y", String(button.y + button.height / 2)])
            try await session.requireButtonTap(after: beforeTap)
        } catch {
            if let raw { await Self.stopOwnedClient(raw) }
            if let token, !upAttempted {
                do {
                    _ = try await session.command(["touch", "--up", "--contact-token", token.uuidString]
                        + coordinates + session.selectedFlags)
                    _ = try await session.document.waitFor("matching selected UP during cold-proof cleanup") { $0.activeWindowTouches == 0 }
                } catch { Issue.record("Cold-proof matching UP cleanup failed: \(error)") }
            } else if upAttempted {
                do { _ = try await session.document.waitFor("release after the one selected UP attempt") { $0.activeWindowTouches == 0 } }
                catch { Issue.record("The selected UP attempt did not prove release: \(error)") }
            } else {
                Issue.record("Selected DOWN supplied no usable token; matching UP is unavailable.")
            }
            throw error
        }
    }

    private static func stopOwnedClient(_ process: PlaygroundTestProcess) async {
        if process.isRunning {
            do { try process.signal(SIGTERM); try await process.wait(timeout: 2) }
            catch {
                if process.isRunning {
                    do { try process.signal(SIGKILL); try await process.wait(timeout: 2) }
                    catch { Issue.record("The bounded cold-proof CLI did not stop: \(error)") }
                }
            }
        }
        await process.finish()
    }

    private static func requireSetupTime(_ deadline: TimeInterval) throws {
        try #require(ProcessInfo.processInfo.systemUptime < deadline, "Cold-test setup exceeded its shared 75-second allowance before DOWN.")
    }

    /// Read-only: waits until no input lease, legacy broker or quarantine is present. It never starts,
    /// stops or connects to a broker; the process check above proves the current broker is gone.
    private static func prepareColdBroker(deadline: TimeInterval, directory: URL, name: String) async throws {
        try requireSetupTime(deadline)
        let driver = try #require(ProcessInfo.processInfo.environment["AXE_COLD_BROKER_PREFLIGHT_PATH"])
        let developer = try #require(ProcessInfo.processInfo.environment["DEVELOPER_DIR"])
        let receipt = directory.appendingPathComponent(name + ".json")
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        let process = try PlaygroundTestProcess(executable: "/usr/bin/python3", arguments: [driver,
            "--cli", try TestHelpers.getAxePath(), "--udid", try TestHelpers.requireSimulatorUDID(),
            "--developer-directory", developer, "--wait-seconds", String(remaining), "--out", receipt.path],
            directory: directory, name: name)
        try process.start()
        do {
            try await process.wait(timeout: remaining + 1)
            let output = try process.output()
            try #require(process.exitCode == 0, "Read-only cold preflight failed: \(output)")
            await process.finish()
        } catch {
            await process.finish()
            throw error
        }
        try requireSetupTime(deadline)
        try requireColdPreflight(file: receipt.path)
    }

    private static func requireColdPreflight(file: String) throws {
        let receipt = try JSONDecoder().decode(ColdBrokerPreflight.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        let cli = URL(fileURLWithPath: try TestHelpers.getAxePath()).resolvingSymlinksInPath().path
        let actualHash = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: cli))).map { String(format: "%02x", $0) }.joined()
        let developer = try #require(ProcessInfo.processInfo.environment["DEVELOPER_DIR"])
        let currentDeveloper = URL(fileURLWithPath: developer).resolvingSymlinksInPath().path
        let currentTempRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("axe-hid-" + String(getuid())).path
        let recordedTempRoot = URL(fileURLWithPath: receipt.tempRoot).resolvingSymlinksInPath().path
        let age = Date().timeIntervalSince1970 - receipt.checkedUnixSeconds
        try #require(receipt.schemaVersion == 1, "Cold preflight schema differs: \(receipt.schemaVersion).")
        try #require(receipt.status == "COLD_BROKER_ABSENT" && !receipt.brokerAlive,
            "Cold preflight did not prove broker absence: \(receipt.status).")
        try #require(!receipt.legacyBrokerAlive && !receipt.commonLeaseHeld, "Cold preflight input ownership is not clear.")
        try #require(receipt.protocolVersion == 3, "Cold broker protocol differs: \(receipt.protocolVersion).")
        try #require(receipt.cliPath == cli, "Cold CLI path differs: recorded=\(receipt.cliPath), current=\(cli).")
        try #require(receipt.cliSHA256 == actualHash,
            "Cold CLI hash differs: recorded=\(receipt.cliSHA256), current=\(actualHash).")
        try #require(receipt.developerDirectory == currentDeveloper,
            "Cold developer directory differs: recorded=\(receipt.developerDirectory), current=\(currentDeveloper).")
        try #require(recordedTempRoot == currentTempRoot,
            "Cold temp root differs: recorded=\(receipt.tempRoot), normalized=\(recordedTempRoot), current=\(currentTempRoot).")
        let currentUDID = try TestHelpers.requireSimulatorUDID()
        try #require(receipt.udid == currentUDID, "Cold simulator differs: recorded=\(receipt.udid), current=\(currentUDID).")
        try #require(age >= 0 && age < 30, "Cold preflight age is outside 0..<30 seconds: \(age).")
        try #require(!receipt.inputSent && !receipt.brokerConnected && !receipt.processStopped,
            "Cold preflight changed a process or connected to input.")
    }

    // MARK: - Helpers

    private static func open(_ name: String) async throws -> PlaygroundAgentFeatureSession {
        let position: DuoPosition = isDuoPlaygroundE2EEnabled ? .inner90 : .outer0
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "handover-" + name, position: position)
        try await session.show("feature.showPad")
        try session.document.read().requireClear()
        return session
    }

    private static func point(_ identifier: String, in session: PlaygroundAgentFeatureSession) async throws -> (x: Double, y: Double) {
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element(identifier, in: state))
        try #require(frame.width > 40 && frame.height > 0)
        return (frame.x + frame.width / 2, frame.y + frame.height / 2)
    }

    private static func coordinates(_ point: (x: Double, y: Double)) -> [String] {
        ["-x", String(point.x), "-y", String(point.y)]
    }

    private static func heldContact(_ session: PlaygroundAgentFeatureSession, after before: PlaygroundControlsDocument,
                                    at point: (x: Double, y: Double)) async throws -> PlaygroundControlsDocument {
        let held = try await session.document.waitFor("one actual retained contact") {
            $0.activeWindowTouches == 1 && $0.windowTouchTrace.count > before.windowTouchTrace.count
        }
        try #require(held.pid == before.pid && held.generation == before.generation)
        try #require(held.windowTraceDropped == 0 && held.recognizerTraceDropped == 0)
        let added = Array(held.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
        try #require(added.count == 1 && added[0].phase == "windowTouchBegan" && added[0].hitView == "feature.pad")
        try #require(hypot(added[0].x - point.x, added[0].y - point.y) <= 2)
        return held
    }

    private static func requireSameHeldContact(_ after: PlaygroundControlsDocument, as held: PlaygroundControlsDocument) throws {
        try #require(after.pid == held.pid && after.generation == held.generation && after.activeWindowTouches == 1)
        try #require(after.windowTouchTrace == held.windowTouchTrace && after.windowTraceDropped == 0)
        try #require(after.count("tap") == held.count("tap"))
    }

    private static func requireMovedPair(_ after: PlaygroundControlsDocument, after before: PlaygroundControlsDocument,
                                         start: (x: Double, y: Double), end: (x: Double, y: Double)) throws {
        let groups = try controlsContactGroups(after, before: before, expected: 1)
        let rows = try #require(groups.first)
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        try #require(hypot(first.x - start.x, first.y - start.y) <= 2)
        try #require(hypot(last.x - end.x, last.y - end.y) <= 2)
        try #require(rows.contains { $0.phase == "windowTouchMoved" } && rows.allSatisfy { $0.hitView == "feature.pad" })
    }

    private static func requireRawRefusal(_ arguments: [String], in session: PlaygroundAgentFeatureSession) async throws {
        let name = "raw-refusal-" + UUID().uuidString
        let argv = arguments + ["--udid", session.agent.udid]
        try JSONEncoder().encode(argv).write(to: session.artifacts.appendingPathComponent(name + "-argv.json"))
        try Data(contentsOf: session.document.url).write(to: session.artifacts.appendingPathComponent(name + "-before.json"))
        let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: argv,
            directory: session.artifacts, name: name)
        do {
            try process.start()
            try await process.wait(timeout: 8)
            let elapsed = ProcessInfo.processInfo.systemUptime - process.startedUptime
            try #require(elapsed < 10, "Raw refusal exceeded its 10-second bound.")
            try JSONEncoder().encode(InputHandoverRawRefusalRecord(exitCode: process.exitCode, elapsedSeconds: elapsed))
                .write(to: session.artifacts.appendingPathComponent(name + "-result.json"))
            let stdout = try process.output()
            let diagnostics = try process.diagnostics()
            try #require(process.exitCode != 0 && stdout.isEmpty && !diagnostics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "Raw input was not refused with its empty stdout contract: \(diagnostics)")
            try Data(contentsOf: session.document.url).write(to: session.artifacts.appendingPathComponent(name + "-after.json"))
            await process.finish()
        } catch { await process.finish(); throw error }
    }

    private static func cleanupRawContact(_ session: PlaygroundAgentFeatureSession, point: (x: Double, y: Double)) async {
        do {
            _ = try await session.rawCommand(["touch", "--up"] + coordinates(point))
            _ = try await session.document.waitFor("normal raw UP cleanup") { $0.activeWindowTouches == 0 }
        } catch { Issue.record("Raw contact cleanup failed: \(error)") }
    }

    private static func cleanupSelectedContact(_ session: PlaygroundAgentFeatureSession, token: UUID,
                                                point: (x: Double, y: Double)) async {
        do {
            _ = try await session.command(["touch", "--up", "--contact-token", token.uuidString]
                + coordinates(point) + session.selectedFlags)
            _ = try await session.document.waitFor("normal selected UP cleanup") { $0.activeWindowTouches == 0 }
        } catch { Issue.record("Selected contact cleanup failed: \(error)") }
    }

    private static func requireReleasedAfterAttempt(_ session: PlaygroundAgentFeatureSession) async {
        do {
            _ = try await session.document.waitFor("release after the one UP attempt") { $0.activeWindowTouches == 0 }
        } catch { Issue.record("The one UP attempt did not prove release; input was not replayed: \(error)") }
    }
}

private struct InputHandoverRawRefusalRecord: Encodable {
    let exitCode: Int32
    let elapsedSeconds: Double
}

private struct ColdBrokerPreflight: Decodable {
    let schemaVersion: Int
    let status: String
    let cliPath: String
    let cliSHA256: String
    let udid: String
    let developerDirectory: String
    let tempRoot: String
    let protocolVersion: Int
    let brokerAlive: Bool
    let legacyBrokerAlive: Bool
    let commonLeaseHeld: Bool
    let checkedUnixSeconds: Double
    let inputSent: Bool
    let brokerConnected: Bool
    let processStopped: Bool
}

private struct ColdRawRefusalRecord: Encodable {
    let exitCode: Int32?
    let elapsedSeconds: Double
    let timedOut: Bool
}
