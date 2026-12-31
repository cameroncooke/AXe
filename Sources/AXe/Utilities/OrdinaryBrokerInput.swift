import Foundation
import FBControlCore
import FBSimulatorControl

/// Plain simulator input through the broker, the one route for every simulator AXe can take.
enum OrdinaryBrokerInput {
    static let duoDeviceTypeIdentifier = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"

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

    /// iOS 27 and later: the runtime whose `dtuhidd` AXe starts itself and whose strokes can carry a
    /// system edge. A runtime before iOS 27 names its built-in display "PurpleMain" (measured on iOS 26.5
    /// with Xcode 27), which the broker binds from the host catalogue instead.
    static func runtimeHasMeasuredRoute(majorVersion: Int) -> Bool {
        majorVersion >= 27
    }

    /// The measured screen context for the broker. The broker's retained connection saves a DTUHID device
    /// about 0.6 s to open and 0.4 s to drain a connection per command.
    @MainActor
    static func captureRoute(
        simulatorUDID: String,
        preDelay: Double?,
        logger: AxeLogger
    ) async throws -> SelectedHIDContext {
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        await startDTUHIDIfNeeded(for: simulator, logger: logger)
        try requirePlainInput(on: simulator)
        try await wait(preDelay)
        let discovery = try await ActivePanelReader.discoverWithMetadata(for: simulator)
        let panel = discovery.readback.snapshot.activePanel.identity
        let reader = FBSimulatorNativeContextReader(
            simulator: simulator, screenID: panel.displayID,
            screenUniqueID: panel.uniqueID
        )
        let observation = try await reader.observation()
        guard observation.bootIdentity == discovery.bootIdentity else {
            throw CLIOutputFailure(code: "bootChanged",
                message: "The simulator restarted while AXe was preparing the input. Run the command again. No input was sent.")
        }
        return SelectedHIDContext(observation)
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
    /// it shows the simulator. Without it the broker sends through Indigo, a session per command, where
    /// the retained DTUHID connection took 0.07 s a tap on iOS 27.3. A connection opened in the first
    /// seconds after a boot holds its first keys and lands its first taps late, so this waits for
    /// `HIDBroker.dtuhidReadinessDelay`. Any failure keeps Indigo. Returns false while `dtuhidd` still
    /// has to start: the boot is too recent, or starting it failed.
    @MainActor @discardableResult
    static func startDTUHIDIfNeeded(for simulator: FBSimulator, logger: AxeLogger) async -> Bool {
        // Checked first because it needs no process walk.
        guard runtimeHasMeasuredRoute(majorVersion: simulator.osVersion.version.majorVersion),
              let boot = try? HIDBroker.currentBootIdentity(simulatorUDID: simulator.udid) else { return true }
        let running = FBProcessFetcher().subprocess(of: boot.processIdentifier, withName: "dtuhidd") > 0
        let duo = isDuo(simulator)
        let metadata = hasProfileMetadata(simulator)
        guard shouldStartDTUHID(
            isDuo: duo,
            runtimeMajorVersion: simulator.osVersion.version.majorVersion,
            hasProfileMetadata: metadata,
            isDTUHIDRunning: running,
            readinessDelay: HIDBroker.dtuhidReadinessDelay(bootIdentity: boot, now: Date())
        ) else { return running || duo || !metadata }
        do {
            try await FBSimulatorHID.startDTUHIDService(for: simulator, timeout: dtuhidStartTimeout)
            logger.info().log("Started dtuhidd")
            return true
        } catch {
            logger.info().log("Could not start dtuhidd; input keeps using Indigo: \(error)")
            return false
        }
    }

    /// One policy shared by caller capture and broker admission: whether the broker takes this
    /// simulator's plain input. It takes the iPhone Duo once its hinge profile is verified, and every
    /// single-screen profile whose metadata AXe can read. Before iOS 27 the device has one built-in
    /// display, which the broker binds from the host catalogue as agent mode and the slider do. The
    /// broker's session sends through DTUHID where `dtuhidd` runs or starts, and through Indigo on
    /// Xcode 26 and on iOS 27 before `dtuhidd` runs, the first seconds after a boot; it checks the
    /// display before every event. A measured read failure is an error, not a refusal.
    @MainActor
    static func brokerTakesPlainInput(on simulator: FBSimulator) throws -> Bool {
        if isDuo(simulator) {
            try requireVerifiedDuo(simulator)
            return true
        }
        guard hasProfileMetadata(simulator) else { return false }
        return try FBSimulatorNativeContextReader.capability(for: simulator).hinge == .unsupported
    }

    /// Refuses, before any input, a simulator the broker does not take: in practice a device type whose
    /// profile has no metadata AXe can read. Every device type that ships with Xcode has it.
    @MainActor
    static func requirePlainInput(on simulator: FBSimulator) throws {
        guard try brokerTakesPlainInput(on: simulator) else {
            throw CLIError(errorDescription: "AXe cannot send input to this simulator: its device type has no profile "
                + "AXe can read. Use a device type that ships with Xcode. No input was sent.", code: .inputUnavailable)
        }
    }

    /// Whether a stroke can go out on a connection opened for its edge on this simulator: the iPhone
    /// Duo, or a verified DTUHID profile on iOS 27. An earlier runtime, through Indigo, marks each
    /// touch of an edge preset with its edge on the ordinary stroke.
    @MainActor
    static func sendsEdgeStrokes(to simulator: FBSimulator) -> Bool {
        guard isDuo(simulator) || runtimeHasMeasuredRoute(majorVersion: simulator.osVersion.version.majorVersion) else {
            return false
        }
        return (try? brokerTakesPlainInput(on: simulator)) == true
    }

    /// Choose the Slider route before input. Nil sends the drag planned from the slider's frame through
    /// the broker instead: a profile without metadata, or a single-screen slider without a stable ID.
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
            // Raw label lookup can select one actionable control beside a matching text label, so a
            // slider without a stable ID keeps the drag planned from its frame until an exact native
            // ID can bind the resolved control.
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
        let keyboard = try OrdinaryBrokerKeyboard(event)
        try await SignalScope.cancellingOnSignal {
            try await performPlainThroughBroker(.ordinaryKeyboard(keyboard), simulatorUDID: simulatorUDID,
                logger: logger, verbose: verbose)
        }
    }

    /// Apple TV has no integrated digitizer to bind. Only plain device input can
    /// run without a display. A selected button still needs its boot check.
    static func appleTVEvent(for payload: SelectedHIDRequest.Payload,
                             family: FBControlCoreProductFamily) throws -> FBSimulatorHIDEvent? {
        guard family == .familyAppleTV else { return nil }
        switch payload {
        case .ordinaryKeyboard(let keyboard):
            return .composite(try keyboard.primitives().map(\.event))
        case .button(let button) where button.expectedBoot == nil:
            try button.validate()
            return button.hidEvent
        default:
            return nil
        }
    }

    /// A plain key or hardware button. On touch devices the broker binds the active screen. A
    /// command that opened and drained its own DTUHID connection took about 0.27 s for a key and 0.75 s
    /// for Home on iOS 27.3, against about 0.08 s through the broker.
    @MainActor
    static func performPlainThroughBroker(
        _ payload: SelectedHIDRequest.Payload,
        simulatorUDID: String,
        logger: AxeLogger,
        verbose: Bool
    ) async throws {
        if try await send(payload, binding: .runningBroker, simulatorUDID: simulatorUDID, verbose: verbose) { return }
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        if let event = try appleTVEvent(for: payload, family: simulator.productFamily) {
            let lease = try HIDInputLease.acquire(simulatorUDID: simulator.udid)
            defer { withExtendedLifetime(lease) {} }
            let hid = try await FBSimulatorHID.ready(for: simulator)
            defer { hid.disconnect() }
            try await event.sendAsync(on: hid)
            try await hid.waitBeforeDisconnect()
            return
        }
        await startDTUHIDIfNeeded(for: simulator, logger: logger)
        try requirePlainInput(on: simulator)
        try await send(payload, binding: .activeScreen, simulatorUDID: simulatorUDID, verbose: verbose)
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
        guard try await send(payload, binding: .runningBroker, simulatorUDID: simulatorUDID, verbose: verbose) else {
            return false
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
        let binding = try ScreenBinding.measured(context)
        try await send(.contact(primitives), binding: binding, simulatorUDID: simulatorUDID, verbose: verbose)
        try await wait(postDelay)
    }

    static func perform(
        path: SelectedHIDPath,
        context: SelectedHIDContext,
        simulatorUDID: String,
        postDelay: Double?,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        let binding = try ScreenBinding.measured(context)
        logger.info().log("\(path.kind.rawValue.capitalized) uses screen \(context.screenID), rotation \(context.rotationDegrees), logical endpoints")
        try await send(.path(path), binding: binding, simulatorUDID: simulatorUDID, verbose: verbose)
        try await wait(postDelay)
    }

    static func perform(
        touch: OrdinaryBrokerTouch,
        context: SelectedHIDContext,
        simulatorUDID: String,
        logger: AxeLogger,
        verbose: Bool = false
    ) async throws {
        try touch.validate()
        let binding = try ScreenBinding.measured(context)
        if touch.down { logger.info().log("Touch down") }
        if touch.down && touch.up {
            let hold = touch.delay ?? TapTiming.defaultHoldDuration
            if hold > 0 { logger.info().log("Delay: \(hold) seconds") }
        }
        if touch.up { logger.info().log("Touch up") }
        try await send(.ordinaryTouch(touch), binding: binding, simulatorUDID: simulatorUDID, verbose: verbose)
    }

    /// Which screen a request is for, and whether sending it may start a broker.
    private enum ScreenBinding {
        /// The screen a broker that is already running finds active. None is started.
        case runningBroker
        /// The screen the broker finds active, starting a broker when none is running.
        case activeScreen
        /// The screen this command measured, which the broker checks again before any input.
        case measuredScreen(SelectedHIDContext, UUID)

        /// A measured screen whose identity does not parse is refused before anything is sent.
        static func measured(_ context: SelectedHIDContext) throws -> ScreenBinding {
            guard let uuid = UUID(uuidString: context.screenUUID) else {
                throw SelectedHIDFailure.invalid("Invalid measured display identity")
            }
            return .measuredScreen(context, uuid)
        }
    }

    /// Builds one complete request, sends it and checks the reply: `--verbose` prints the receipt
    /// first, and a failed reply is thrown as its failure. False means nothing was sent, which only
    /// `.runningBroker` returns: no broker is running, or it refused before any input. A key goes
    /// through the cancellable keyboard exchange. The send runs where its caller runs, as each of the
    /// sends it replaced did: a plain key or button on the main actor, the other input off it.
    @discardableResult
    private static func send(
        _ payload: SelectedHIDRequest.Payload,
        binding: ScreenBinding,
        simulatorUDID: String,
        verbose: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Bool {
        var request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: nil, screenUUID: nil, operation: .complete, token: nil, payload: payload)
        switch binding {
        case .runningBroker, .activeScreen:
            request.activeDisplay = true
            request.plainRoute = true
        case let .measuredScreen(context, uuid):
            request.screenID = context.screenID
            request.screenUUID = uuid
            request.expectedContext = context
        }
        let keyboard = request.ordinaryKeyboard != nil
        let response: SelectedHIDResponse
        if case .runningBroker = binding {
            let running: SelectedHIDResponse?
            if keyboard {
                running = try await SelectedHIDBroker.sendOrdinaryKeyboardToRunningBroker(request, simulatorUDID: simulatorUDID)
            } else {
                running = try SelectedHIDBroker.sendToRunningBroker(request, simulatorUDID: simulatorUDID)
            }
            guard let running, !refusedBeforeInput(running) else { return false }
            response = running
        } else if keyboard {
            response = try await SelectedHIDBroker.sendOrdinaryKeyboard(request, simulatorUDID: simulatorUDID)
        } else {
            response = try SelectedHIDBroker.send(request, simulatorUDID: simulatorUDID)
        }
        if verbose { try SelectedHIDBroker.writeReceipt(response) }
        if SelectedInputOutput.failed(response) { throw SelectedInputOutput.failure(response) }
        return true
    }

    private static func wait(_ seconds: Double?) async throws {
        guard let seconds, seconds > 0 else { return }
        try await Task.sleep(for: .seconds(seconds))
    }
}
