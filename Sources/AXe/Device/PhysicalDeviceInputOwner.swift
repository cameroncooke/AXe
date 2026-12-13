import CoreGraphics
import Darwin
import FBSimulatorControl
import Foundation

enum PhysicalRotationDirection: String, Codable, Sendable { case left, right }

/// A turn the device reported and its display report did not show in the wait, while that report
/// disagreed with the device's own orientation. An iPad's display report can stay a turn behind its
/// interface; a tree read tells that from a screen that did not turn, and `failure` is what to say
/// when it did not.
struct PhysicalRotationLag: Error {
    let reported: String
    let failure: CLIOutputFailure
}

/// Holds one RSD and HID connection. Its input runs through an `FBSimulatorHIDSession`, as a
/// simulator's does, which owns every contact, key and button it starts.
actor PhysicalDeviceInputOwner {
    private static let controlService = "com.apple.coredevice.devicecontrol"

    let directory: DeviceServiceDirectory
    private let tunnelAddress: String
    private let deviceIdentifier: String
    private let coreDeviceVersion: String
    private var lease: PhysicalDeviceInputLease?
    private var busy = false
    private var closed = false
    private var uncertain = false
    /// A touch held between operations, as a batch's `touch --down` or an agent's slider drag leaves
    /// it: the input session that owns it, and the display it went down on.
    private var held: (session: FBSimulatorHIDSession, transport: PhysicalHIDTransport, display: PhysicalDeviceDisplay,
                       edge: FBSimulatorHIDLogicalEdge?)?
    /// A stale display report a tree read settled; see `PhysicalDeviceDisplay.settled(byApplicationFrames:)`.
    private var settled: PhysicalDeviceDisplay?

    private init(directory: DeviceServiceDirectory, tunnelAddress: String, deviceIdentifier: String,
                 coreDeviceVersion: String, lease: PhysicalDeviceInputLease) {
        self.directory = directory
        self.tunnelAddress = tunnelAddress
        self.deviceIdentifier = deviceIdentifier
        self.coreDeviceVersion = coreDeviceVersion
        self.lease = lease
    }

    /// Fresh CoreDevice details for a listed device, refusing unless every readiness check passes and it is
    /// unlocked. Input leases and the native display stream use it.
    static func readyDevice(_ listedDevice: CoreDevice) async throws -> CoreDevice {
        let device = try await CoreDeviceInventory.details(for: listedDevice)
        if let check = DeviceInspection.inventoryChecks(for: device).first(where: { $0.status != .ready }) {
            throw CLIOutputFailure(code: check.id, message: check.message ?? "The device is not ready.")
        }
        guard try await CoreDeviceInventory.lockState(for: device) == false else {
            throw CLIOutputFailure(code: "deviceLocked", message: "Unlock the device before sending input or reading its screen.")
        }
        return device
    }

    static func connectReadyDevice(_ device: CoreDevice) async throws -> PhysicalDeviceInputOwner {
        guard let address = device.tunnelAddress, let udid = device.udid,
              let version = device.coreDeviceVersion else {
            throw CLIOutputFailure(code: "targetNotReady",
                message: "CoreDevice did not report the tunnel address, hardware UDID, or version. Check the device in Xcode.")
        }

        let lease = try PhysicalDeviceInputLease(udid: udid)
        let directory = try await DeviceServiceDirectory.connect(tunnelAddress: address, expectedUDID: udid)
        return PhysicalDeviceInputOwner(directory: directory, tunnelAddress: address, deviceIdentifier: device.identifier,
                                   coreDeviceVersion: version, lease: lease)
    }

    var acceptsInput: Bool { !closed && !uncertain }

    func matchesReadyDevice(_ device: CoreDevice) -> Bool {
        !closed && !uncertain && device.tunnelAddress == tunnelAddress
            && device.identifier == deviceIdentifier && device.coreDeviceVersion == coreDeviceVersion
    }

    func display(timeout: TimeInterval = 8) async throws -> PhysicalDeviceDisplay {
        try begin()
        defer { busy = false }
        return try await readDisplay(timeout: timeout)
    }

    /// Keeps a tree read's settlement of a stale display report for as long as the device reports the
    /// same display. The broker forgets it at the start of every lease.
    func keep(settled display: PhysicalDeviceDisplay) { settled = display }
    func forgetSettlement() { settled = nil }

    /// Sends touches, keys or a button, as the event a simulator would take, through an input session
    /// over the device's HID connection. `allowPartial` lets it end with a touch still down, for the
    /// next operation to move or lift. Keys and buttons need no display.
    func perform(_ event: FBSimulatorHIDEvent, on display: PhysicalDeviceDisplay? = nil,
                 edge: FBSimulatorHIDLogicalEdge? = nil, allowPartial: Bool = false,
                 admissionDeadline: ContinuousClock.Instant? = nil) async throws {
        try begin()
        defer { busy = false }
        let events = Self.flattened(event)
        guard (1...8_192).contains(events.filter { if case .delay = $0 { false } else { true } }.count) else {
            throw CLIOutputFailure(code: "invalidArguments", message: "Device input requires 1 to 8192 steps.")
        }
        var activeCount: Int? = held == nil ? nil : 1
        var keys: Set<UInt32> = []
        var buttons: Set<FBSimulatorHIDButton> = []
        var points: [CGPoint] = []
        for item in events {
            switch item {
            case let .delay(seconds):
                try Self.validateDelay(seconds)
            case let .touch(direction, x, y):
                points.append(CGPoint(x: x, y: y))
                try Self.contact(1, direction, &activeCount)
            case let .twoFingerTouch(direction, first, second):
                guard first != second else {
                    throw CLIOutputFailure(code: "invalidArguments", message: "A touch step requires one or two distinct points.")
                }
                points += [first, second]
                try Self.contact(2, direction, &activeCount)
            case let .keyboard(direction, code):
                guard code <= 255 else {
                    throw CLIOutputFailure(code: "invalidArguments", message: "HID key usage codes must be between 0 and 255.")
                }
                guard direction == .down ? keys.insert(code).inserted : keys.remove(code) != nil else {
                    throw Self.invalidKeySequence
                }
                try requireNoContact()
            case let .button(direction, button):
                // The side button and Apple Pay are the power button on the wire, which only `button lock`
                // may press, after its own checks.
                guard [.homeButton, .lock, .siri].contains(button) else {
                    throw CLIOutputFailure(code: "unsupportedOnDevice", message: "A device takes the Home, lock and Siri buttons.")
                }
                guard direction == .down ? buttons.insert(button).inserted : buttons.remove(button) != nil else {
                    throw Self.invalidButtonSequence
                }
                try requireNoContact()
            default:
                throw CLIOutputFailure(code: "invalidArguments", message: "A device takes touches, keys and buttons.")
            }
        }
        guard keys.isEmpty else { throw Self.invalidKeySequence }
        guard buttons.isEmpty else { throw Self.invalidButtonSequence }
        guard allowPartial || activeCount == nil else { throw Self.invalidContactSequence }

        var geometry: PhysicalDeviceDisplay?
        if !points.isEmpty {
            let measured: PhysicalDeviceDisplay
            if let display {
                measured = display
            } else {
                measured = try await readDisplay(timeout: 8)
            }
            if let held, held.display != measured {
                try await releaseHeld()
                throw CLIOutputFailure(code: "screenChanged", message: "The device display changed during a held contact.")
            }
            if let held, held.edge != edge { throw Self.invalidContactSequence }
            for point in points { _ = try measured.normalized(point) }
            geometry = measured
        }

        try await directory.prepareHID()
        if let admissionDeadline, ContinuousClock().now >= admissionDeadline {
            throw CLIOutputFailure(code: "timeout",
                message: "The element selection expired before AXe could send input.")
        }
        try await run(events, on: geometry, edge: edge, rotation: try geometry?.context.rotation ?? .rot0,
                      holding: allowPartial)
    }

    /// A touch's first DOWN begins a contact, a later one moves it, and UP ends it.
    private static func contact(_ count: Int, _ direction: FBSimulatorHIDDirection, _ active: inout Int?) throws {
        if let current = active {
            guard current == count else { throw invalidContactSequence }
            if direction == .up { active = nil }
        } else {
            guard direction == .down else { throw invalidContactSequence }
            active = count
        }
    }

    /// The event's input in order. Keys follow one another with no wait added: a 229-character line was
    /// exact 12 times of 12 that way on an iPad Pro by cable (iPadOS 27.2.1) and an iPhone Duo over Wi-Fi
    /// (iOS 27.3), in about a second where a 30 ms wait between keys took 20.
    private static func flattened(_ event: FBSimulatorHIDEvent) -> [FBSimulatorHIDEvent] {
        if case let .composite(items) = event { return items.flatMap(flattened) }
        return [event]
    }

    /// Runs input through an input session over the device's HID connection: a complete gesture in
    /// one session, and a held touch in the session that keeps it until it is lifted. The connection
    /// stays open for the next command; a failed operation leaves this owner refusing more input.
    private func run(_ events: [FBSimulatorHIDEvent], on display: PhysicalDeviceDisplay?,
                     edge: FBSimulatorHIDLogicalEdge?, rotation: FBSimulatorHIDDisplayRotation,
                     holding: Bool) async throws {
        let session: FBSimulatorHIDSession
        let transport: PhysicalHIDTransport
        if let held {
            (session, transport) = (held.session, held.transport)
        } else {
            transport = PhysicalHIDTransport(directory: directory, display: display,
                edge: edge?.nativeEdge(for: rotation) ?? .none)
            let observation = try display?.observation ?? Self.noDisplay
            let fixed = FBSimulatorHIDFixedObservation(observation)
            session = FBSimulatorHIDSession(transport: transport, observation: observation,
                freshnessProvider: fixed, liveProvider: fixed)
        }
        do {
            if holding || held != nil {
                _ = try await session.submitOwnedPart(.composite(events))
                if await session.status().hasRetainedContact, let display {
                    held = (session, transport, display, edge)
                } else {
                    held = nil
                    _ = try await session.close()
                }
            } else {
                _ = try await session.execute(.composite(events))
                _ = try await session.close()
            }
        } catch {
            held = nil
            uncertain = true
            throw await Self.failure(error, session: session, transport: transport)
        }
    }

    /// The device's own error for a failed operation: a release that did not go out, an interruption,
    /// or what the connection threw. After an interruption the session cannot confirm a device's
    /// display, so it calls every cleanup uncertain; whether each release went out decides here, as it
    /// did before device input ran through the session.
    private static func failure(_ error: Error, session: FBSimulatorHIDSession,
                                transport: PhysicalHIDTransport) async -> Error {
        guard case let FBSimulatorHIDSessionError.interrupted(reason, cleanup) = error else { return error }
        if cleanup == .uncertain, await !releasesWentOut(session) {
            return CLIOutputFailure(code: "cleanupUncertain",
                message: "AXe could not send all release events. Check the device before sending more input.")
        }
        if reason == .cancelled { return CancellationError() }
        return await transport.lastError ?? error
    }

    /// Whether the last cleanup sent every release and drained the connection in time.
    private static func releasesWentOut(_ session: FBSimulatorHIDSession) async -> Bool {
        guard let evidence = await session.cleanupEvidence(), !evidence.timedOut,
              evidence.drainCompletedUptime != nil || evidence.releases.isEmpty else { return false }
        return evidence.releases.allSatisfy { $0.returnedSuccessfully && $0.errorDescription == nil }
    }

    /// Lifts a held touch through the session that holds it.
    private func releaseHeld() async throws {
        guard let held else { return }
        self.held = nil
        if try await held.session.close().cleanup == .uncertain {
            uncertain = true
            throw CLIOutputFailure(code: "cleanupUncertain",
                message: "AXe could not send all release events. Check the device before sending more input.")
        }
    }

    /// Keys and buttons need no display; their session is given one it never uses.
    private static let noDisplay = try! FBSimulatorHIDSessionObservation(simulatorUDID: "physical-device",
        bootIdentity: "physical-device", screenID: 0, screenUniqueID: "default", axDisplayID: 0,
        displayContext: FBSimulatorHIDDisplayContext(hidTarget: 0, nativePixelSize: CGSize(width: 1, height: 1),
            scale: 1, rotation: .rot0),
        poseRevision: "operation-boundary")

    func rotate(_ direction: PhysicalRotationDirection, timeout: TimeInterval = 8) async throws {
        try begin()
        defer { busy = false }
        try requireNoContact()
        guard timeout.isFinite, (0.5...15).contains(timeout) else {
            throw CLIOutputFailure(code: "invalidArguments", message: "Device rotation timeout must be 0.5 to 15 seconds.")
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        func remaining() throws -> TimeInterval {
            let interval = clock.now.duration(to: deadline)
            guard interval > .zero else {
                throw CLIOutputFailure(code: "rotationUnconfirmed",
                    message: "The device did not report a changed display orientation within the rotation timeout.")
            }
            return interval.timeInterval
        }
        settled = nil
        // Fail before rotating if the display cannot be read.
        var previous = try await readDisplay(timeout: remaining())
        let turned: (PhysicalDeviceDisplay) -> Bool
        let unconfirmed: CLIOutputFailure
        var reportedOrientation: String?
        if previous.turnsFromPose {
            let turn = try await turnPose(direction, from: previous)
            turned = { (try? $0.interfaceDegrees) == turn }
            unconfirmed = CLIOutputFailure(code: "rotationUnconfirmed",
                message: "AXe turned the device's pose, but its screen did not follow. The app in front may not "
                    + "support that orientation, or orientation lock is on.")
        } else {
            let reported = try await requestOrientation(direction, showing: previous, timeout: remaining())
            turned = { $0.matches(deviceOrientation: reported) }
            reportedOrientation = reported
            unconfirmed = CLIOutputFailure(code: "rotationUnconfirmed",
                message: "The device reported \(reported), but its display did not reach that orientation. The app or "
                    + "device may not support it, or the display state lagged. Rotate again.")
        }
        // Confirmed turns matched within about a second. An iPhone asked to turn upside down, or an iPad whose
        // display state lagged, never changed afterwards, so stop once the display has stood still this long.
        let settle: Duration = .milliseconds(2_500)
        var lastChange = clock.now
        var last = previous
        while true {
            let now = clock.now
            guard now.duration(to: deadline) > .milliseconds(150), now - lastChange < settle else {
                if let reportedOrientation, last.lags(behind: reportedOrientation) {
                    throw PhysicalRotationLag(reported: reportedOrientation, failure: unconfirmed)
                }
                throw unconfirmed
            }
            let after: PhysicalDeviceDisplay
            do {
                after = try await readDisplay(timeout: remaining())
            } catch DeviceServiceError.timeout {
                throw unconfirmed
            }
            last = after
            if turned(after), (try? after.requireResolvedOrientation()) != nil { return }
            if after != previous {
                previous = after
                lastChange = clock.now
            }
            try await Self.wait(min(0.1, try remaining()))
        }
    }

    /// Turns an iPhone Duo by the pose its screens follow, as Xcode's Device Hub does. The orientation
    /// request every other device takes changes a Duo's device orientation and leaves its screens as
    /// they were: iOS turns them from the pose `locationd` works out, and on a phone that has not been
    /// told its standby state there is no pose to work out. So this sends the standby state, then the
    /// orientation to hold, and returns the rotation the screen should then show. The hinge angle, the
    /// pose's third input, is the phone's own.
    private func turnPose(_ direction: PhysicalRotationDirection, from display: PhysicalDeviceDisplay) async throws -> Int {
        guard let turn = FBSimulatorDuoOrientation.quarterTurn(direction == .left ? .left : .right,
                  fromRotation: try display.interfaceDegrees, outerScreen: !display.isSecondaryBuiltIn),
              let orientation = CoreDeviceHIDMessage.duoOrientation(turn.orientation) else {
            throw CLIOutputFailure(code: "rotationUnconfirmed",
                message: "The device's screen reports an orientation AXe does not turn it from. Read the screen again.")
        }
        try await PhysicalDeviceTrace.measure("rotate.pose") {
            try await directory.sendDuoPose(standbyOff: CoreDeviceHIDMessage.duoStandbyOff, orientation: orientation)
        }
        PhysicalDeviceTrace.note("rotate.pose", "held \(turn.orientation.rawValue), screen to show \(turn.rotation)")
        return turn.rotation
    }

    /// Asks the device to turn its orientation a quarter turn, and returns the orientation it then reports.
    private func requestOrientation(_ direction: PhysicalRotationDirection, showing previous: PhysicalDeviceDisplay,
                                    timeout: TimeInterval) async throws -> String {
        let reply = try await directory.request(service: Self.controlService, body: [
            "featureIdentifier": .string("com.apple.coredevice.feature.remote.devicecontrol.orientation"),
            "messageType": .string("OrientationRequest"),
            "payload": .dictionary(["rotate": .dictionary(["_0": .string(direction.rawValue)])]),
        ], timeout: timeout)
        let payload = reply["payload"]?.dictionaryValue ?? reply
        guard let reported = payload["currentDeviceOrientation"]?.stringValue,
              let locked = payload["currentDeviceOrientationLocked"],
              locked == .bool(false) || locked == .bool(true) else {
            // The request was delivered, so the device may have turned.
            throw CLIOutputFailure(code: "rotationUnconfirmed",
                message: "The device returned an unreadable rotation reply, so AXe could not confirm whether it "
                    + "rotated. Read the screen before rotating again.")
        }
        guard locked == .bool(false) else {
            throw CLIOutputFailure(code: "rotationLocked",
                message: "The device reported orientation lock, so the rotation request had no effect. Turn off "
                    + "the orientation lock and rotate again.")
        }
        // A quarter turn always changes the orientation, so a reply naming the one the display showed
        // before the request means the display stayed where it was. An iPad's display report can lag a
        // turn behind its interface, and then names the next orientation before the turn: that report
        // disagrees with the device's own orientation, and says nothing here.
        guard previous.needsSettling || !previous.matches(deviceOrientation: reported) else {
            throw CLIOutputFailure(code: "rotationUnconfirmed",
                message: "The device reported \(reported), which its display already showed, so the screen did "
                    + "not turn.")
        }
        return reported
    }

    func close() async throws {
        guard !closed else { return }
        closed = true
        defer {
            directory.close()
            lease = nil
        }
        try await finishClient()
    }

    func finishClient() async throws {
        guard !busy else {
            throw CLIOutputFailure(code: "busy", message: "The current device operation has not stopped.")
        }
        do {
            try await releaseHeld()
            try await directory.drainHID()
        } catch {
            uncertain = true
            throw error
        }
    }

    private func begin() throws {
        try Task.checkCancellation()
        guard !closed, !uncertain else {
            throw CLIOutputFailure(code: "inputUnavailable", message: "The physical device input session cannot accept more input.")
        }
        guard !busy else {
            throw CLIOutputFailure(code: "busy", message: "Another action owns this physical device input session.")
        }
        busy = true
    }

    private func requireNoContact() throws {
        if held != nil {
            throw CLIOutputFailure(code: "busy", message: "Finish the held device touch before sending other input.")
        }
    }

    /// The display report, asked again when a connection for it gets no answer.
    ///
    /// Each report is a new connection to the device, answered in well under a second. Over a Wi-Fi
    /// tunnel one now and then is never answered (iPhone Duo and iPad Pro, iOS 27, 2 December 2026), and
    /// waiting the whole time for it failed the command that asked: a tree read, a tap by ID, a
    /// split-view command. A report changes nothing on the device, so a silent one is abandoned after
    /// `displayAnswerTime` and asked again while the caller's time lasts.
    private func readDisplay(timeout: TimeInterval) async throws -> PhysicalDeviceDisplay {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var attempt = 0
        while true {
            let remaining = clock.now.duration(to: deadline).timeInterval
            guard remaining > 0 else { throw DeviceServiceError.timeout }
            let share = min(remaining, Self.displayAnswerTime)
            do {
                let display = try await PhysicalDeviceTrace.measure("display") {
                    try await directory.readDisplay(deviceIdentifier: deviceIdentifier,
                        coreDeviceVersion: coreDeviceVersion, timeout: share)
                }
                if let settled, settled == display { return settled }
                return display
            } catch let error as DeviceServiceError {
                switch error {
                case .timeout, .connectionFailed:
                    attempt += 1
                    guard clock.now.duration(to: deadline) > .milliseconds(300) else { throw error }
                    PhysicalDeviceTrace.note("display.retry", seconds: nil, "attempt \(attempt)")
                    try await Task.sleep(for: .milliseconds(100))
                default:
                    throw error
                }
            }
        }
    }

    /// How long one display report may take before it is asked again. A report took 0.03 to 0.2 s.
    static let displayAnswerTime: TimeInterval = 2

    private static var invalidContactSequence: CLIOutputFailure {
        CLIOutputFailure(code: "invalidArguments", message: "Device touch steps must use matching down, move, and up contacts.")
    }

    private static var invalidKeySequence: CLIOutputFailure {
        CLIOutputFailure(code: "invalidArguments", message: "Each device key down requires one matching key up.")
    }

    private static var invalidButtonSequence: CLIOutputFailure {
        CLIOutputFailure(code: "invalidArguments", message: "Each device button down requires one matching button up.")
    }

    private static func validateDelay(_ delay: TimeInterval) throws {
        guard delay.isFinite, (0...30).contains(delay) else {
            throw CLIOutputFailure(code: "invalidArguments", message: "An input step delay must be 0 to 30 seconds.")
        }
    }

    private static func wait(_ delay: TimeInterval) async throws {
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    }

}

/// The device's HID connection as an input session's transport: the messages a simulator's DTUHID
/// connection sends, written to the tunnel. The owner keeps the connection open between sessions and
/// drains it once, when the command closes.
actor PhysicalHIDTransport: FBSimulatorHIDTransport, FBSimulatorHIDOwnedCleanupTransport {
    private let directory: DeviceServiceDirectory
    private let display: PhysicalDeviceDisplay?
    private let edge: FBSimulatorHIDNativeEdge
    private var contact = DigitizerContactTracker()
    private var pair = DigitizerContactTracker()
    /// What the connection threw last, which the owner reports in place of the session's summary.
    private(set) var lastError: Error?

    init(directory: DeviceServiceDirectory, display: PhysicalDeviceDisplay?, edge: FBSimulatorHIDNativeEdge) {
        self.directory = directory
        self.display = display
        self.edge = edge
    }

    nonisolated func disconnect() {}
    func flush() async throws {}

    func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double) async throws {
        try await send(touch(CGPoint(x: x, y: y), nil) { contact.eventType(for: direction) })
    }

    func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws {
        try await send(touch(finger1, finger2) { pair.eventType(for: direction) })
    }

    func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws {
        try await send(button.message(down: direction == .down))
    }

    func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws {
        try await send(CoreDeviceHIDMessage.key(UInt64(keyCode), down: direction == .down))
    }

    func releaseOwnedInput(_ release: FBSimulatorHIDOwnedRelease) async throws {
        switch release {
        case let .touch(point): try await send(touch(point, nil) { contact.eventType(for: .up) }, cleanup: true)
        case let .pair(first, second): try await send(touch(first, second) { pair.eventType(for: .up) }, cleanup: true)
        case let .key(code): try await send(CoreDeviceHIDMessage.key(UInt64(code), down: false), cleanup: true)
        case let .button(button): try await send(button.message(down: false), cleanup: true)
        }
    }

    /// The phase is taken only once the points are on the display, so a refused touch leaves the
    /// contact as it was.
    private func touch(_ first: CGPoint, _ second: CGPoint?,
                       phase: () -> DigitizerEventType) throws -> [String: RemoteXPCValue] {
        guard let display else { throw CLIOutputFailure(code: "inputUnavailable", message: "A touch needs the device display.") }
        let points = (try display.normalized(first), try second.map(display.normalized))
        return CoreDeviceHIDMessage.touch(points.0, points.1, phase: phase(), edge: edge.deviceNumber, target: display.hidTarget)
    }

    private func send(_ message: [String: RemoteXPCValue], cleanup: Bool = false) async throws {
        do { try await directory.sendHID(message, cleanup: cleanup) } catch {
            lastError = error
            throw error
        }
    }
}

private extension FBSimulatorHIDButton {
    func message(down: Bool) -> [String: RemoteXPCValue] {
        let usage = dtuhidUsage ?? (0x0C, 0x30)
        return CoreDeviceHIDMessage.button(page: UInt64(usage.page), usage: UInt64(usage.code), down: down)
    }
}

private final class PhysicalDeviceInputLease: Sendable {
    private let descriptor: Int32

    init(udid: String) throws {
        let endpoint = try HIDBroker.endpointPath(simulatorUDID: udid.uppercased(),
            developerDirectory: "/physical-device-input", version: 1)
        do {
            descriptor = try HIDBroker.acquireLifetimeLock(endpoint: endpoint)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EWOULDBLOCK) {
            throw CLIOutputFailure(code: "busy", message: "Another AXe process owns input on this physical device.")
        }
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }
}
