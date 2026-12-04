import Foundation
import FBControlCore
import FBSimulatorControl

/// Main-actor ownership keeps simulator objects on the same boundary as the existing CLI.
/// The admission guard remains set across suspension, including context reads and cleanup.
@MainActor
final class SelectedHIDOwner {
    let brokerID = UUID()
    private let simulatorUDID: String
    private let logger: AxeLogger
    private let dependencies: SelectedAXDependencies
    private let transportOwner: FBSimulatorHIDTransportOwner
    private let sliderValueOwner = SelectedSliderValueOwner()
    private var admission = SelectedHIDAdmission()
    private var lease: HIDInputLease?
    private var session: FBSimulatorHIDSession?
    private var feed: FBSimulatorHIDNativeFreshnessProvider?
    private var quarantined = false
    /// `dtuhidd` runs, or never needs starting, on this simulator; see `open`.
    private var dtuhidSettled = false

    /// A pause after a legacy keyboard or batch part, so the simulator takes it before the next one:
    /// 25 ms, or AXE_HID_STABILIZATION_MS up to 1 s.
    private static func waitForStabilization(logger: AxeLogger) async throws {
        var milliseconds: UInt64 = 25
        if let value = ProcessInfo.processInfo.environment["AXE_HID_STABILIZATION_MS"], let parsed = UInt64(value) {
            milliseconds = min(parsed, 1000)
        }
        guard milliseconds > 0 else { return }
        logger.info().log("Applying stabilization delay of \(milliseconds)ms...")
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }
    private var maintainingRetainedInput = false
    private var batchRunning = false
    /// What closing the last ordinary batch released; nil while none has closed.
    private var lastOrdinaryBatchCleanup: String?
    private var quarantineReceipt: SelectedHIDQuarantine?
    private var lastRequest: SelectedHIDRequest?
    private var libraryToken: FBSimulatorHIDContactToken?
    private var observation: FBSimulatorHIDSessionObservation?
    private var lastActivity: TimeInterval
    private(set) var shouldStop = false
    var isBusy: Bool { admission.inFlight || maintainingRetainedInput || batchRunning || shouldStop || quarantined }
    var currentTime: TimeInterval { dependencies.now() }

    /// `setUpLog` says how this owner's new connections read the simulator's log for their set-up,
    /// so a first key waits for it; see `ConnectionSetUpLog`.
    enum SetUpLog {
        /// Connections do not read it.
        case none
        /// The long-running helper: a reader is started now, ahead of the first connection.
        case startingNow
    }

    init(simulatorUDID: String, logger: AxeLogger, dependencies: SelectedAXDependencies? = nil,
         setUpLog: SetUpLog = .none) {
        self.simulatorUDID = simulatorUDID; self.logger = logger
        let transportOwner: FBSimulatorHIDTransportOwner
        switch setUpLog {
        case .startingNow:
            transportOwner = FBSimulatorHIDTransportOwner(startSetUpLog: { ConnectionSetUpLog.start() })
        case .none:
            transportOwner = FBSimulatorHIDTransportOwner()
        }
        self.transportOwner = transportOwner
        self.dependencies = dependencies ?? .live(transportOwner: transportOwner)
        lastActivity = self.dependencies.now()
    }

    /// The owner decides success: a result that misses its contract returns as a failure.
    func perform(_ incoming: SelectedHIDRequest, batchTap: (any AgentOwnedTapAdmission)?) async -> SelectedHIDResponse {
        guard incoming.ax != nil || incoming.keyboard != nil || incoming.agentAdmission != nil else {
            return SelectedHIDContract.checked(await performRequest(incoming, batchTap: batchTap), for: incoming)
        }
        // A read or input that names its application keeps to it for the whole call, in either half of
        // an iPhone Duo's split view; one that names none keeps to the app that is frontmost at its start.
        let pid = incoming.agentAdmission?.expectedPID ?? incoming.ax?.expectedPID ?? incoming.keyboard?.expectedPID
        let bound = FBAXBoundApplication(pid: pid)
        var response = await FBAXBoundApplication.$current.withValue(bound) {
            SelectedHIDContract.checked(await performRequest(incoming, batchTap: batchTap), for: incoming)
        }
        response.splitView = bound.splitView?.map(SelectedSplitViewHalf.init)
        return response
    }

    private func performRequest(_ incoming: SelectedHIDRequest,
                                batchTap: (any AgentOwnedTapAdmission)?) async -> SelectedHIDResponse {
        var request = incoming
        if incoming.activeDisplay == true {
            do {
                guard !shouldStop, !quarantined, !maintainingRetainedInput, !batchRunning else { throw SelectedHIDFailure.busy }
                request = try await bindActiveDisplay(incoming)
            } catch {
                // A helper that cannot list the simulator's displays in time refused every request that
                // followed for as long as it lived (the 2 December full run, one boot of the Duo). It
                // sent nothing, so it stops after this reply and the next command starts a new helper.
                if Self.isDisplayTimeout(error) {
                    shouldStop = true
                    logger.info().log("Selected broker retiring after a display read timed out; request=\(incoming.requestID). No input was sent.")
                }
                return response(incoming, outcome: "rejectedBeforeInput", error: error)
            }
        }
        do {
            guard !shouldStop, !quarantined, !maintainingRetainedInput, !batchRunning else { throw SelectedHIDFailure.busy }
            if batchTap != nil {
                guard request.ax?.kind == .tap, request.agentAdmission == nil else {
                    throw SelectedHIDFailure.invalid("Owned batch admission requires a reference tap")
                }
            }
            try admission.enter(request)
            lastRequest = request
        }
        catch { return response(request, outcome: "rejectedBeforeInput", error: error) }
        defer { admission.finish(); lastActivity = dependencies.now() }
        if request.ordinaryTouch != nil { return await performOrdinaryTouch(request) }
        if request.agentAdmission != nil, request.ax == nil, request.keyboard == nil {
            do {
                try acquireLease()
                let result = await AgentModeNativeOperation.perform(request, simulatorUDID: simulatorUDID,
                    brokerID: brokerID, logger: logger, transportOwner: transportOwner)
                if result.cleanup == "uncertain" {
                    await transportOwner.close()
                    return quarantine(result, request: request)
                }
                if result.error != nil, !Self.sentNothing(result) { await transportOwner.invalidate() }
                clear()
                return result
            } catch {
                let result = response(request, outcome: "rejectedBeforeInput", error: error)
                if lease != nil { await transportOwner.invalidate() }
                clear()
                return result
            }
        }
        if request.ax != nil || request.hinge != nil || request.keyboard != nil || request.rotation != nil {
            do {
                try acquireLease()
                if request.hinge != nil || request.rotation != nil { await transportOwner.invalidate() }
                let result: SelectedHIDResponse
                if request.ax?.kind == .sliderPercentage {
                    result = await SelectedAXOperation.perform(request, simulatorUDID: simulatorUDID,
                        brokerID: brokerID, logger: logger, valueOwner: sliderValueOwner, transportOwner: transportOwner)
                } else {
                    result = await dependencies.execute(request, simulatorUDID, brokerID, logger, batchTap)
                }
                let rotationNeedsInputQuarantine = result.rotation?.failure?.delivery == .uncertain
                    && !isStateOnlyRotationFailure(result, request: request)
                if result.cleanup == "uncertain" || result.ax?.slider?.delivery == "uncertain" || result.ax?.sliderValue?.delivery == "uncertain" || result.hinge?.failure?.delivery == .uncertain || rotationNeedsInputQuarantine {
                    await transportOwner.close()
                    return quarantine(result, request: request)
                }
                if result.error != nil, !Self.sentNothing(result) { await transportOwner.invalidate() }
                let retire = requiresRetirement(after: result, request: request)
                clear()
                if retire {
                    shouldStop = true
                    logger.info().log("Selected broker retiring after terminal AX read failure; request=\(request.requestID), broker=\(brokerID). No input was sent or replayed.")
                }
                return result
            } catch {
                let result = response(request, outcome: "rejectedBeforeInput", error: error)
                if lease != nil { await transportOwner.invalidate() }
                clear()
                return result
            }
        }
        var beforeCount = 0
        var buttonExecution: SelectedButtonExecutionEvidence?
        do {
            if request.expectedContext != nil, session != nil {
                throw SelectedHIDFailure.invalid("Context-bound input requires a fresh complete session")
            }
            let ordinaryKeyboardEvents = try request.ordinaryKeyboard?.primitives()
            try Task.checkCancellation()
            if session == nil { try await open(request) }
            guard let session, let observation else { throw SelectedHIDFailure.invalid("Missing owned session") }
            beforeCount = await session.status().enqueuedEventCount
            let receipt: FBSimulatorHIDSessionReceipt
            switch request.operation {
            case .complete:
                if let ordinaryKeyboardEvents {
                    // Keep the raw keyboard lifecycle, including repeated modifier credits and boundary checks.
                    receipt = try await session.executeLegacyKeyboard(.composite(ordinaryKeyboardEvents.map(\.event)))
                    try await Self.waitForStabilization(logger: logger)
                    try await session.validateLegacyBatchBoundary()
                    break
                }
                let event = try request.completeEvent(observation: observation)
                _ = try FBSimulatorHIDSession.preflight(event, observation: observation)
                receipt = try await session.execute(event)
            case .begin:
                receipt = try await session.begin(at: request.primitives[0].point)
                guard let token = receipt.token else { throw SelectedHIDFailure.invalid("Library did not return the retained token") }
                libraryToken = token
                admission.retain(request, token: UUID())
            case .move:
                guard let libraryToken else { throw SelectedHIDFailure.invalidToken }
                receipt = try await session.move(libraryToken, to: request.primitives[0].point)
            case .end:
                guard let libraryToken else { throw SelectedHIDFailure.invalidToken }
                // The library validates this point before sending; failure releases owned input.
                _ = try await session.move(libraryToken, to: request.primitives[0].point)
                receipt = try await session.end(libraryToken)
            case .close:
                receipt = try await session.close()
            }
            let count = await session.status().enqueuedEventCount - beforeCount
            let finishes = request.operation == .complete || request.operation == .end || request.operation == .close
            var cleanup = receipt.cleanup.rawValue
            if finishes {
                cleanup = try await session.close().cleanup.rawValue
                guard cleanup != "uncertain" else { throw SelectedHIDFailure.invalid("Cleanup outcome is uncertain") }
            }
            if request.button != nil, let execution = await session.executionEvidence() {
                buttonExecution = SelectedButtonExecutionEvidence(execution: execution, cleanup: await session.cleanupEvidence())
            }
            let result = response(request, outcome: receipt.outcome.rawValue, count: count, cleanup: cleanup, includeToken: !finishes, buttonExecution: buttonExecution)
            if finishes { await feed?.closeAndWait(); clear() }
            return result
        } catch {
            var cleanup = "notNeeded"
            var count = 0
            if let session {
                let status = await session.status(); count = max(0, status.enqueuedEventCount - beforeCount)
                if let closed = try? await session.close() { cleanup = closed.cleanup.rawValue }
                else { cleanup = "uncertain" }
                if request.button != nil, let execution = await session.executionEvidence() {
                    buttonExecution = SelectedButtonExecutionEvidence(execution: execution, cleanup: await session.cleanupEvidence())
                }
            }
            let result = response(request, outcome: "failedNoReplay", count: count, cleanup: cleanup, error: error, includeToken: false, buttonExecution: buttonExecution)
            await feed?.closeAndWait()
            if cleanup == "uncertain" {
                await transportOwner.close()
                return quarantine(result, request: request)
            }
            if lease != nil { await transportOwner.invalidate() }
            clear()
            // A retained token cannot be retried through a replacement session.
            return result
        }
    }

    private func performOrdinaryTouch(_ request: SelectedHIDRequest) async -> SelectedHIDResponse {
        var beforeCount = 0
        do {
            guard let touch = request.ordinaryTouch, let expected = request.expectedContext else {
                throw SelectedHIDFailure.invalid("Missing measured touch payload")
            }
            let hadContact = admission.origin == .ordinaryTouch
            if session == nil { try await open(request) }
            guard let session, let observation else { throw SelectedHIDFailure.invalid("Missing owned touch session") }
            beforeCount = await session.status().enqueuedEventCount
            guard expected == SelectedHIDContext(observation) else {
                throw SelectedHIDFailure.invalid("The simulator's screen changed while the touch was held")
            }
            // An unpaired up cannot release input owned by another selected route.
            // Do not send it on a replacement display after idle invalidation.
            let receipt: FBSimulatorHIDSessionReceipt
            if touch.up && !touch.down && !hadContact {
                receipt = try await session.close()
            } else {
                receipt = try await session.submitOwnedPart(touch.event())
            }
            let count = await session.status().enqueuedEventCount - beforeCount
            if touch.up {
                let cleanup = try await session.close().cleanup.rawValue
                guard cleanup != "uncertain" else { throw SelectedHIDFailure.invalid("Touch cleanup is uncertain") }
                let result = response(request, outcome: hadContact || touch.down ? receipt.outcome.rawValue : "noOwnedContact",
                    count: count, cleanup: cleanup)
                await feed?.closeAndWait()
                clear()
                return result
            }
            admission.retain(request, token: admission.token ?? UUID(), origin: .ordinaryTouch)
            return response(request, outcome: receipt.outcome.rawValue, count: count)
        } catch {
            var cleanup = "notNeeded"
            var count = 0
            if let session {
                let status = await session.status()
                count = max(0, status.enqueuedEventCount - beforeCount)
                if let closed = try? await session.close() { cleanup = closed.cleanup.rawValue }
                else { cleanup = "uncertain" }
            }
            let result = response(request, outcome: "failedNoReplay", count: count, cleanup: cleanup, error: error)
            await feed?.closeAndWait()
            if cleanup == "uncertain" {
                await transportOwner.close()
                return quarantine(result, request: request)
            }
            if lease != nil { await transportOwner.invalidate() }
            clear()
            return result
        }
    }

    func maintain(retainingAgentSnapshot: Bool) async {
        guard !quarantined, !admission.inFlight, !maintainingRetainedInput, !batchRunning else { return }
        if admission.token != nil, let feed, let observation {
            do { try feed.validateCurrentRevision(expected: observation) }
            catch {
                maintainingRetainedInput = true
                await releaseInvalidRetainedInput(error)
                return
            }
        }
        let idleTimeout: TimeInterval = admission.origin == .ordinaryTouch ? 60 : 30
        guard dependencies.now() - lastActivity >= idleTimeout else { return }
        // A live reference table retains the process, never an idle touch.
        if retainingAgentSnapshot, admission.token == nil { return }
        await shutdown()
    }

    private func releaseInvalidRetainedInput(_ error: Error) async {
        defer { maintainingRetainedInput = false; lastActivity = dependencies.now() }
        var cleanup = "uncertain"
        if let session, let receipt = try? await session.close() { cleanup = receipt.cleanup.rawValue }
        await feed?.closeAndWait()
        logger.info().log("Retained input invalidated; cleanup=\(cleanup); reason=\(error)")
        if cleanup == "uncertain" {
            let result = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: UUID(), brokerID: brokerID,
                outcome: "retainedContextCleanupUncertain", token: nil, enqueuedEventCount: 0,
                cleanup: cleanup, error: String(describing: error), context: observation.map(SelectedHIDContext.init))
            await transportOwner.close()
            _ = quarantine(result, request: lastRequest)
            return
        }
        clear()
    }

    /// A quarantined broker keeps its lease until the user deletes the persisted record after checking
    /// the device. It then retires without sending input, so the next command starts a fresh broker.
    /// A record that was never persisted keeps the lease, because nothing else would block input.
    func retireIfQuarantineCleared() {
        guard quarantined, quarantineReceipt?.persisted == true, !admission.inFlight, !batchRunning,
              !maintainingRetainedInput, dependencies.quarantineCleared(simulatorUDID) else { return }
        logger.info().log("Quarantine record removed; selected broker \(brokerID) retiring without input.")
        shouldStop = true
    }

    /// Call only after outstanding actions have completed; no new action is admitted.
    func shutdown() async {
        guard !quarantined else { return }
        shouldStop = true
        var cleanup = "notNeeded"
        if let session {
            do {
                let receipt = try await session.close()
                cleanup = receipt.cleanup.rawValue
                logger.info().log("Selected lease closed; cleanup=\(receipt.cleanup.rawValue)")
            } catch { cleanup = "uncertain"; logger.error().log("Selected lease close failed: \(error)") }
        }
        await feed?.closeAndWait()
        await transportOwner.close()
        if cleanup == "uncertain" {
            let result = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: UUID(), brokerID: brokerID,
                outcome: "expiryCleanupUncertain", token: nil, enqueuedEventCount: 0, cleanup: cleanup,
                error: "Retained session expiry cleanup is uncertain", context: observation.map(SelectedHIDContext.init))
            _ = quarantine(result, request: lastRequest)
            shouldStop = false
        } else { clear() }
    }

    /// A keep-alive sends nothing and changes nothing but the idle clock, so a client that is still
    /// running (`axe serve`) keeps the broker and its connection for its next input. A retained
    /// contact keeps its own expiry: the same clock releases it, so a keep-alive must not extend it.
    func keepAlive(_ request: SelectedHIDRequest) -> SelectedHIDResponse {
        do { try request.validate() }
        catch { return response(request, outcome: "rejectedBeforeInput", error: error) }
        guard !shouldStop else { return response(request, outcome: "rejectedBeforeInput", error: SelectedHIDFailure.busy) }
        guard admission.token == nil else {
            return response(request, outcome: "rejectedBeforeInput",
                error: SelectedHIDFailure.invalid("A retained contact expires on its own clock"))
        }
        lastActivity = dependencies.now()
        return response(request, outcome: "keptAlive")
    }

    func rejectBusy(_ request: SelectedHIDRequest) -> SelectedHIDResponse {
        var result = response(request, outcome: "rejectedBeforeInput",
            error: quarantined ? SelectedHIDFailure.invalid("Device input is quarantined; no input was sent. " + HIDInputQuarantine.recoveryStep(recordPath: quarantineReceipt?.recordPath)) : SelectedHIDFailure.busy,
            includeToken: false)
        result.quarantine = quarantineReceipt
        result.ax?.failure = .ownershipRejected
        return result
    }

    /// Selected input without a screen pair binds the screen that is active now. A retained contact
    /// keeps its original pair, so a fold or rotation since it began fails admission instead.
    static func isDisplayTimeout(_ error: Error) -> Bool {
        let text = String(describing: error)
        return text.contains("Display enumeration timed out") || text.contains("Display discovery timed out")
    }

    private func bindActiveDisplay(_ request: SelectedHIDRequest) async throws -> SelectedHIDRequest {
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        if request.plainRoute == true {
            // The same rule the client applies before it measures a screen itself. A refused simulator
            // gets the client's own refusal, which says why, before any input.
            guard try await OrdinaryBrokerInput.brokerTakesPlainInput(on: simulator) else {
                throw SelectedHIDFailure.invalid("This simulator's plain input does not use the shared input owner")
            }
        }
        let active = try await PhaseTimer.measure("owner.activeDisplay") {
            try await DisplayTransition.settledDiscovery(for: simulator).readback.snapshot.activePanel.identity
        }
        var bound = request
        bound.screenID = active.displayID
        bound.screenUUID = active.uniqueID
        bound.activeDisplay = nil
        try bound.validate()
        return bound
    }

    private func acquireLease() throws {
        // Every input route takes this common lease, which older AXe versions take too.
        try PhaseTimer.measureSync("owner.lease") {
            lease = try HIDInputLease.acquire(simulatorUDID: simulatorUDID)
        }
    }

    private func open(_ request: SelectedHIDRequest) async throws {
        let display = try request.selectedDisplay()
        // Ordinary paths, touches and keys use the retained connection where the broker takes that
        // plain input; the shared-owner check refuses any other profile before input.
        try await open(displayID: display.id, displayUUID: display.uuid,
            expectedContext: request.expectedContext, requiresDuo: false,
            requiresSharedOwner: request.path?.generator == .ordinary || request.ordinaryTouch != nil
                || request.ordinaryKeyboard != nil,
            expectsKeys: request.ordinaryKeyboard != nil) { observation in
                try request.button?.validate(observation: observation)
            }
    }

    private func open(displayID: UInt32, displayUUID: UUID, expectedContext: SelectedHIDContext?,
                      requiresDuo: Bool, requiresSharedOwner: Bool = false, expectsKeys: Bool = false,
                      holdsFirstInput: Bool = false,
                      validate: (FBSimulatorHIDSessionObservation) throws -> Void = { _ in }) async throws {
        try acquireLease()
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        if requiresDuo {
            guard OrdinaryBrokerInput.isDuo(simulator) else {
                throw SelectedHIDFailure.invalid("Legacy Duo input requires the verified Duo device profile")
            }
            try OrdinaryBrokerInput.requireVerifiedDuo(simulator)
        }
        if requiresSharedOwner, !dtuhidSettled {
            // A broker started in the first seconds after a boot sends through Indigo. Once the boot is
            // old enough it starts dtuhidd, as a command that measures the screen itself does, so later
            // input takes the retained DTUHID connection; after that this needs no process walk.
            dtuhidSettled = await OrdinaryBrokerInput.startDTUHIDIfNeeded(for: simulator, logger: logger)
        }
        if requiresSharedOwner, try !OrdinaryBrokerInput.brokerTakesPlainInput(on: simulator) {
            throw SelectedHIDFailure.invalid("Raw input transport or verified profile changed before input")
        }
        let feed = try await FBSimulatorHIDNativeFreshnessProvider.start(for: simulator,
            screenID: displayID, screenUniqueID: displayUUID)
        self.feed = feed
        observation = feed.initialObservation
        if let expected = expectedContext, expected != SelectedHIDContext(feed.initialObservation) {
            throw SelectedHIDFailure.invalid("The simulator's screen changed after AXe measured it")
        }
        try validate(feed.initialObservation)
        if expectsKeys { await transportOwner.expectKeys() }
        if holdsFirstInput { await transportOwner.holdFirstInputOfNewConnection() }
        do {
            session = try await FBSimulatorHIDSession.open(for: simulator, observation: feed.initialObservation,
                liveFreshnessProvider: feed, transportOwner: transportOwner)
        } catch FBSimulatorHIDError.dtuhidDigitizerServiceUnavailable, FBSimulatorHIDError.dtuhidXPCSymbolsUnavailable {
            // Indigo does not take this input on this runtime or screen, so say what the input needs
            // instead of falling back. Any input that opens a session can land here, a plain tap included.
            throw SelectedHIDFailure.coded(code: CLIError.Code.inputUnavailable.rawValue,
                message: "This input needs the simulator's DTUHID touch service, which this simulator does not provide. Use a simulator whose runtime provides it")
        }
    }

    /// One owner for the complete ordinary batch. It never rebinds after failure. The batch goes
    /// straight from one step to the next, so a connection opened for it holds its first input
    /// until the simulator has set the connection up; `sendsKeys` says a step types.
    func withOrdinaryBatch(context: SelectedHIDContext, sendsKeys: Bool = false,
                         body: @MainActor () async throws -> OrdinaryBatchEnd) async throws {
        guard !isBusy, session == nil, admission.token == nil else { throw SelectedHIDFailure.busy }
        try context.validate()
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        batchRunning = true
        lastOrdinaryBatchCleanup = nil
        defer { batchRunning = false; lastActivity = dependencies.now() }
        var actionError: Error?
        do {
            try await open(displayID: context.screenID, displayUUID: uuid,
                expectedContext: context, requiresDuo: false, requiresSharedOwner: true,
                expectsKeys: sendsKeys, holdsFirstInput: true)
            if try await body() == .completed { try await validateOrdinaryBatchBoundary() }
        } catch { actionError = error }

        var cleanup = "notNeeded"
        if let session {
            do { cleanup = try await session.close().cleanup.rawValue }
            catch { cleanup = "uncertain" }
        }
        await feed?.closeAndWait()
        lastOrdinaryBatchCleanup = cleanup
        logger.info().log("Batch closed; cleanup=\(cleanup)")
        if cleanup == "uncertain" {
            let diagnostic = actionError.map { String(describing: $0) } ?? "Batch completion"
            let result = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: UUID(),
                brokerID: brokerID, outcome: "batchCleanupUncertain", token: nil,
                enqueuedEventCount: 0, cleanup: cleanup, error: diagnostic,
                context: observation.map(SelectedHIDContext.init))
            await transportOwner.close()
            let blocked = quarantine(result, request: nil)
            let persistence = blocked.quarantine?.persisted == true
                ? "Input quarantine saved. " + HIDInputQuarantine.recoveryStep(recordPath: blocked.quarantine?.recordPath)
                : "Input quarantine could not be saved; manual recovery is required. \(blocked.quarantine?.error ?? "")"
            throw CLIError(errorDescription: "AXe could not confirm that every touch or key of the batch was released. \(persistence)",
                code: .cleanupUncertain)
        }
        if actionError != nil { await transportOwner.invalidate() }
        clear()
        if let actionError {
            let failure = CLIErrorMapping.failure(for: actionError)
            throw CLIOutputFailure(code: failure.code, message: failure.message + " Input was not repeated.")
        }
    }

    /// Runs a batch for a client of the input service: opens it on the measured screen, then
    /// answers the client's messages on `channel` until one ends the batch. A client that goes
    /// away ends it too, and the session's input is released as after any failed batch.
    func serveOrdinaryBatch(_ request: SelectedHIDRequest, channel: OrdinaryBatchChannel) async {
        var clientReportedFailure = false
        do {
            guard let open = request.ordinaryBatch, let context = request.expectedContext else {
                throw SelectedHIDFailure.invalid("Missing batch payload")
            }
            try channel.waitWithoutLimit()
            try await withOrdinaryBatch(context: context, sendsKeys: open.sendsKeys) {
                try await channel.send(OrdinaryBatchReply.done)
                while true {
                    let message = try await channel.receive(OrdinaryBatchMessage.self)
                    switch message.kind {
                    case .end: return .completed
                    case .abandon: return .abandoned
                    case .fail:
                        clientReportedFailure = true
                        throw SelectedHIDFailure.invalid("A batch step failed")
                    default: break
                    }
                    // A client that goes away during a long part cancels it.
                    let reply = await SelectedHIDClientLifetime.run(descriptor: channel.descriptor) {
                        do { try await self.perform(message); return OrdinaryBatchReply.done }
                        catch { return OrdinaryBatchReply(error) }
                    }
                    try await channel.send(reply)
                }
            }
            var reply = OrdinaryBatchReply.done
            reply.cleanup = lastOrdinaryBatchCleanup
            try? await channel.send(reply)
        } catch {
            // The client already has the step's own failure; only what closing found is news to it.
            var reply = clientReportedFailure && error is CLIOutputFailure ? OrdinaryBatchReply.done : OrdinaryBatchReply(error)
            reply.cleanup = lastOrdinaryBatchCleanup
            try? await channel.send(reply)
        }
    }

    private func perform(_ message: OrdinaryBatchMessage) async throws {
        switch message.kind {
        case .part:
            guard let event = message.event else { throw SelectedHIDFailure.invalid("Missing batch event") }
            try await submitOrdinaryBatchPart(try event.event())
        case .touchUp:
            guard let x = message.x, let y = message.y else { throw SelectedHIDFailure.invalid("Missing batch point") }
            try await releaseOrdinaryBatchTouch(at: (x: x, y: y))
        case .wait:
            guard let seconds = message.seconds else { throw SelectedHIDFailure.invalid("Missing batch wait") }
            try await waitForOrdinaryBatch(seconds: seconds)
        case .validateContext: try await validateOrdinaryBatchContext()
        case .validateBoundary: try await validateOrdinaryBatchBoundary()
        case .end, .abandon, .fail: throw SelectedHIDFailure.invalid("The batch has ended")
        }
    }

    func validateOrdinaryBatchContext() async throws {
        try Task.checkCancellation()
        guard batchRunning, !quarantined, let session, let feed, let observation else {
            throw SelectedHIDFailure.invalid("Missing fixed batch owner")
        }
        try feed.validateCurrentRevision(expected: observation)
        let state = await session.status().state
        guard state == .ready || state == .retainedInputs else {
            throw SelectedHIDFailure.invalid("The batch session is no longer usable; input was not replayed")
        }
        try Task.checkCancellation()
    }

    func validateOrdinaryBatchBoundary() async throws {
        try await validateOrdinaryBatchContext()
        guard let session else { throw SelectedHIDFailure.invalid("Missing batch session") }
        try await session.validateLegacyBatchBoundary()
    }

    func submitOrdinaryBatchPart(_ event: FBSimulatorHIDEvent) async throws {
        try await validateOrdinaryBatchContext()
        guard let session else { throw SelectedHIDFailure.invalid("Missing batch session") }
        let receipt = try await session.submitLegacyBatchPart(event)
        logger.info().log("Batch part completed; events=\(receipt.enqueuedEventCount); outcome=\(receipt.outcome.rawValue)")
        try await Self.waitForStabilization(logger: logger)
    }

    /// Only the typed ordinary UP-only step has the legacy no-contact no-op policy.
    /// Generic parts, including composites, retain strict native release validation.
    func releaseOrdinaryBatchTouch(at point: (x: Double, y: Double)) async throws {
        try await validateOrdinaryBatchContext()
        guard let session, let observation else { throw SelectedHIDFailure.invalid("Missing batch session") }
        _ = try observation.displayContext.normalizedPoint(from: CGPoint(x: point.x, y: point.y))
        guard await session.status().hasRetainedContact else {
            logger.info().log("Batch touch up has no owned contact; no input sent")
            return
        }
        try await submitOrdinaryBatchPart(.touch(direction: .up, x: point.x, y: point.y))
    }

    func waitForOrdinaryBatch(seconds: Double) async throws {
        guard seconds.isFinite, seconds >= 0 else {
            throw SelectedHIDFailure.invalid("Batch wait must be finite and non-negative")
        }
        let clock = ContinuousClock()
        let start = clock.now
        while true {
            try await validateOrdinaryBatchContext()
            let components = start.duration(to: clock.now).components
            let elapsed = Double(components.seconds) + Double(components.attoseconds) / 1e18
            guard elapsed < seconds else { return }
            try await Task.sleep(for: .seconds(min(0.05, seconds - elapsed)))
        }
    }

    /// A failed orientation write can change layout later, but cannot retain a key or contact.
    /// Keep its error and require fresh context instead of persisting input-cleanup quarantine.
    private func isStateOnlyRotationFailure(_ result: SelectedHIDResponse, request: SelectedHIDRequest) -> Bool {
        guard request.rotation != nil, (try? request.validate()) != nil,
              request.operation == .complete, request.token == nil, request.primitives.isEmpty,
              admission.inFlight, admission.token == nil, lease != nil,
              session == nil, feed == nil, libraryToken == nil, observation == nil,
              result.version == SelectedHIDRequest.version, result.requestID == request.requestID,
              result.brokerID == brokerID, result.outcome == "failedNoReplay", result.error != nil,
              result.enqueuedEventCount == 0, result.cleanup == "notNeeded", result.token == nil,
              result.quarantine == nil, result.rotation?.receipt == nil,
              result.rotation?.failure?.delivery == .uncertain else { return false }
        return true
    }

    private func quarantine(_ response: SelectedHIDResponse, request: SelectedHIDRequest?) -> SelectedHIDResponse {
        quarantined = true
        var result = response
        let recordPath = try? HIDInputQuarantine.fileURL(simulatorUDID: simulatorUDID).path
        do {
            try dependencies.persist(simulatorUDID, result, request)
            result.quarantine = SelectedHIDQuarantine(recordPath: recordPath, persisted: true, error: nil)
        } catch {
            let message = "Quarantine persistence failed; device lease remains held: \(error)"
            logger.error().log(message)
            result.quarantine = SelectedHIDQuarantine(recordPath: recordPath, persisted: false, error: message)
        }
        quarantineReceipt = result.quarantine
        // Keep the common lease and original context. Recovery is explicit.
        return result
    }

    /// Retire process-owned AX state only after a complete read failed without input or retained ownership.
    private func requiresRetirement(after result: SelectedHIDResponse, request: SelectedHIDRequest) -> Bool {
        guard !quarantined, !maintainingRetainedInput, !batchRunning, admission.inFlight, lease != nil,
              admission.token == nil, libraryToken == nil, session == nil, feed == nil, observation == nil,
              let requestedAX = request.ax, requestedAX.kind == .describe,
              result.version == SelectedHIDRequest.version, result.requestID == request.requestID,
              result.brokerID == brokerID, result.outcome == "failedBeforeInput", result.error != nil,
              result.enqueuedEventCount == 0, result.cleanup == "notNeeded", result.token == nil,
              result.quarantine == nil, result.context != nil, let ax = result.ax,
              ax.kind == requestedAX.kind, ax.expectedPID == requestedAX.expectedPID,
              ax.failure == .acquisitionFailed, ax.acquisition?.outcome == .failed else { return false }
        return true
    }

    /// A refusal before any event, with no cleanup, leaves the borrowed connection untouched. The
    /// session already returned or closed it; the owner reuses it only for an identical context.
    private static func sentNothing(_ result: SelectedHIDResponse) -> Bool {
        result.outcome == "failedBeforeInput" && result.enqueuedEventCount == 0 && result.cleanup == "notNeeded"
            && result.quarantine == nil
    }

    private func clear() {
        sliderValueOwner.clear()
        session = nil; feed = nil; libraryToken = nil; observation = nil; lease = nil; lastRequest = nil; admission.clear()
    }
    private func response(_ request: SelectedHIDRequest, outcome: String, count: Int = 0,
                          cleanup: String = "notNeeded", error: Error? = nil, includeToken: Bool = false,
                          buttonExecution: SelectedButtonExecutionEvidence? = nil) -> SelectedHIDResponse {
        var ax = request.ax.map { SelectedAXResult(kind: $0.kind, expectedPID: $0.expectedPID) }
        if error != nil { ax?.failure = .setupFailed }
        var hinge = request.hinge.map(SelectedHingeResult.init)
        if let readinessError = error as? FBSimulatorHingeReadinessError { hinge?.readinessPreflightFailure = readinessError }
        else if let error { hinge?.failure = SelectedHingeFailure(error) }
        var result = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: request.requestID, brokerID: brokerID,
            outcome: outcome, token: includeToken ? admission.token : nil, enqueuedEventCount: count, cleanup: cleanup,
            error: error.map { String(describing: $0) }, context: observation.map(SelectedHIDContext.init), ax: ax,
            quarantine: quarantineReceipt, hinge: hinge,
            button: request.button.flatMap { payload in
                buttonExecution.map { SelectedButtonResult(kind: payload.kind, execution: $0) }
            })
        if case let .coded(code, message)? = error as? SelectedHIDFailure {
            result.errorCode = code
            result.error = message
        }
        return result
    }
}
