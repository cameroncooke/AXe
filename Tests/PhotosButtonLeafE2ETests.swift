import Foundation
import Testing

/// The real Photos permission prompt, which another process owns, opened once for each way of
/// denying it: a fresh agent reference to the leaf Deny row, a selected `tap --id` that resolves the
/// Button's single child, and an agent label selector. Each opening also checks how AXe reports the
/// prompt's owner to a caller still pointing at the app. Every CLI call runs under the process
/// observer, and one read-only check at the end proves no call left a process behind.
@Suite("Photos Button leaf E2E", .serialized, .enabled(if: isE2EEnabled))
struct PhotosButtonLeafE2ETests: Sendable {
    private enum Denial: String, CaseIterable, Sendable {
        /// Formerly normalPermission(selectedID: false).
        case leafReference = "leaf-reference"
        /// Formerly normalPermission(selectedID: true).
        case selectedID = "selected-id"
        /// Formerly PlaygroundAgentSystemOwnerTests.photosPermissionOwner.
        case labelSelector = "label-selector"
    }

    @Test("A system Photos prompt's Deny button works by agent reference, selected ID and agent label selector")
    func photosPermissionPrompt() async throws {
        let cli = try TestHelpers.getAxePath()
        let root = try #require(ProcessInfo.processInfo.environment["AXE_E2E_ARTIFACT_DIR"])
        // One directory holds every observed command's receipt, so one final check covers them all.
        let proof = URL(fileURLWithPath: root).appendingPathComponent("photos-proof-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: proof, withIntermediateDirectories: true)
        var errors: [String] = []
        var primary: Error?
        var udid: String?
        for denial in Denial.allCases {
            let result = await run(denial, cli: cli, proof: proof)
            udid = result.udid ?? udid
            errors += result.cleanup.errors.map { denial.rawValue + ": " + $0 }
            if !result.cleanup.closed {
                errors.append(denial.rawValue + ": owned-process verification was not accepted because the Photos prompt is not proved closed")
            }
            if let error = result.primary { primary = error }
            if result.primary != nil || !result.cleanup.closed || !result.cleanup.errors.isEmpty { break }
        }
        if errors.isEmpty, let udid {
            let context = CleanupContext(cli: cli, udid: udid, appPID: 0, documentURL: proof, artifacts: proof)
            errors += await Task { await verifyProcesses(context: context) }.value
        }
        let record = Outcome(primaryError: primary.map { String(describing: $0) }, errors: errors,
            accepted: primary == nil && errors.isEmpty)
        try? JSONEncoder().encode(record).write(to: proof.appendingPathComponent("photos-outcome.json"), options: .atomic)
        if let primary {
            if errors.isEmpty { throw primary }
            throw TestError.unexpectedState("Primary failure: \(primary). Prompt cleanup: \(errors.joined(separator: "; "))")
        }
        try #require(errors.isEmpty, "Prompt cleanup failed: \(errors.joined(separator: "; "))")
    }

    private struct PromptResult {
        let udid: String?
        let primary: Error?
        let cleanup: Cleanup
    }

    /// One opening of the prompt, from a reset permission to the app taking input again, then the
    /// owned cleanup that proves the prompt closed. It never repeats an attempted Deny.
    private func run(_ denial: Denial, cli: String, proof: URL) async -> PromptResult {
        let session: PlaygroundAgentExamplesSession
        let before: PlaygroundAgentExamplesDocument
        do {
            let udid = try TestHelpers.requireSimulatorUDID()
            let reset = ["xcrun", "simctl", "privacy", udid, "reset", "photos", "com.cameroncooke.AxePlayground"]
            let resetResult = try await CommandRunner.run(reset.map(shellQuote).joined(separator: " "), timeout: 15)
            try #require(resetResult.exitCode == 0)
            session = try await PlaygroundAgentExamplesSession.open()
            before = try session.document.read()
            try #require(before.photosStatus == 0 && before.activeWindowTouches == 0)
        } catch {
            return PromptResult(udid: nil, primary: error, cleanup: Cleanup(closed: true))
        }
        let context = CleanupContext(cli: cli, udid: session.app.udid, appPID: session.pid,
            documentURL: session.document.url, artifacts: proof)
        var requestAttempted = false
        var delivery = DenyDelivery.notAttempted
        var primary: Error?
        do {
            if denial == .leafReference {
                // The visible example has two separate Same buttons. They must remain ambiguous.
                let duplicate = try await command(["tap", "--agent", "--expected-pid", String(session.pid),
                    "--label", "Same", "--element-type", "Button"], context: context, name: "duplicate-refusal")
                let refusal = try session.decode(duplicate.output)
                try #require(duplicate.exitCode != 0 && refusal.didError && refusal.error?.code == "targetAmbiguous"
                    && refusal.data.action == nil)
                try #require(try session.document.read() == before)
            }

            // This taps the normal visible button. The app uses the public asynchronous Photos request.
            requestAttempted = true
            let requested = try await command(["tap", "--agent", "--expected-pid", String(session.pid),
                "--id", "agent-examples.photos"], context: context, name: denial.rawValue + "-request")
            let request = try session.decode(requested.output)
            let requestAction = try #require(request.data.action)
            try #require(requested.exitCode == 0 && !request.didError && requestAction.kind == "tap"
                && requestAction.enqueuedEventCount == 2 && requestAction.outcome == "enqueuedAndDrained"
                && requestAction.cleanup == "notNeeded" && !requestAction.replayed)
            // Photos opens asynchronously. The completed tap can still return an app capture.
            if let capture = request.data.capture { try #require(capture.applicationPID == session.pid) }
            else { try #require(request.data.cache.requiresRefresh) }

            // Each wait yields the executor; it sends no input and never changes the expected PID.
            let ownerReply = try await waitForOwner(session: session, context: context, name: denial.rawValue)
            let details = try AgentOwnerDiagnostic.decode(ownerReply.output)
            let observation = try #require(details.data.observation)
            let owner = try #require(observation.observedPID)
            try #require(observation.outcome == "processChanged" && observation.expectedPID == session.pid && owner != session.pid)
            try #require(!observation.attempts.isEmpty && observation.attempts.allSatisfy {
                $0.rootPID == owner && $0.outcome == "processChanged" && $0.endUptime >= $0.startUptime
            })
            try #require(details.nextSteps.contains { $0.contains("describe-ui --agent") && $0.contains("fresh snapshot") })

            switch denial {
            case .leafReference, .selectedID:
                delivery = try await denyByLeaf(selectedID: denial == .selectedID, session: session,
                    context: context, owner: owner) { delivery = $0 }
            case .labelSelector:
                delivery = try await denyByLabel(session: session, context: context, owner: owner,
                    before: before) { delivery = $0 }
            }
            _ = try await session.document.waitFor("normal Photos denial and released app input") {
                $0.photosStatus == 2 && $0.activeWindowTouches == 0
            }
            // The app records the denial while the prompt is still leaving; wait until it is frontmost again.
            _ = try await session.captureWhenFrontmost()
            try await session.tap("agent-examples.tap")
            _ = try await session.document.waitFor("one button callback after Photos closes") {
                $0.taps == before.taps + 1 && $0.activeWindowTouches == 0
            }
        } catch { primary = error }
        let cleanupRequestAttempted = requestAttempted
        let cleanupDelivery = delivery
        let cleanup = await Task {
            await cleanupPrompt(context: context, requestAttempted: cleanupRequestAttempted, delivery: cleanupDelivery,
                name: denial.rawValue)
        }.value
        return PromptResult(udid: session.app.udid, primary: primary, cleanup: cleanup)
    }

    /// The owner's capture lists the Deny Button and its single child as two tap rows with the same
    /// body, and the raw tree shows the pair with one leaf. Then either a fresh agent reference to the
    /// later (leaf) row, or a selected `tap --id`, denies.
    private func denyByLeaf(selectedID: Bool, session: PlaygroundAgentExamplesSession, context: CleanupContext,
                            owner: Int32, mark: (DenyDelivery) -> Void) async throws -> DenyDelivery {
        let name = selectedID ? "selected-id" : "leaf-reference"
        let captureReply = try await waitForPrompt(session: session, context: context, owner: owner, name: name)
        let captured = try session.decode(captureReply.output)
        let capture = try #require(captured.data.capture)
        let promptContext = try #require(try decode(Envelope.self, captureReply.output).data?.context)
        let rows = try capture.targets.map(AgentPlaygroundRow.init).filter { $0.identifier == "kTCCServicePhotos-deny-button" }
        let available = rows.filter { $0.action == "tap" }
        try #require(rows.count == 2 && available.count == 2 && Set(rows.map(\.ref)).count == 2)
        let initialBodies = Set(capture.targets.filter { $0.contains("|kTCCServicePhotos-deny-button") }.map {
            $0.split(separator: "|", omittingEmptySubsequences: false).dropFirst().joined(separator: "|")
        })
        try #require(initialBodies.count == 1)

        let flags = ["--input-mode", "selected", "--screen-id", String(promptContext.screenID),
            "--screen-uuid", promptContext.screenUUID.uuidString, "--verbose"]
        let rawReply = try await command(["describe-ui", "--expected-pid", String(owner)] + flags,
            context: context, name: name + "-raw-chain")
        let raw = try decode(Envelope.self, rawReply.output)
        let roots = try #require(raw.ax?.roots)
        func flatten(_ node: RawNode) -> [RawNode] { [node] + node.children.flatMap(flatten) }
        let deny = roots.flatMap(flatten).filter { $0.identifier == "kTCCServicePhotos-deny-button" }
        try #require(deny.count == 2 && deny.filter { $0.children.isEmpty }.count == 1)

        let arguments: [String]
        if selectedID {
            arguments = ["tap", "--id", "kTCCServicePhotos-deny-button", "--element-type", "Button", "--expected-pid", String(owner)] + flags
        } else {
            // The raw read can replace broker state. Get a new immutable reference immediately before input.
            let freshReply = try await waitForPrompt(session: session, context: context, owner: owner, name: name + "-fresh")
            let fresh = try #require(try session.decode(freshReply.output).data.capture)
            let matches = try fresh.targets.map { ($0, try AgentPlaygroundRow($0)) }.filter {
                $0.1.identifier == "kTCCServicePhotos-deny-button"
            }
            try #require(matches.count == 2 && Set(matches.map { $0.1.ref }).count == 2)
            try #require(matches.allSatisfy { $0.1.action == "tap" })
            let rowBodies = Set(matches.map {
                $0.0.split(separator: "|", omittingEmptySubsequences: false).dropFirst().joined(separator: "|")
            })
            try #require(rowBodies.count == 1)
            // Equal target priority preserves native preorder: the matching child follows its parent.
            let leaf = try #require(matches.last?.1)
            arguments = ["tap", "--agent", "--expected-pid", String(owner), "--snapshot-id", fresh.snapshotID.uuidString, "--ref", leaf.ref]
        }
        mark(.inputPossible)
        let denied = try await command(arguments, context: context, name: name + "-deny")
        try #require(denied.exitCode == 0)
        if selectedID {
            let result = try decode(Envelope.self, denied.output)
            let validation = try #require(result.ax?.validation)
            try #require(result.outcome == "enqueuedAndDrained" && result.enqueuedEventCount == 2
                && result.cleanup == "notNeeded" && validation.matchKind == "singleChildButtonLeaf"
                && validation.expectedPID == owner && validation.hitPID == owner
                && validation.frontmostPID == owner && validation.confirmedHitPID == owner)
        } else {
            let result = try session.decode(denied.output)
            let action = try #require(result.data.action)
            try #require(!result.didError && action.outcome == "enqueuedAndDrained"
                && action.enqueuedEventCount == 2 && action.cleanup == "notNeeded" && !action.replayed)
        }
        return .completed
    }

    /// A caller still pointing at the app is refused, with the prompt's owner named; a PID-free capture
    /// finds the owner's Deny button; an agent label selector with the owner's PID denies. One proved
    /// zero-input screen or target change permits one fresh read and one new request by ID.
    private func denyByLabel(session: PlaygroundAgentExamplesSession, context: CleanupContext, owner: Int32,
                             before: PlaygroundAgentExamplesDocument, mark: (DenyDelivery) -> Void) async throws -> DenyDelivery {
        let wrong = try await command(["describe-ui", "--agent", "--expected-pid", String(session.pid)],
            context: context, name: "label-selector-wrong-pid")
        let wrongEnvelope = try session.decode(wrong.output)
        try #require(wrong.exitCode != 0 && wrongEnvelope.didError && wrongEnvelope.error?.code == "observationFailed"
            && wrongEnvelope.data.action == nil && wrongEnvelope.data.capture == nil)
        let wrongObservation = try #require(try AgentOwnerDiagnostic.decode(wrong.output).data.observation)
        try #require(wrongObservation.expectedPID == session.pid && wrongObservation.observedPID == owner
            && wrongObservation.outcome == "processChanged")
        let currentReply = try await waitForPrompt(session: session, context: context, owner: nil, name: "label-selector")
        let current = try #require(try session.decode(currentReply.output).data.capture)
        try #require(current.applicationPID == owner)
        let denyDeadline = ProcessInfo.processInfo.systemUptime + 30
        mark(.inputPossible)
        var denied = try await denyCommand(["tap", "--agent", "--expected-pid", String(owner),
            "--label-regex", "^Don.t Allow$", "--element-type", "Button"],
            context: context, name: "label-selector-deny", deadline: denyDeadline)
        if isZeroInputScreenChange(denied, appPID: session.pid, generation: before.generation) {
            mark(.provedNoInput)
            // A proved zero-input refusal permits one new observation and a new request.
            let refreshedReply = try await command(["describe-ui", "--agent", "--expected-pid", String(owner)],
                context: context, name: "label-selector-deny-refresh", deadline: denyDeadline)
            let refreshedEnvelope = try session.decode(refreshedReply.output)
            let refreshed = try #require(refreshedEnvelope.data.capture)
            try #require(refreshedReply.exitCode == 0 && !refreshedEnvelope.didError
                && refreshed.applicationPID == owner
                && refreshed.targets.contains { $0.contains("|tap|") && $0.hasSuffix("|kTCCServicePhotos-deny-button") })
            mark(.inputPossible)
            denied = try await denyCommand(["tap", "--agent", "--expected-pid", String(owner),
                "--id", "kTCCServicePhotos-deny-button", "--element-type", "Button"],
                context: context, name: "label-selector-deny-after-refresh", deadline: denyDeadline)
        }
        if isZeroInputScreenChange(denied, appPID: session.pid, generation: before.generation) {
            mark(.provedNoInput)
        }
        let deniedEnvelope = try session.decode(denied.output.output)
        let deniedAction = try #require(deniedEnvelope.data.action)
        try #require(denied.output.exitCode == 0 && !deniedEnvelope.didError
            && deniedAction.kind == "tap" && deniedAction.outcome == "enqueuedAndDrained"
            && deniedAction.enqueuedEventCount == 2 && deniedAction.cleanup == "notNeeded" && !deniedAction.replayed)
        return .completed
    }

    private func observedOwner(in output: String, expectedPID: Int32) -> Int32? {
        guard let value = try? decode(Envelope.self, output), let observation = value.data?.observation,
              observation.expectedPID == expectedPID, observation.outcome == "processChanged",
              let owner = observation.observedPID, owner > 0, owner != expectedPID,
              !observation.attempts.isEmpty, observation.attempts.allSatisfy({
                  $0.rootPID == owner && $0.outcome == "processChanged"
              }) else { return nil }
        return owner
    }

    private func waitForOwner(session: PlaygroundAgentExamplesSession, context: CleanupContext,
                              name: String) async throws -> CommandOutput {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        repeat {
            try Task.checkCancellation()
            let reply = try await command(["describe-ui", "--agent", "--view", "full", "--expected-pid", String(session.pid)],
                context: context, name: name + "-wait-system-owner-" + UUID().uuidString, deadline: deadline)
            if observedOwner(in: reply.output, expectedPID: session.pid) != nil { return reply }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("The asynchronous Photos request did not expose a measured system owner")
    }

    /// Reads with the owner's PID, or with none when `owner` is nil, until the owner's capture lists Deny.
    private func waitForPrompt(session: PlaygroundAgentExamplesSession, context: CleanupContext, owner: Int32?,
                               name: String) async throws -> CommandOutput {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        let observed = owner.map { ["--expected-pid", String($0)] } ?? []
        repeat {
            try Task.checkCancellation()
            let reply = try await command(["describe-ui", "--agent", "--view", "full"] + observed,
                context: context, name: name + "-wait-prompt-" + UUID().uuidString, deadline: deadline)
            if reply.exitCode == 0, let capture = try? session.decode(reply.output).data.capture,
               capture.applicationPID > 0, owner == nil || capture.applicationPID == owner,
               capture.targets.contains(where: { $0.contains("kTCCServicePhotos-deny-button") }) { return reply }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("Normal Photos prompt did not become visible for its expected owner")
    }

    private enum DenyDelivery: Sendable {
        case notAttempted, provedNoInput, inputPossible, completed
    }

    private struct DenyAttempt {
        let output: CommandOutput
        let before: PlaygroundAgentExamplesDocument
        let after: PlaygroundAgentExamplesDocument
    }

    /// A screen-change refusal before input: typed code, no events and clean release. When AXe could
    /// read the screen, the reply carries it as a new table; otherwise it asks for a refresh.
    private func isZeroInputScreenChange(_ attempt: DenyAttempt, appPID: Int32, generation: UUID) -> Bool {
        guard attempt.before.pid == appPID, attempt.before.generation == generation,
              attempt.before.photosStatus == 0, attempt.before == attempt.after,
              let envelope = try? decode(AgentPlaygroundResult.self, attempt.output.output),
              attempt.output.exitCode != 0, envelope.schema == "axe.output.agent-result", envelope.schemaVersion == "1",
              envelope.didError, ["screenChanged", "targetChanged"].contains(envelope.error?.code ?? ""),
              envelope.data.capture == nil
                ? envelope.data.cache.requiresRefresh
                : envelope.data.cache.status == "refreshed" && !envelope.data.cache.requiresRefresh,
              let action = envelope.data.action, action.kind == "tap", action.outcome == "failedBeforeInput",
              action.enqueuedEventCount == 0, action.cleanup == "notNeeded", !action.replayed else { return false }
        return true
    }

    private func denyCommand(_ arguments: [String], context: CleanupContext, name: String,
        deadline: Double) async throws -> DenyAttempt {
        let beforeBytes = try Data(contentsOf: context.documentURL)
        let before = try JSONDecoder().decode(PlaygroundAgentExamplesDocument.self, from: beforeBytes)
        try beforeBytes.write(to: context.artifacts.appendingPathComponent(name + "-before.json"), options: .withoutOverwriting)
        do {
            let output = try await command(arguments, context: context, name: name, deadline: deadline)
            let afterBytes = try Data(contentsOf: context.documentURL)
            try afterBytes.write(to: context.artifacts.appendingPathComponent(name + "-after.json"), options: .withoutOverwriting)
            let after = try JSONDecoder().decode(PlaygroundAgentExamplesDocument.self, from: afterBytes)
            return DenyAttempt(output: output, before: before, after: after)
        } catch {
            try? Data(contentsOf: context.documentURL).write(
                to: context.artifacts.appendingPathComponent(name + "-after-failure.json"), options: .withoutOverwriting)
            throw error
        }
    }

    private struct CleanupContext: Sendable {
        let cli: String
        let udid: String
        let appPID: Int32
        let documentURL: URL
        let artifacts: URL
    }
    private struct Cleanup: Encodable, Sendable {
        var closed = false
        var denyAttempted = false
        var errors: [String] = []
        let purpose = "Owned normal prompt dismissal only; not acceptance evidence"
    }
    private struct Outcome: Encodable {
        let primaryError: String?
        let errors: [String]
        let accepted: Bool
    }

    /// Cleanup never changes the primary result and never repeats possible or uncertain input.
    /// One fresh normal Deny is allowed only when no Deny was attempted or zero input was proved.
    private func cleanupPrompt(context: CleanupContext, requestAttempted: Bool,
        delivery: DenyDelivery, name: String) async -> Cleanup {
        var result = Cleanup()
        result.denyAttempted = delivery != .notAttempted
        var maySendDeny = delivery == .notAttempted || delivery == .provedNoInput
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        do {
            repeat {
                let reply = try await command(["describe-ui", "--agent", "--view", "full", "--expected-pid", String(context.appPID)],
                    context: context, name: name + "-cleanup-observe-" + UUID().uuidString, deadline: deadline)
                if reply.exitCode == 0, let capture = try? decode(AgentPlaygroundResult.self, reply.output).data.capture,
                   capture.applicationPID == context.appPID,
                   try (!requestAttempted || JSONDecoder().decode(PlaygroundAgentExamplesDocument.self, from: Data(contentsOf: context.documentURL)).photosStatus != 0) {
                    result.closed = true
                    return result
                }
                if maySendDeny, ProcessInfo.processInfo.systemUptime < deadline,
                   let owner = observedOwner(in: reply.output, expectedPID: context.appPID) {
                    let promptReply = try await command(["describe-ui", "--agent", "--view", "full", "--expected-pid", String(owner)],
                        context: context, name: name + "-cleanup-prompt-" + UUID().uuidString, deadline: deadline)
                    if promptReply.exitCode == 0, let capture = try? decode(AgentPlaygroundResult.self, promptReply.output).data.capture,
                       capture.applicationPID == owner,
                       capture.targets.contains(where: { $0.contains("kTCCServicePhotos-deny-button") }) {
                        // An observation can overrun the soft cleanup deadline. Do not start late input.
                        guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                        result.denyAttempted = true
                        maySendDeny = false
                        do {
                            let denied = try await command(["tap", "--agent", "--expected-pid", String(owner),
                                "--id", "kTCCServicePhotos-deny-button", "--element-type", "Button"],
                                context: context, name: name + "-cleanup-deny", deadline: deadline)
                            let envelope = try decode(AgentPlaygroundResult.self, denied.output)
                            guard denied.exitCode == 0, !envelope.didError,
                                  let action = envelope.data.action, action.outcome == "enqueuedAndDrained",
                                  action.enqueuedEventCount == 2, action.cleanup == "notNeeded", !action.replayed else {
                                throw TestError.unexpectedState("The owned normal Deny cleanup did not return clean input; see cleanup-deny diagnostics")
                            }
                        } catch { result.errors.append("Normal Deny cleanup failed: " + String(describing: error)) }
                    }
                }
                // Do not let cancellation skip prompt cleanup. This pause is read-only and bounded.
                await Task.detached { try? await Task.sleep(nanoseconds: 50_000_000) }.value
            } while ProcessInfo.processInfo.systemUptime < deadline
            result.errors.append("The normal Photos prompt was not proved closed before the cleanup deadline")
        } catch { result.errors.append("Prompt cleanup observation failed: " + String(describing: error)) }
        return result
    }

    private struct DeferredCommandReceipt: Decodable {
        let schemaVersion: Int
        let cliPID: Int32
        let cliExitCode: Int32
        let directCLIReaped: Bool
        let groupCheckDeferred: Bool
        let owned: [MediaOwnedProcess]
        let forcedCleanup: [MediaForcedCleanup]
        let failures: [String]
    }

    /// Return at direct CLI exit. An idle reusable broker does not delay UI observations.
    private func command(_ arguments: [String], context: CleanupContext, name: String,
        deadline: Double? = nil) async throws -> CommandOutput {
        let observer = try #require(ProcessInfo.processInfo.environment["AXE_MEDIA_PROCESS_OBSERVER_PATH"])
        let remaining = (deadline ?? (ProcessInfo.processInfo.systemUptime + 30)) - ProcessInfo.processInfo.systemUptime
        try #require(remaining > 0, "No UI command starts after its observation deadline")
        let limit = min(30, remaining)
        let argv = [context.cli] + canonicalAgentArguments(arguments) + ["--udid", context.udid]
        try JSONEncoder().encode(argv).write(to: context.artifacts.appendingPathComponent(name + "-argv.json"), options: .withoutOverwriting)
        let receiptURL = context.artifacts.appendingPathComponent(name + "-ownership.json")
        let process = try PlaygroundTestProcess(executable: "/usr/bin/env", arguments: ["python3", observer,
            "--receipt", receiptURL.path, "--timeout", String(limit), "--defer-group-check", "--"] + argv,
            directory: context.artifacts, name: name)
        do {
            try process.start()
            // The extra five seconds permit test process cleanup after a failed direct-command deadline.
            try await process.wait(timeout: limit + 5)
            let receipt = try JSONDecoder().decode(DeferredCommandReceipt.self, from: Data(contentsOf: receiptURL))
            try #require(receipt.schemaVersion == 1 && receipt.directCLIReaped && receipt.groupCheckDeferred
                && receipt.forcedCleanup.isEmpty && receipt.failures.isEmpty
                && !receipt.owned.isEmpty && receipt.owned.contains { $0.pid == receipt.cliPID }
                && process.exitCode == receipt.cliExitCode)
            let result = CommandOutput(output: try process.diagnostics(), exitCode: receipt.cliExitCode)
            await process.finish()
            return result
        } catch { await process.finish(); throw error }
    }

    /// One read-only ownership check after every prompt is proved closed. It cannot signal product processes.
    private func verifyProcesses(context: CleanupContext) async -> [String] {
        do {
            let observer = try #require(ProcessInfo.processInfo.environment["AXE_MEDIA_PROCESS_OBSERVER_PATH"])
            let name = "final-processes"
            // The final capture retains its broker for the 60-second reference lifetime. This suite also
            // runs in the matrix's standalone check package, which does not link the AXe module.
            let limit = 75.0
            let receipt = context.artifacts.appendingPathComponent(name + "-ownership.json")
            let process = try PlaygroundTestProcess(executable: "/usr/bin/env", arguments: ["python3", observer,
                "--receipt", receipt.path, "--timeout", String(limit), "--verify-deferred-directory", context.artifacts.path,
                "--", context.cli, "--udid", context.udid], directory: context.artifacts, name: name)
            do {
                try process.start()
                try await process.wait(timeout: limit + 5)
                let diagnostics = try process.diagnostics()
                try #require(process.exitCode == 0, "Final owned-process verification failed: \(diagnostics)")
                _ = try PlaygroundMediaProcess.requireClean(directory: context.artifacts, name: name)
                await process.finish()
                return []
            } catch { await process.finish(); throw error }
        } catch { return ["Final owned-process verification failed: " + String(describing: error)] }
    }

    private struct RawNode: Decodable {
        let identifier: String?
        let children: [RawNode]
        enum CodingKeys: String, CodingKey { case identifier = "AXUniqueId", children }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            identifier = try values.decodeIfPresent(String.self, forKey: .identifier)
            children = try values.decodeIfPresent([RawNode].self, forKey: .children) ?? []
        }
    }

    private struct Envelope: Decodable {
        struct Payload: Decodable {
            struct Observation: Decodable {
                struct Attempt: Decodable { let rootPID: Int32; let outcome: String }
                let expectedPID: Int32
                let observedPID: Int32?
                let outcome: String
                let attempts: [Attempt]
            }
            let observation: Observation?
            let context: DuoContext?
        }
        struct AX: Decodable {
            struct Validation: Decodable {
                let matchKind: String
                let expectedPID: Int32
                let hitPID: Int32
                let frontmostPID: Int32
                let confirmedHitPID: Int32?
            }
            let roots: [RawNode]?
            let validation: Validation?
        }
        let data: Payload?
        let ax: AX?
        let outcome: String?
        let enqueuedEventCount: Int?
        let cleanup: String?
    }
    private func decode<Value: Decodable>(_ type: Value.Type, _ output: String) throws -> Value {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Value.self, from: Data(line.utf8)) { return value }
        }
        throw TestError.invalidJSON("No Photos proof envelope")
    }
}

private struct AgentOwnerDiagnostic: Decodable {
    struct Payload: Decodable { let observation: Observation? }
    struct Observation: Decodable {
        struct Attempt: Decodable {
            let rootPID: Int32
            let outcome: String
            let startUptime: Double
            let endUptime: Double
        }
        let expectedPID: Int32
        let observedPID: Int32?
        let outcome: String
        let attempts: [Attempt]
    }
    let data: Payload
    let nextSteps: [String]
    static func decode(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) { return value }
        }
        throw TestError.invalidJSON("No owner observation envelope: \(output)")
    }
}
