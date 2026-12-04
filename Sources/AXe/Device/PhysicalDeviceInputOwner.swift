import CoreGraphics
import Darwin
import FBSimulatorControl
import Foundation

enum PhysicalTouchPhase: UInt64, Codable, Sendable {
    case down = 0
    case move = 1
    case up = 2
}

struct PhysicalTouchStep: Codable, Sendable {
    let points: [CGPoint]
    let phase: PhysicalTouchPhase
    var edge: FBSimulatorHIDLogicalEdge? = nil
    var delayAfter: TimeInterval = 0
}

struct PhysicalKeyStep: Codable, Sendable {
    let code: UInt64
    let pressed: Bool
    var delayAfter: TimeInterval = 0.03
}

enum PhysicalRotationDirection: String, Codable, Sendable { case left, right }

enum PhysicalDeviceButton: UInt64, Codable, Sendable {
    case home = 0x40
    case lock = 0x30
    case siri = 0xCF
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

    func perform(_ plan: [PhysicalTouchStep], on display: PhysicalDeviceDisplay? = nil,
                 allowPartial: Bool = false, admissionDeadline: ContinuousClock.Instant? = nil) async throws {
        try begin()
        defer { busy = false }
        guard !plan.isEmpty, plan.count <= 8_192 else {
            throw CLIOutputFailure(code: "invalidArguments", message: "Device touch requires 1 to 8192 steps.")
        }

        let geometry: PhysicalDeviceDisplay
        if let display {
            geometry = display
        } else {
            geometry = try await readDisplay(timeout: 8)
        }
        if let held, held.display != geometry {
            try await releaseHeld()
            throw CLIOutputFailure(code: "screenChanged", message: "The device display changed during a held contact.")
        }

        let rotation = try geometry.context.rotation
        var activeCount: Int? = held == nil ? nil : 1
        var activeEdge = held?.edge
        var events: [FBSimulatorHIDEvent] = []
        for step in plan {
            guard (1...2).contains(step.points.count),
                  step.points.count == 1 || step.points[0] != step.points[1] else {
                throw CLIOutputFailure(code: "invalidArguments", message: "A touch step requires one or two distinct points.")
            }
            try Self.validateDelay(step.delayAfter)
            for point in step.points { _ = try geometry.normalized(point) }
            switch step.phase {
            case .down:
                guard activeCount == nil else { throw Self.invalidContactSequence }
                activeCount = step.points.count
                activeEdge = step.edge
            case .move, .up:
                guard activeCount == step.points.count, activeEdge == step.edge else { throw Self.invalidContactSequence }
                if step.phase == .up { activeCount = nil }
            }
            let direction: FBSimulatorHIDDirection = step.phase == .up ? .up : .down
            events.append(step.points.count == 1
                ? .touch(direction: direction, x: step.points[0].x, y: step.points[0].y)
                : .twoFingerTouch(direction: direction, finger1: step.points[0], finger2: step.points[1]))
            if step.delayAfter > 0 { events.append(.delay(step.delayAfter)) }
        }
        guard allowPartial || activeCount == nil else { throw Self.invalidContactSequence }

        try await directory.prepareHID()
        if let admissionDeadline, ContinuousClock().now >= admissionDeadline {
            throw CLIOutputFailure(code: "timeout",
                message: "The element selection expired before AXe could send input.")
        }
        try await run(events, on: geometry, edge: plan[0].edge, rotation: rotation, holding: allowPartial)
    }

    func keys(_ steps: [PhysicalKeyStep]) async throws {
        try begin()
        defer { busy = false }
        try requireNoContact()
        guard !steps.isEmpty, steps.count <= 8_192 else {
            throw CLIOutputFailure(code: "invalidArguments", message: "Device keyboard input requires 1 to 8192 steps.")
        }
        var planned: Set<UInt64> = []
        var events: [FBSimulatorHIDEvent] = []
        for step in steps {
            try Self.validateDelay(step.delayAfter)
            guard step.code <= 255 else {
                throw CLIOutputFailure(code: "invalidArguments", message: "HID key usage codes must be between 0 and 255.")
            }
            if step.pressed {
                guard planned.insert(step.code).inserted else { throw Self.invalidKeySequence }
            } else {
                guard planned.remove(step.code) != nil else { throw Self.invalidKeySequence }
            }
            events.append(.keyboard(direction: step.pressed ? .down : .up, keyCode: UInt32(step.code)))
            if step.delayAfter > 0 { events.append(.delay(step.delayAfter)) }
        }
        guard planned.isEmpty else { throw Self.invalidKeySequence }

        try await directory.prepareHID()
        try await run(events, on: nil)
    }

    func pressButton(_ button: PhysicalDeviceButton, hold: TimeInterval = 0.08) async throws {
        try begin()
        defer { busy = false }
        try requireNoContact()
        try Self.validateDelay(hold)
        try await directory.prepareHID()
        let target = button.hidButton
        try await run([.button(direction: .down, button: target), .delay(hold), .button(direction: .up, button: target)], on: nil)
    }

    /// Runs input through an input session over the device's HID connection: a complete gesture in
    /// one session, and a held touch in the session that keeps it until it is lifted. The connection
    /// stays open for the next command; a failed operation leaves this owner refusing more input.
    private func run(_ events: [FBSimulatorHIDEvent], on display: PhysicalDeviceDisplay?,
                     edge: FBSimulatorHIDLogicalEdge? = nil, rotation: FBSimulatorHIDDisplayRotation = .rot0,
                     holding: Bool = false) async throws {
        let session: FBSimulatorHIDSession
        let transport: PhysicalHIDTransport
        if let held {
            (session, transport) = (held.session, held.transport)
        } else {
            transport = PhysicalHIDTransport(directory: directory, display: display,
                edge: edge?.nativeEdge(for: rotation) ?? .none)
            let observation = try FBSimulatorHIDSessionObservation(simulatorUDID: deviceIdentifier,
                bootIdentity: "physical-device", screenID: UInt32(truncatingIfNeeded: display?.hidTarget ?? 0),
                screenUniqueID: display?.screenshotDisplayUniqueID ?? "default", axDisplayID: display?.lookupDisplayID ?? 0,
                displayContext: try display?.context ?? Self.noDisplay, poseRevision: "operation-boundary")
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
            throw await Self.failure(error, transport: transport)
        }
    }

    /// The device's own error for a failed operation: a release that did not go out, an interruption,
    /// or what the connection threw.
    private static func failure(_ error: Error, transport: PhysicalHIDTransport) async -> Error {
        guard case let FBSimulatorHIDSessionError.interrupted(reason, cleanup) = error else { return error }
        if cleanup == .uncertain {
            return CLIOutputFailure(code: "cleanupUncertain",
                message: "AXe could not send all release events. Check the device before sending more input.")
        }
        if reason == .cancelled { return CancellationError() }
        return await transport.lastError ?? error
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
    private static let noDisplay = try! FBSimulatorHIDDisplayContext(hidTarget: 0,
        nativePixelSize: CGSize(width: 1, height: 1), scale: 1, rotation: .rot0)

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
        let reply = try await directory.request(service: Self.controlService, body: [
            "featureIdentifier": .string("com.apple.coredevice.feature.remote.devicecontrol.orientation"),
            "messageType": .string("OrientationRequest"),
            "payload": .dictionary(["rotate": .dictionary(["_0": .string(direction.rawValue)])]),
        ], timeout: remaining())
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
        let unconfirmed = CLIOutputFailure(code: "rotationUnconfirmed",
            message: "The device reported \(reported), but its display did not reach that orientation. The app or "
                + "device may not support it, or the display state lagged. Rotate again.")
        // Confirmed turns matched within about a second. An iPhone asked to turn upside down, or an iPad whose
        // display state lagged, never changed afterwards, so stop once the display has stood still this long.
        let settle: Duration = .milliseconds(2_500)
        var lastChange = clock.now
        while true {
            let now = clock.now
            guard now.duration(to: deadline) > .milliseconds(150), now - lastChange < settle else { throw unconfirmed }
            let after: PhysicalDeviceDisplay
            do {
                after = try await readDisplay(timeout: remaining())
            } catch DeviceServiceError.timeout {
                throw unconfirmed
            }
            if after.matches(deviceOrientation: reported), (try? after.requireResolvedOrientation()) != nil { return }
            if after != previous {
                previous = after
                lastChange = clock.now
            }
            try await Self.wait(min(0.1, try remaining()))
        }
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
        try await send(touch(CGPoint(x: x, y: y), nil, contact.eventType(for: direction)))
    }

    func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws {
        try await send(touch(finger1, finger2, pair.eventType(for: direction)))
    }

    func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws {
        try await send(button.message(down: direction == .down))
    }

    func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws {
        try await send(CoreDeviceHIDMessage.key(UInt64(keyCode), down: direction == .down))
    }

    func releaseOwnedInput(_ release: FBSimulatorHIDOwnedRelease) async throws {
        switch release {
        case let .touch(point): try await send(touch(point, nil, contact.eventType(for: .up)), cleanup: true)
        case let .pair(first, second): try await send(touch(first, second, pair.eventType(for: .up)), cleanup: true)
        case let .key(code): try await send(CoreDeviceHIDMessage.key(UInt64(code), down: false), cleanup: true)
        case let .button(button): try await send(button.message(down: false), cleanup: true)
        }
    }

    private func touch(_ first: CGPoint, _ second: CGPoint?, _ phase: DigitizerEventType) throws -> [String: RemoteXPCValue] {
        guard let display else { throw CLIOutputFailure(code: "inputUnavailable", message: "A touch needs the device display.") }
        return CoreDeviceHIDMessage.touch(try display.normalized(first), try second.map(display.normalized), phase: phase,
                                          edge: edge, target: display.hidTarget)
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

extension PhysicalDeviceButton {
    var hidButton: FBSimulatorHIDButton {
        switch self {
        case .home: .homeButton
        case .lock: .lock
        case .siri: .siri
        }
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
