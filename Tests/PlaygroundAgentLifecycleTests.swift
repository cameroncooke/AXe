import Foundation
import Testing

/// Agent references across separate CLI processes, in one launch of the Controls page: the shared
/// table, replacement references, owners found with and without --expected-pid, invalidation by a
/// selected read, a raw edit and a broker exit, busy refusals, absolute expiry, and a new owner
/// after Home. Every call starts a new CLI process against the same warm simulator.
@Suite("Playground Agent Reference Lifecycle E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentLifecycleTests {
    @Test("Agent references keep their table, owner and lifetime rules across separate CLI calls")
    func referenceLifecycle() async throws {
        let session = try await open("lifecycle")
        try await controlsCheck("an old caller cannot remove the newer caller's table") {
            try await plainCaptureReplacesSharedTable(session)
        }
        try await controlsCheck("an action's replacement references work in the next call") {
            try await actionReplacementWorksAcrossCalls(session)
        }
        try await controlsCheck("an omitted PID captures, validates and replaces references") {
            try await automaticCaptureAndReferenceLifecycle(session)
        }
        try await controlsCheck("wrong, zero and negative PIDs send no input") {
            try await explicitPIDAssertionsRemainStrict(session)
        }
        try await controlsCheck("a PID-free batch keeps its first owner") {
            try await batchKeepsItsInitiallyDiscoveredOwner(session)
        }
        try await controlsCheck("a selected raw read invalidates references") {
            try await selectedReadInvalidatesReferences(session)
        }
        try await controlsCheck("concurrent calls are refused while an agent touch is held") {
            try await concurrentCallsDoNotInterruptOwnedInput(session)
        }
        try await controlsCheck("a broker exit loses old references safely") {
            try await brokerRestartInvalidatesReferences(session)
        }
        try await controlsCheck("PID-free selectors and focused typing find their owner") {
            try await selectorAndFocusedTypeDiscoverOwner(session)
        }
        try await session.resetForNextCheck()
        try await controlsCheck("a raw edit rejects a saved reference before any capture") {
            try await rawMutationRejectsReferenceWithoutRecapture(session)
        }
        try await session.resetForNextCheck()
        // Nothing else may call AXe during this check: it proves what an idle broker keeps.
        try await controlsCheck("references survive 35 idle seconds and expire at their deadline") {
            try await idleContinuityAndAbsoluteExpiry(session)
        }
        // Last: it leaves the app for Home and relaunches it.
        try await controlsCheck("Home and a relaunched app replace the owner") {
            try await homeAndAppChangesReplaceOwner(session)
        }
    }

    // MARK: - Checks

    private func idleContinuityAndAbsoluteExpiry(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await session.capture()
        let receivedAt = ProcessInfo.processInfo.systemUptime
        let button = try session.reference("feature.tap", in: initial.capture)
        let before = try session.document.read()
        try #require(initial.capture.expiresInSeconds > 50)

        // No CLI request keeps the broker active during this interval.
        try await wait(until: receivedAt + 35)
        let validated = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", initial.capture.snapshotID.uuidString])
        let result = try session.decodeAgent(validated.output)
        let current = try #require(result.data.capture)
        try #require(!result.didError && result.data.action == nil && result.data.cache.status == "validated")
        try #require(current.snapshotID == initial.capture.snapshotID && current.screenHash == initial.capture.screenHash)
        try #require(current.seq == initial.capture.seq && current.expiresInSeconds > 0)
        try #require(current.expiresInSeconds < initial.capture.expiresInSeconds - 30,
            "A validation read must not renew the reference lifetime.")
        try #require(try session.reference("feature.tap", in: current) == button)
        try #require(try session.document.read().inputState == before.inputState)

        let reused = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid),
            "--since-screen-hash", initial.capture.screenHash])
        let reusedResult = try session.decodeAgent(reused.output)
        let reusedCapture = try #require(reusedResult.data.capture)
        try #require(!reusedResult.didError && reusedResult.data.action == nil)
        try #require(reusedResult.data.cache.status == "reused" && !reusedResult.data.cache.requiresRefresh)
        try #require(reusedCapture.type == "runtime-snapshot-unchanged" && reusedCapture.rs == current.rs)
        try #require(reusedCapture.snapshotID == current.snapshotID && reusedCapture.screenHash == current.screenHash)
        try #require(reusedCapture.seq > current.seq && reusedCapture.expiresInSeconds > 0)
        try #require(reusedCapture.expiresInSeconds < current.expiresInSeconds,
            "An unchanged hash read must not renew the reference lifetime.")
        try #require(reusedCapture.targets.isEmpty && reusedCapture.scroll.isEmpty && reusedCapture.text.isEmpty)
        try #require(try session.document.read().inputState == before.inputState)

        // Waiting from receipt gives a later deadline than the server's capture time.
        try await wait(until: receivedAt + initial.capture.expiresInSeconds + 1)
        let expired = try await session.command(tapArguments(session, snapshot: initial.capture, ref: button), allowFailure: true)
        let refusal = try session.decodeAgent(expired.output)
        try #require(refusal.error?.code == "snapshotExpired" || refusal.error?.code == "snapshotMissing")
        try requireNoInput(refusal, output: expired, session: session, before: before)

        let fresh = try await session.capture()
        try #require(fresh.capture.snapshotID != initial.capture.snapshotID)
        try await tapButton(session, capture: fresh.capture, after: before)
    }

    private func plainCaptureReplacesSharedTable(_ session: PlaygroundAgentFeatureSession) async throws {
        let firstCaller = try AgentPlaygroundSession()
        let secondCaller = try AgentPlaygroundSession()
        let before = try session.document.read()
        let firstStarted = ProcessInfo.processInfo.systemUptime
        let first = try #require(try await firstCaller.capture(pid: session.pid).data.capture)
        let firstLifetime = try AgentPlaygroundTimedCapture(capture: first, requestStartedUptime: firstStarted)
        let second = try #require(try await secondCaller.capture(pid: session.pid).data.capture)
        try #require(first.snapshotID != second.snapshotID && first.screenHash == second.screenHash)
        try #require(second.seq > first.seq)

        let validated = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", second.snapshotID.uuidString])
        let sameTable = try #require(try session.decodeAgent(validated.output).data.capture)
        try #require(sameTable.snapshotID == second.snapshotID)
        try #require(try session.document.read().inputState == before.inputState)

        let ref = try session.reference("feature.tap", in: first)
        let stale = try await session.command(tapArguments(session, snapshot: first, ref: ref), allowFailure: true)
        let refusal = try session.decodeAgent(stale.output)
        try #require(refusal.error?.code == "snapshotMissing")
        try firstLifetime.requireUnexpired("after shared-table replacement refusal")
        try requireNoInput(refusal, output: stale, session: session, before: before)
        let afterRefusal = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", second.snapshotID.uuidString])
        let preserved = try session.decodeAgent(afterRefusal.output)
        try #require(!preserved.didError && preserved.data.capture?.snapshotID == second.snapshotID)
        let secondRef = try session.reference("feature.tap", in: second)
        let unknown = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", UUID().uuidString, "--ref", secondRef, "--tap-style", "physical"], allowFailure: true)
        let unknownRefusal = try session.decodeAgent(unknown.output)
        try #require(unknownRefusal.error?.code == "snapshotMissing")
        try requireNoInput(unknownRefusal, output: unknown, session: session, before: before)
        // The refused caller must not force the newer caller to capture again.
        try await tapButton(session, capture: second, after: before)
    }

    private func actionReplacementWorksAcrossCalls(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await session.capture()
        let before = try session.document.read()
        let first = try await tapButton(session, capture: initial.capture, after: before)
        let replacement = try #require(first.data.capture,
            "The stable playground Button must return a usable replacement capture.")
        try #require(replacement.snapshotID != initial.capture.snapshotID)
        try #require(!first.data.cache.requiresRefresh)
        let afterFirst = try session.document.read()
        let second = try await tapButton(session, capture: replacement, after: afterFirst)
        let secondReplacement = try #require(second.data.capture)
        try #require(secondReplacement.snapshotID != replacement.snapshotID && !second.data.cache.requiresRefresh)

        let afterSecond = try session.document.read()
        let oldRef = try session.reference("feature.tap", in: initial.capture)
        let stale = try await session.command(tapArguments(session, snapshot: initial.capture, ref: oldRef), allowFailure: true)
        let refusal = try session.decodeAgent(stale.output)
        try #require(refusal.error?.code == "snapshotMissing")
        try initial.requireUnexpired("after action-replacement refusal")
        try requireNoInput(refusal, output: stale, session: session, before: afterSecond)
        try await tapButton(session, capture: secondReplacement, after: afterSecond)
    }

    private func selectedReadInvalidatesReferences(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await session.capture()
        let before = try session.document.read()
        let selected = try await session.command(["describe-ui", "--expected-pid", String(session.pid)] + session.selectedFlags)
        let read = try session.rawReceipt(selected.output)
        try #require(read.outcome == "ready" && read.enqueuedEventCount == 0 && read.cleanup == "notNeeded" && read.error == nil)
        try #require(try session.document.read().inputState == before.inputState)
        let ref = try session.reference("feature.tap", in: initial.capture)
        let stale = try await session.command(tapArguments(session, snapshot: initial.capture, ref: ref), allowFailure: true)
        let refusal = try session.decodeAgent(stale.output)
        try #require(refusal.error?.code == "snapshotMissing")
        try initial.requireUnexpired("after selected-read invalidation refusal")
        try requireNoInput(refusal, output: stale, session: session, before: before)
        let fresh = try await session.capture()
        try await tapButton(session, capture: fresh.capture, after: before)
    }

    private func rawMutationRejectsReferenceWithoutRecapture(_ session: PlaygroundAgentFeatureSession) async throws {
        try await session.focusField()
        let initial = try await session.capture()
        let button = try session.reference("feature.tap", in: initial.capture)
        let before = try session.document.read()
        try #require(before.text.isEmpty && before.textFocused && before.activeWindowTouches == 0)

        _ = try await session.rawCommand(["key", "4"])
        let changed = try await session.document.waitFor("one real raw lowercase edit") { $0.text == "a" }
        try #require(changed.count("textChanged") == before.count("textChanged") + 1)
        try #require(changed.textFocused && changed.activeWindowTouches == 0)
        try #require(changed.windowTouchTrace == before.windowTouchTrace)
        try #require(changed.count("tap") == before.count("tap")
            && changed.slider == before.slider && changed.switchOn == before.switchOn)

        // No capture or AX read occurs between the raw edit and this saved action.
        try initial.requireUnexpired("before saved input after a raw edit")
        let stale = try await session.command(tapArguments(session, snapshot: initial.capture, ref: button), allowFailure: true)
        let refusal = try session.decodeAgent(stale.output)
        try #require(refusal.error?.code == "snapshotMissing" || refusal.error?.code == "screenChanged")
        try requireNoInput(refusal, output: stale, session: session, before: changed)
        try initial.requireUnexpired("after saved input refusal after a raw edit")

        // Keyboard focus can scroll the counter above its visible viewport.
        // Use the normal toolbar before capturing the recovery target.
        try await session.show("feature.showPad")
        let recoveryBefore = try session.document.read()
        try #require(recoveryBefore.text == "a"
            && recoveryBefore.count("textChanged") == changed.count("textChanged")
            && recoveryBefore.textFocused && recoveryBefore.activeWindowTouches == 0)
        let fresh = try await session.capture()
        try #require(fresh.capture.snapshotID != initial.capture.snapshotID)
        try await tapButton(session, capture: fresh.capture, after: recoveryBefore)
        let after = try session.document.read()
        try #require(after.text == "a" && after.count("textChanged") == changed.count("textChanged"))
    }

    private func concurrentCallsDoNotInterruptOwnedInput(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await session.capture()
        let before = try session.document.read()
        // The canonical view: the receipt check reads its kind, cleanup and cache state.
        let arguments = canonicalAgentArguments(["touch", "--down", "--up", "--delay", "4"]
            + (try session.contextArguments(initial, identifier: "feature.tap")))
            + ["--udid", session.agent.udid]
        try JSONEncoder().encode(arguments).write(to: session.artifacts.appendingPathComponent("owned-hold-argv.json"))
        let process = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: arguments,
            directory: session.artifacts, name: "owned-hold")
        do {
            try process.start()
            let held = try await session.document.waitFor("the agent owns one actual touch") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.count > before.windowTouchTrace.count
            }
            let added = Array(held.windowTouchTrace.dropFirst(before.windowTouchTrace.count))
            try #require(added.count == 1 && added[0].phase == "windowTouchBegan" && added[0].hitView == "feature.tap")
            try #require(held.count("tap") == before.count("tap") && process.isRunning)

            let ref = try session.reference("feature.tap", in: initial.capture)
            let competingCalls = [
                ["describe-ui", "--agent", "--expected-pid", String(session.pid)],
                tapArguments(session, snapshot: initial.capture, ref: ref),
            ]
            for arguments in competingCalls {
                let current = try session.document.read()
                try #require(process.isRunning && current.activeWindowTouches == 1,
                    "The owned touch ended before the competing request.")
                let output = try await session.command(arguments, allowFailure: true)
                let result = try session.decodeAgent(output.output)
                try #require(result.error?.code == "busy")
                try requireNoInput(result, output: output, session: session, before: held)
                try #require(process.isRunning, "The owned touch ended before its busy refusal returned.")
            }

            try await process.wait(timeout: 30)
            let completed = CommandOutput(output: try process.output(), exitCode: process.exitCode)
            try session.requireHIDSuccess(completed, kind: "hold", events: 2)
            try await session.requireButtonTap(after: before)
            let afterHold = try session.document.read()
            _ = try session.contacts(after: before, in: afterHold, count: 1, minimumHold: 3.8)
            let fresh = try await session.capture()
            try await tapButton(session, capture: fresh.capture, after: afterHold)
        } catch {
            await process.finish()
            throw error
        }
        await process.finish()
    }

    /// Formerly PlaygroundAgentBrokerRestartTests.
    private func brokerRestartInvalidatesReferences(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await session.capture()
        let before = try session.document.read()
        try before.requireClear()
        let binary = try PlaygroundBroker.binary()
        let owned = try await PlaygroundBroker.only(binary: binary, udid: session.agent.udid)

        // Confirm this broker still owns the capture and has no native action in flight.
        let validated = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", initial.capture.snapshotID.uuidString])
        let current = try session.decodeAgent(validated.output)
        try #require(!current.didError && current.data.action == nil && current.data.capture?.snapshotID == initial.capture.snapshotID)
        try #require(try session.document.read().inputState == before.inputState)
        let checked = try await PlaygroundBroker.only(binary: binary, udid: session.agent.udid, pid: owned.pid)
        try #require(checked == owned, "The broker process identity changed before termination.")
        try PlaygroundBroker.save(owned, in: session.artifacts, name: "broker-before-signal")
        try initial.requireUnexpired("before owned broker termination")

        // Recheck the kernel identity immediately before signalling this one idle worker.
        try #require(try session.document.read().inputState == before.inputState)
        try await PlaygroundBroker.stop(owned)
        try initial.requireUnexpired("after owned broker exit")
        try #require(try session.document.read().inputState == before.inputState)

        let ref = try session.reference("feature.tap", in: initial.capture)
        let stale = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
            "--snapshot-id", initial.capture.snapshotID.uuidString, "--ref", ref, "--tap-style", "physical"], allowFailure: true)
        let refusal = try session.decodeAgent(stale.output)
        try #require(stale.exitCode != 0 && refusal.didError && refusal.error?.code == "snapshotMissing")
        try #require(refusal.data.action == nil && refusal.data.capture == nil && refusal.data.cache.requiresRefresh)
        try #require(try session.document.read().inputState == before.inputState,
            "An old broker reference changed app state or touch history.")
        let replacement = try await PlaygroundBroker.only(binary: binary, udid: session.agent.udid)
        try #require(replacement != owned, "The request did not use a replacement broker process.")
        try PlaygroundBroker.save(replacement, in: session.artifacts, name: "broker-replacement")

        let fresh = try await session.capture()
        try #require(fresh.capture.snapshotID != initial.capture.snapshotID)
        let tapped = try await session.command(["tap"] + (try session.contextArguments(fresh, identifier: "feature.tap"))
            + ["--tap-style", "physical"])
        try session.requireHIDSuccess(tapped, kind: "tap", events: 2)
        try await session.requireButtonTap(after: before)
    }

    // MARK: - Checks without --expected-pid (formerly PlaygroundAutomaticPIDTests)

    private func automaticCaptureAndReferenceLifecycle(_ session: PlaygroundAgentFeatureSession) async throws {
        let before = try session.document.read()
        let initial = try await automaticCapture(session)
        let validated = try await session.command(["describe-ui", "--agent", "--snapshot-id",
            initial.capture.snapshotID.uuidString])
        let validation = try session.decodeAgent(validated.output)
        try #require(!validation.didError && validation.data.action == nil)
        try #require(validation.data.cache.status == "validated"
            && validation.data.capture?.snapshotID == initial.capture.snapshotID
            && validation.data.capture?.applicationPID == session.pid)
        let reused = try await session.command(["describe-ui", "--agent", "--since-screen-hash",
            initial.capture.screenHash])
        let reuse = try session.decodeAgent(reused.output)
        try #require(!reuse.didError && reuse.data.cache.status == "reused")
        try #require(reuse.data.capture?.snapshotID == initial.capture.snapshotID
            && reuse.data.capture?.applicationPID == session.pid)
        try #require(try session.document.read().inputState == before.inputState)

        let first = try await automaticTap(session, capture: initial.capture, before: before)
        let replacement = try #require(first.data.capture)
        try #require(replacement.snapshotID != initial.capture.snapshotID
            && replacement.applicationPID == session.pid && !first.data.cache.requiresRefresh)
        let afterFirst = try session.document.read()
        let second = try await automaticTap(session, capture: replacement, before: afterFirst)
        let secondReplacement = try #require(second.data.capture)
        try #require(secondReplacement.snapshotID != replacement.snapshotID
            && secondReplacement.applicationPID == session.pid && !second.data.cache.requiresRefresh)
        let afterSecond = try session.document.read()
        let old = try await session.command(automaticTapArguments(session, capture: initial.capture), allowFailure: true)
        try requireNoAutomaticInput(old, session: session, before: afterSecond, codes: ["snapshotMissing"])
        try initial.requireUnexpired("after omitted-PID replacement refusal")
    }

    private func explicitPIDAssertionsRemainStrict(_ session: PlaygroundAgentFeatureSession) async throws {
        let before = try session.document.read()
        let correct = try await session.command(["describe-ui", "--agent", "--expected-pid", String(session.pid)])
        let correctResult = try session.decodeAgent(correct.output)
        let current = try #require(correctResult.data.capture)
        try #require(!correctResult.didError && current.applicationPID == session.pid)
        let wrong = try await session.command(automaticTapArguments(session, capture: current)
            + ["--expected-pid", String(Int32.max)], allowFailure: true)
        try requireNoAutomaticInput(wrong, session: session, before: before, codes: ["contextChanged"])
        for invalid in ["0", "-1"] {
            let output = try await session.command(["describe-ui", "--agent", "--expected-pid", invalid], allowFailure: true)
            try #require(output.exitCode != 0)
            try #require(try session.document.read().inputState == before.inputState)
        }
        // A tap by a fresh reference with the right PID is the previous checks' tapButton.
    }

    private func homeAndAppChangesReplaceOwner(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await automaticCapture(session)
        let before = try session.document.read()
        let home = try await session.command(["button", "home"] + session.selectedFlags)
        let homeReceipt = try session.rawReceipt(home.output)
        try #require(homeReceipt.outcome == "enqueuedAndDrained" && homeReceipt.enqueuedEventCount == 2
            && homeReceipt.cleanup == "notNeeded" && homeReceipt.error == nil && homeReceipt.quarantine == nil)
        let stale = try await session.command(automaticTapArguments(session, capture: initial.capture), allowFailure: true)
        try requireNoAutomaticInput(stale, session: session, before: before,
            codes: ["snapshotMissing", "contextChanged", "observationFailed"])
        try initial.requireUnexpired("after Home refused the old app reference")
        let homeCapture = try await captureAfterLeaving(session)
        try #require(try session.document.read().inputState == before.inputState)

        let reopened = try await open("app-after-home")
        let openedState = try reopened.document.read()
        let fresh = try await automaticCapture(reopened)
        try #require(fresh.capture.applicationPID == reopened.pid
            && fresh.capture.applicationPID != homeCapture.applicationPID
            && fresh.capture.snapshotID != homeCapture.snapshotID)
        let oldPage = try await reopened.command(["describe-ui", "--agent", "--snapshot-id",
            homeCapture.snapshotID.uuidString], allowFailure: true)
        try requireNoAutomaticInput(oldPage, session: reopened, before: openedState, codes: ["snapshotMissing"])
        _ = try await automaticTap(reopened, capture: fresh.capture, before: openedState)
    }

    private func selectorAndFocusedTypeDiscoverOwner(_ session: PlaygroundAgentFeatureSession) async throws {
        let before = try session.document.read()
        let selector = try await session.command(["tap", "--agent", "--id", "feature.tap",
            "--element-type", "Button", "--tap-style", "physical"])
        try session.requireHIDSuccess(selector, kind: "tap", events: 2)
        try await session.requireButtonTap(after: before)
        try #require(try session.decodeAgent(selector.output).data.capture?.applicationPID == session.pid)

        try await session.focusField()
        let focused = try session.document.read()
        let field = try await automaticCapture(session)
        let typed = try await session.command(["type", "q7", "--agent", "--snapshot-id",
            field.capture.snapshotID.uuidString, "--ref", try session.reference("feature.text", in: field.capture)])
        try session.requireHIDSuccess(typed, kind: "typeText", events: 4)
        let after = try await session.document.waitFor("two exact automatic-owner edits") {
            $0.text == focused.text + "q7" && $0.activeWindowTouches == 0
        }
        try #require(after.count("textChanged") == focused.count("textChanged") + 2
            && after.pid == focused.pid && after.generation == focused.generation
            && after.windowTouchTrace == focused.windowTouchTrace
            && after.count("tap") == focused.count("tap") && after.slider == focused.slider
            && after.switchOn == focused.switchOn)
        try #require(try session.decodeAgent(typed.output).data.capture?.applicationPID == session.pid)
    }

    private func batchKeepsItsInitiallyDiscoveredOwner(_ session: PlaygroundAgentFeatureSession) async throws {
        let file = session.artifacts.appendingPathComponent("automatic-pid-steps.json")
        try Data(#"{"steps":[{"action":"tap","id":"feature.tap"},{"action":"tap","id":"feature.tap"}]}"#.utf8)
            .write(to: file, options: .withoutOverwriting)
        let before = try session.document.read()
        let output = try await session.command(["batch", "--agent", "--file", file.path])
        let result = try session.decodeAgent(output.output)
        try #require(!result.didError && result.data.capture?.applicationPID == session.pid
            && !result.data.cache.requiresRefresh)
        let line = try #require(output.output.split(separator: "\n").first { $0.first == "{" })
        let batch = try JSONDecoder().decode(AutomaticPIDBatchEnvelope.self, from: Data(line.utf8)).data.batch
        try #require(batch.totalSteps == 2 && batch.completedSteps == 2 && batch.stoppedAt == nil
            && !batch.replayed && !batch.rolledBack && batch.steps.count == 2)
        try #require(batch.steps.map(\.index) == [1, 2]
            && Set(batch.steps.map(\.requestID)).count == 2)
        for step in batch.steps {
            let action = try #require(step.receipt)
            try #require(step.status == "completed" && step.context == session.initialContext
                && action.kind == "tap" && action.outcome == "enqueuedAndDrained"
                && action.enqueuedEventCount == 2 && action.cleanup == "notNeeded" && !action.replayed)
        }
        let after = try await session.document.waitFor("two ordered Button callbacks and released contacts") {
            $0.count("tap") == before.count("tap") + 2 && $0.activeWindowTouches == 0
        }
        _ = try session.contacts(after: before, in: after, count: 2)
        try #require(after.pid == before.pid && after.generation == before.generation
            && after.text == before.text && after.count("textChanged") == before.count("textChanged")
            && after.slider == before.slider && after.switchOn == before.switchOn)
    }

    // MARK: - Helpers

    private func open(_ name: String) async throws -> PlaygroundAgentFeatureSession {
        try await PlaygroundAgentFeatureSession.open(caseName: "lifecycle-" + name,
            position: isDuoPlaygroundE2EEnabled ? .inner90 : .outer0)
    }

    private func tapArguments(_ session: PlaygroundAgentFeatureSession, snapshot: AgentPlaygroundCapture, ref: String) -> [String] {
        ["tap", "--agent", "--expected-pid", String(session.pid), "--snapshot-id", snapshot.snapshotID.uuidString,
         "--ref", ref, "--tap-style", "physical"]
    }

    @discardableResult
    private func tapButton(_ session: PlaygroundAgentFeatureSession, capture: AgentPlaygroundCapture,
                           after before: PlaygroundControlsDocument) async throws -> AgentPlaygroundResult {
        let ref = try session.reference("feature.tap", in: capture)
        let output = try await session.command(tapArguments(session, snapshot: capture, ref: ref))
        try session.requireHIDSuccess(output, kind: "tap", events: 2)
        try await session.requireButtonTap(after: before)
        return try session.decodeAgent(output.output)
    }

    private func requireNoInput(_ result: AgentPlaygroundResult, output: CommandOutput,
                                session: PlaygroundAgentFeatureSession, before: PlaygroundControlsDocument) throws {
        try #require(output.exitCode != 0 && result.didError && result.data.action == nil)
        try #require(result.data.capture == nil && result.data.cache.requiresRefresh)
        try #require(try session.document.read().inputState == before.inputState,
            "A refused reference changed real app state or touch history.")
    }

    private func wait(until deadline: TimeInterval) async throws {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return }
            try await Task.sleep(for: .seconds(min(remaining, 20)))
        }
    }

    private func automaticCapture(_ session: PlaygroundAgentFeatureSession) async throws -> AgentPlaygroundTimedCapture {
        let started = ProcessInfo.processInfo.systemUptime
        let output = try await session.command(["describe-ui", "--agent"])
        let result = try session.decodeAgent(output.output)
        let value = try #require(result.data.capture)
        try #require(!result.didError && result.data.action == nil && value.applicationPID == session.pid)
        let timed = try AgentPlaygroundTimedCapture(capture: value, requestStartedUptime: started)
        try timed.requireUnexpired("after automatic app capture")
        return timed
    }

    /// Home answers once its press has drained, but the app stays frontmost while it animates away:
    /// measured on iOS 27.3, PID-free captures read the app for about 0.8 s, refuse one read
    /// observationFailed, then read SpringBoard. Read-only captures repeat until another app owns the
    /// screen; no input is sent.
    private func captureAfterLeaving(_ session: PlaygroundAgentFeatureSession) async throws -> AgentPlaygroundCapture {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var last = "no capture"
        repeat {
            let reply = try await session.command(["describe-ui", "--agent"], allowFailure: true)
            last = reply.output
            if reply.exitCode == 0 {
                let result = try session.decodeAgent(reply.output)
                if let capture = result.data.capture, !result.didError, result.data.action == nil,
                   capture.applicationPID > 0, capture.applicationPID != session.pid { return capture }
            }
            try await Task.sleep(for: .milliseconds(250))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("No other app owned the screen within 10 s of Home: \(last)")
    }

    private func automaticTapArguments(_ session: PlaygroundAgentFeatureSession, capture: AgentPlaygroundCapture) throws -> [String] {
        ["tap", "--agent", "--snapshot-id", capture.snapshotID.uuidString,
            "--ref", try session.reference("feature.tap", in: capture), "--tap-style", "physical"]
    }

    private func automaticTap(_ session: PlaygroundAgentFeatureSession, capture: AgentPlaygroundCapture,
                              before: PlaygroundControlsDocument) async throws -> AgentPlaygroundResult {
        let output = try await session.command(try automaticTapArguments(session, capture: capture))
        try session.requireHIDSuccess(output, kind: "tap", events: 2)
        try await session.requireButtonTap(after: before)
        let after = try session.document.read()
        try #require(after.pid == before.pid && after.generation == before.generation && after.activeWindowTouches == 0)
        return try session.decodeAgent(output.output)
    }

    private func requireNoAutomaticInput(_ output: CommandOutput, session: PlaygroundAgentFeatureSession,
                                         before: PlaygroundControlsDocument, codes: [String]) throws {
        let result = try session.decodeAgent(output.output)
        try #require(output.exitCode != 0 && result.didError && result.data.action == nil
            && result.data.capture == nil && result.data.cache.requiresRefresh)
        try #require(codes.contains(result.error?.code ?? ""))
        try #require(try session.document.read().inputState == before.inputState)
    }
}

private struct AutomaticPIDBatchEnvelope: Decodable {
    struct Payload: Decodable { let batch: Batch }
    struct Batch: Decodable {
        struct Step: Decodable {
            let index: Int
            let status: String
            let requestID: UUID
            let context: DuoContext?
            let receipt: AgentPlaygroundResult.Action?
        }
        let totalSteps: Int
        let completedSteps: Int
        let stoppedAt: Int?
        let replayed: Bool
        let rolledBack: Bool
        let steps: [Step]
    }
    let data: Payload
}
