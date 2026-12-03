import Foundation
import FBControlCore
import FBSimulatorControl

/// Keep the legacy CLI surface while using the measured input owner on the verified Duo.
enum OrdinaryBrokerInput {
    static let duoDeviceTypeIdentifier = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"

    /// The measured context for the shared input owner.
    struct Route {
        let context: SelectedHIDContext
    }

    /// Whether a plain key or button went through the broker, or keeps the direct route.
    enum PlainBrokerRoute {
        case sent
        case direct(FBSimulator)
    }

    @MainActor
    static func isDuo(_ simulator: FBSimulator) -> Bool {
        simulator.device.deviceType?.identifier == duoDeviceTypeIdentifier
    }

    /// Refuses a Duo profile whose hinge capability is not the verified one.
    @MainActor
    static func requireVerifiedDuo(_ simulator: FBSimulator) throws {
        let capability = try FBSimulatorNativeContextReader.capability(for: simulator)
        guard capability.hinge == .supported else { throw SelectedHIDFailure.invalid(capability.reason) }
    }

    /// Missing rigid-profile metadata cannot establish support for the measured route.
    @MainActor
    private static func hasProfileMetadata(_ simulator: FBSimulator) -> Bool {
        guard let type = simulator.device.deviceType, let bundle = type.bundle,
              type.identifier != nil, type.modelIdentifier != nil,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") is String,
              bundle.url(forResource: "capabilities", withExtension: "plist") != nil else { return false }
        return true
    }

    /// The measured route binds the built-in display by its UUID. A runtime before iOS 27 names
    /// that display "PurpleMain" (measured on iOS 26.5 with Xcode 27), so it keeps the existing route.
    static func runtimeHasMeasuredRoute(majorVersion: Int) -> Bool {
        majorVersion >= 27
    }

    /// Nil keeps the caller's existing route. `input` names what the command sends, for the rule in
    /// `brokerTakesPlainInput`; without it only the Duo joins. The broker's retained connection saves
    /// a verified DTUHID device about 0.6 s to open and 0.4 s to drain a connection per command.
    @MainActor
    static func captureRoute(
        simulatorUDID: String,
        preDelay: Double?,
        logger: AxeLogger,
        input: PlainInput? = nil
    ) async throws -> Route? {
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        if let input {
            await startDTUHIDIfNeeded(for: simulator, logger: logger)
            guard try brokerTakesPlainInput(input, on: simulator) else { return nil }
        } else {
            // A partial touch keeps its existing route on a rigid device.
            guard isDuo(simulator) else { return nil }
            try requireVerifiedDuo(simulator)
        }
        try await wait(preDelay)
        let discovery = try await ActivePanelReader.discoverWithMetadata(for: simulator)
        let panel = discovery.readback.snapshot.activePanel.identity
        let reader = FBSimulatorNativeContextReader(
            simulator: simulator, screenID: panel.displayID,
            screenUniqueID: panel.uniqueID
        )
        let observation = try await reader.observation()
        guard observation.bootIdentity == discovery.bootIdentity else {
            throw SelectedHIDFailure.invalid("Simulator boot changed during input preparation")
        }
        return Route(context: SelectedHIDContext(observation))
    }

    /// How long the guest has to answer the connection that starts `dtuhidd`.
    static let dtuhidStartTimeout: TimeInterval = 2

    /// Whether a rigid simulator should have `dtuhidd` started for it: an iOS 27 runtime whose
    /// daemon is not running, booted long enough for DTUHID input.
    static func shouldStartDTUHID(isDuo: Bool, runtimeMajorVersion: Int, hasProfileMetadata: Bool,
                                  isDTUHIDRunning: Bool, readinessDelay: TimeInterval) -> Bool {
        !isDuo && runtimeHasMeasuredRoute(majorVersion: runtimeMajorVersion) && hasProfileMetadata
            && !isDTUHIDRunning && readinessDelay <= 0
    }

    /// A headless simulator has no `dtuhidd` until something connects to it, as Device Hub does when
    /// it shows the simulator. Without it the plain commands keep the per-command Indigo route, about
    /// 0.3 to 0.6 s a tap on iOS 27.3, against 0.07 s through the broker's retained connection. Any
    /// failure here keeps the existing route.
    @MainActor
    static func startDTUHIDIfNeeded(for simulator: FBSimulator, logger: AxeLogger) async {
        // Checked first because it needs no process walk.
        guard runtimeHasMeasuredRoute(majorVersion: simulator.osVersion.version.majorVersion),
              let boot = try? HIDBroker.currentBootIdentity(simulatorUDID: simulator.udid) else { return }
        let running = FBProcessFetcher().subprocess(of: boot.processIdentifier, withName: "dtuhidd") > 0
        guard shouldStartDTUHID(
            isDuo: isDuo(simulator),
            runtimeMajorVersion: simulator.osVersion.version.majorVersion,
            hasProfileMetadata: hasProfileMetadata(simulator),
            isDTUHIDRunning: running,
            readinessDelay: HIDBroker.dtuhidReadinessDelay(bootIdentity: boot, now: Date())
        ) else { return }
        do {
            try await FBSimulatorHID.startDTUHIDService(for: simulator, timeout: dtuhidStartTimeout)
            logger.info().log("Started dtuhidd")
        } catch {
            logger.info().log("Could not start dtuhidd; keeping the existing input route: \(error)")
        }
    }

    /// What a plain command sends: touches and hardware buttons, keys, or a batch of steps.
    enum PlainInput: Sendable { case touch, keys, batch }

    /// One policy shared by caller capture and broker admission: whether the broker takes this
    /// simulator's plain `input`. A simulator it refuses keeps the direct route, and a measured read
    /// failure never changes routes. On iOS 27 that is a verified profile with `dtuhidd` running.
    /// Before iOS 27 the device has one built-in display, which the broker binds from the host catalogue
    /// as agent mode and the slider do, and its touches, buttons and keys go through the broker's Indigo
    /// route, or DTUHID where the host runs it, with the display checked before every event. A batch
    /// keeps its own connection there for now.
    @MainActor
    static func brokerTakesPlainInput(_ input: PlainInput, on simulator: FBSimulator) throws -> Bool {
        if isDuo(simulator) {
            try requireVerifiedDuo(simulator)
            return true
        }
        let boot = try HIDBroker.currentBootIdentity(simulatorUDID: simulator.udid)
        let major = simulator.osVersion.version.majorVersion
        guard brokerTakesRigidPlainInput(input, runtimeMajorVersion: major, hasProfileMetadata: hasProfileMetadata(simulator),
            // dtuhidd is no proof of an iOS 27 runtime: it is registered in every simulator and starts
            // on the first connection to it. Only iOS 27 needs it here, so only iOS 27 looks.
            isDTUHIDRunning: runtimeHasMeasuredRoute(majorVersion: major)
                && FBProcessFetcher().subprocess(of: boot.processIdentifier, withName: "dtuhidd") > 0) else { return false }
        return try FBSimulatorNativeContextReader.capability(for: simulator).hinge == .unsupported
    }

    /// The rule for a single-screen device, before its hinge capability is read.
    static func brokerTakesRigidPlainInput(_ input: PlainInput, runtimeMajorVersion: Int, hasProfileMetadata: Bool,
                                           isDTUHIDRunning: Bool) -> Bool {
        guard hasProfileMetadata else { return false }
        if runtimeHasMeasuredRoute(majorVersion: runtimeMajorVersion) { return isDTUHIDRunning }
        return input != .batch
    }

    /// The keyboard's form of `brokerTakesPlainInput`.
    @MainActor
    static func usesSharedKeyboardOwner(for simulator: FBSimulator) throws -> Bool {
        try brokerTakesPlainInput(.keys, on: simulator)
    }

    /// Whether a stroke can carry an edge on this simulator: the iPhone Duo, or a verified DTUHID
    /// profile on iOS 27. Indigo has no edge, so an earlier runtime keeps the ordinary stroke.
    @MainActor
    static func sendsEdgeStrokes(to simulator: FBSimulator) -> Bool {
        guard isDuo(simulator) || runtimeHasMeasuredRoute(majorVersion: simulator.osVersion.version.majorVersion) else {
            return false
        }
        return (try? brokerTakesPlainInput(.touch, on: simulator)) == true
    }

    /// Choose the Slider route before input. Older profiles keep their existing raw path.
    /// This discovery returns only a display pair; the broker performs full live admission.
    @MainActor
    static func captureSliderDisplay(
        simulatorUDID: String,
        hasStableIdentifier: Bool,
        logger: AxeLogger
    ) async throws -> ActivePanelIdentity? {
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        let duo = isDuo(simulator)
        // Every runtime takes it. Before iOS 27 the route binds the one built-in display AXe describes
        // from the host catalogue (#101), as agent mode's slider does; the older drag planned from the
        // frame with no read-back landed 0.1 to 2.6 % off there (Xcode 26.5, 3 December 2026).
        guard hasProfileMetadata(simulator) else {
            guard !duo else { throw SelectedHIDFailure.invalid("Duo device type metadata is unavailable") }
            return nil
        }
        let capability = try FBSimulatorNativeContextReader.capability(for: simulator)
        if duo {
            // Preserve the existing refusal for an unverified Duo profile.
            guard capability.hinge == .supported else { throw SelectedHIDFailure.invalid(capability.reason) }
        } else {
            // Raw label lookup can select one actionable control beside a matching text label.
            // Keep that rigid-device path until an exact native ID can bind the resolved control.
            guard capability.hinge == .unsupported, hasStableIdentifier else { return nil }
        }
        let discovery = try await ActivePanelReader.discoverWithMetadata(for: simulator)
        return discovery.readback.snapshot.activePanel.identity
    }

    @MainActor
    static func performKeyboard(
        _ event: FBSimulatorHIDEvent,
        simulatorUDID: String,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        if let keyboard = try? OrdinaryBrokerKeyboard(event) {
            var route = PlainBrokerRoute.sent
            try await SignalScope.cancellingOnSignal {
                route = try await performPlainThroughBroker(.ordinaryKeyboard(keyboard), simulatorUDID: simulatorUDID,
                    logger: logger, verbose: verbose)
            }
            if case .direct(let simulator) = route {
                try await HIDInteractor.performHIDEvent(event, for: simulatorUDID, loaded: simulator, logger: logger)
            }
            return
        }
        guard let context = try await captureRoute(
            simulatorUDID: simulatorUDID, preDelay: nil, logger: logger, input: .keys
        )?.context else {
            try await HIDInteractor.performHIDEvent(event, for: simulatorUDID, logger: logger)
            return
        }
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: context.screenID, screenUUID: uuid, operation: .complete, token: nil,
            payload: .ordinaryKeyboard(try OrdinaryBrokerKeyboard(event)), expectedContext: context)
        try await SignalScope.cancellingOnSignal {
            try await send(request, simulatorUDID: simulatorUDID, postDelay: nil, verbose: verbose)
        }
    }

    /// A plain key or hardware button through the broker, which binds the active screen itself, on a
    /// simulator whose plain input uses the shared owner. The direct DTUHID route opens and drains a
    /// connection in every command: on iOS 27.3 a key took about 0.27 s and Home about 0.75 s that way,
    /// against about 0.08 s through the broker. `.direct` means nothing was sent and the caller keeps
    /// its direct route, with the simulator already read here.
    @MainActor
    static func performPlainThroughBroker(
        _ payload: SelectedHIDRequest.Payload,
        simulatorUDID: String,
        logger: AxeLogger,
        verbose: Bool
    ) async throws -> PlainBrokerRoute {
        func request() -> SelectedHIDRequest {
            var request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
                screenID: nil, screenUUID: nil, operation: .complete, token: nil, payload: payload)
            request.activeDisplay = true
            request.plainRoute = true
            return request
        }
        func finish(_ response: SelectedHIDResponse) throws {
            if verbose { try SelectedHIDBroker.writeReceipt(response) }
            guard response.error == nil, response.cleanup != "uncertain", response.quarantine == nil else {
                throw SelectedInputOutput.failure(response)
            }
        }
        let running: SelectedHIDResponse?
        if case .ordinaryKeyboard = payload {
            running = try await SelectedHIDBroker.sendOrdinaryKeyboardToRunningBroker(request(), simulatorUDID: simulatorUDID)
        } else {
            running = try SelectedHIDBroker.sendToRunningBroker(request(), simulatorUDID: simulatorUDID)
        }
        if let running, !refusedBeforeInput(running) {
            try finish(running)
            return .sent
        }
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        await startDTUHIDIfNeeded(for: simulator, logger: logger)
        guard try brokerTakesPlainInput(plainInput(of: payload), on: simulator) else { return .direct(simulator) }
        let response: SelectedHIDResponse
        if case .ordinaryKeyboard = payload {
            response = try await SelectedHIDBroker.sendOrdinaryKeyboard(request(), simulatorUDID: simulatorUDID)
        } else {
            response = try SelectedHIDBroker.send(request(), simulatorUDID: simulatorUDID)
        }
        try finish(response)
        return .sent
    }

    /// The kind of plain input a payload carries.
    static func plainInput(of payload: SelectedHIDRequest.Payload) -> PlainInput {
        if case .ordinaryKeyboard = payload { return .keys }
        return .touch
    }

    /// Sends a plain command for the broker to bind to the active screen, when a broker is already
    /// running. A plain command otherwise measures the screen itself before it sends anything, and
    /// loading the simulator set for that takes about 65 ms of an 150 ms tap; the broker already holds it.
    /// False means nothing was sent: there is no broker yet, or it refused before input. The caller then
    /// takes the measured route, which starts a broker and reports any refusal in its own words.
    static func performBound(
        _ payload: SelectedHIDRequest.Payload,
        simulatorUDID: String,
        postDelay: Double?,
        verbose: Bool = false
    ) async throws -> Bool {
        var request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: nil, screenUUID: nil, operation: .complete, token: nil, payload: payload)
        request.activeDisplay = true
        request.plainRoute = true
        guard let response = try SelectedHIDBroker.sendToRunningBroker(request, simulatorUDID: simulatorUDID) else {
            return false
        }
        if refusedBeforeInput(response) { return false }
        if verbose { try SelectedHIDBroker.writeReceipt(response) }
        guard response.error == nil, response.cleanup != "uncertain", response.quarantine == nil else {
            throw SelectedInputOutput.failure(response)
        }
        try await wait(postDelay)
        return true
    }

    /// A refusal that sent nothing and left nothing to clean up, so another route may take the command.
    static func refusedBeforeInput(_ response: SelectedHIDResponse) -> Bool {
        response.error != nil && response.outcome == "rejectedBeforeInput" && response.enqueuedEventCount == 0
            && response.quarantine == nil && response.cleanup != "uncertain"
    }

    /// The contact of a plain tap in a resolved style.
    static func tapPrimitives(_ style: TapStyle, at point: (x: Double, y: Double)) throws -> [SelectedHIDPrimitive] {
        switch style {
        case .physical: return try SelectedTapStyle.physical.primitives(x: point.x, y: point.y)
        case .simulator: return try SelectedTapStyle.simulator.primitives(x: point.x, y: point.y)
        case .automatic: throw SelectedHIDFailure.invalid("Ordinary tap requires a resolved style")
        }
    }

    /// The contact of a complete plain touch: down, the hold, up.
    static func touchPrimitives(x: Double, y: Double, hold: Double?) -> [SelectedHIDPrimitive] {
        let seconds = hold ?? TapTiming.defaultHoldDuration
        return [.touch(.down, x: x, y: y)] + (seconds > 0 ? [.delay(seconds)] : []) + [.touch(.up, x: x, y: y)]
    }

    static func perform(
        at point: (x: Double, y: Double),
        style: TapStyle,
        context: SelectedHIDContext,
        simulatorUDID: String,
        postDelay: Double?,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        logger.info().log("Tap uses screen \(context.screenID), rotation \(context.rotationDegrees), logical point (\(point.x), \(point.y))")
        try await perform(contact: try tapPrimitives(style, at: point), context: context,
            simulatorUDID: simulatorUDID, postDelay: postDelay, verbose: verbose)
    }

    /// One complete contact on the measured screen: a tap, or a press with its hold.
    static func perform(
        contact primitives: [SelectedHIDPrimitive],
        context: SelectedHIDContext,
        simulatorUDID: String,
        postDelay: Double?,
        verbose: Bool = false
    ) async throws {
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        let request = SelectedHIDRequest(
            version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: context.screenID, screenUUID: uuid, operation: .complete, token: nil,
            payload: .contact(primitives), expectedContext: context
        )
        try await send(request, simulatorUDID: simulatorUDID, postDelay: postDelay, verbose: verbose)
    }

    static func perform(
        path: SelectedHIDPath,
        context: SelectedHIDContext,
        simulatorUDID: String,
        postDelay: Double?,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        let request = SelectedHIDRequest(
            version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: context.screenID, screenUUID: uuid, operation: .complete, token: nil,
            payload: .path(path), expectedContext: context
        )
        logger.info().log("\(path.kind.rawValue.capitalized) uses screen \(context.screenID), rotation \(context.rotationDegrees), logical endpoints")
        try await send(request, simulatorUDID: simulatorUDID, postDelay: postDelay, verbose: verbose)
    }

    static func perform(
        touch: OrdinaryBrokerTouch,
        context: SelectedHIDContext,
        simulatorUDID: String,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        try touch.validate()
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        let request = SelectedHIDRequest(
            version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: context.screenID, screenUUID: uuid, operation: .complete, token: nil,
            payload: .ordinaryTouch(touch), expectedContext: context
        )
        if touch.down { logger.info().log("Touch down") }
        if touch.down && touch.up {
            let hold = touch.delay ?? TapTiming.defaultHoldDuration
            if hold > 0 { logger.info().log("Delay: \(hold) seconds") }
        }
        if touch.up { logger.info().log("Touch up") }
        try await send(request, simulatorUDID: simulatorUDID, postDelay: nil, verbose: verbose)
    }

    /// `verbose` prints the broker receipt before the result; the failure and its code are the same.
    private static func send(
        _ request: SelectedHIDRequest,
        simulatorUDID: String,
        postDelay: Double?,
        verbose: Bool
    ) async throws {
        let response: SelectedHIDResponse
        if request.ordinaryKeyboard != nil {
            response = try await SelectedHIDBroker.sendOrdinaryKeyboard(request, simulatorUDID: simulatorUDID)
        } else {
            response = try SelectedHIDBroker.send(request, simulatorUDID: simulatorUDID)
        }
        if verbose { try SelectedHIDBroker.writeReceipt(response) }
        guard response.error == nil, response.cleanup != "uncertain", response.quarantine == nil else {
            throw SelectedInputOutput.failure(response)
        }
        try await wait(postDelay)
    }

    private static func wait(_ seconds: Double?) async throws {
        guard let seconds, seconds > 0 else { return }
        try await Task.sleep(for: .seconds(seconds))
    }
}
