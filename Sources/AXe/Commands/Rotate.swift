import ArgumentParser
import Foundation
import FBControlCore
import FBSimulatorControl

struct Rotate: PhysicalDeviceCommand {
    static let configuration = CommandConfiguration(
        abstract: "Rotate a simulator or a physical device left or right.",
        discussion: """
        AXe waits until the screen reaches the new orientation; on the iPhone Duo it then prints the active screen. This is not the two-finger gesture rotate.

        Examples:
          axe rotate left --udid <UDID>
          axe rotate right --udid <UDID>
        """)
    @Argument(help: "left or right.") var direction: String
    @Option(name: .customLong("udid"), help: "UDID of the simulator or physical device.") var simulatorUDID: String

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions
    @Option(name: .customLong("screen-id"), help: "iPhone Duo: refuse unless this screen is active.") var screenID: UInt32?
    @Option(name: .customLong("screen-uuid"), help: "That screen's UUID from axe displays; pass both.") var screenUUID: String?
    @Option(name: .customLong("expected-boot"),
        help: ArgumentHelp("Refuse unless the simulator boot identity is PID:SECONDS:MICROSECONDS.", visibility: .hidden))
    var expectedBoot: String?
    @Option(name: .customLong("timeout"), help: "Seconds to wait for the rotation, 0.5 to 15.") var timeout: Double = 8
    @Flag(name: .customLong("verbose"), help: "iPhone Duo: print the full reply as JSON instead of the summary.")
    var verbose = false

    func validate() throws {
        guard FBSimulatorRotationDirection(rawValue: direction) != nil else {
            throw ValidationError("Direction must be left or right")
        }
        guard timeout.isFinite, (0.5...15).contains(timeout) else {
            throw ValidationError("--timeout must be in 0.5...15 seconds")
        }
        if AutomationTarget.isPhysicalInputUDID(simulatorUDID) { return }
        guard UUID(uuidString: simulatorUDID) != nil else { throw ValidationError("Invalid simulator UDID") }
        guard (screenID == nil) == (screenUUID == nil) else {
            throw ValidationError("Pass both --screen-id and --screen-uuid, or neither")
        }
        if let screenUUID, UUID(uuidString: screenUUID) == nil { throw ValidationError("Invalid --screen-uuid") }
        if let expectedBoot {
            try SelectedHingeRequest(kind: .read, expectedBootIdentity: expectedBoot,
                degrees: nil, toleranceDegrees: nil, timeoutSeconds: nil).validate()
        }
    }

    func request(screenID: UInt32, screenUUID: UUID, bootIdentity: String) throws -> SelectedHIDRequest {
        guard let direction = FBSimulatorRotationDirection(rawValue: direction) else {
            throw ValidationError("Direction must be left or right")
        }
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: screenID, screenUUID: screenUUID, operation: .complete, token: nil,
            payload: .rotation(SelectedRotationRequest(direction: direction, expectedBootIdentity: bootIdentity, timeoutSeconds: timeout)))
        try request.validate()
        return request
    }

    func validateOnDevice(inBatch: Bool) throws {
        guard screenID == nil, screenUUID == nil, expectedBoot == nil, !verbose else {
            throw AutomationTarget.unsupportedOnDevice("Physical rotation does not accept simulator display, boot or verbose options.")
        }
    }

    func runOnDevice(_ input: PhysicalDeviceInput) async throws {
        try await input.rotate(direction == "left" ? .left : .right, timeout: timeout)
    }

    func reportOnDevice(_ result: Void) throws {
        let output = RotateOutput(udid: simulatorUDID, direction: direction, previousRotation: nil, activeScreen: nil)
        try DeviceState.emit(output, text: output.textLines)
    }

    func run() async throws {
        if try await runOnDeviceIfTargeted() { return }
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: AxeLogger())
        if (try? FBSimulatorNativeContextReader.capability(for: simulator))?.hinge != .supported {
            try await turnOneScreenSimulator(simulator)
            return
        }
        let display: (id: UInt32, uuid: UUID)
        let boot: String
        if let screenID, let screenUUID, let uuid = UUID(uuidString: screenUUID) {
            display = (screenID, uuid)
            boot = try expectedBoot ?? DeviceState.currentBootIdentity(udid: simulatorUDID)
        } else {
            let discovery = try await DeviceState.settledDiscovery(for: simulator)
            let active = discovery.readback.snapshot.activePanel.identity
            display = (active.displayID, active.uniqueID)
            boot = expectedBoot ?? discovery.bootIdentity
        }
        let response = try SelectedHIDBroker.send(
            try request(screenID: display.id, screenUUID: display.uuid, bootIdentity: boot),
            simulatorUDID: simulatorUDID)
        let receipt = try Self.receipt(from: response, verbose: verbose)
        let (discovery, displays) = try await DeviceState.displays(for: simulator)
        guard discovery.bootIdentity == boot else {
            throw CLIOutputFailure(code: "bootChanged",
                message: "The simulator restarted after the rotation. Read its state again.")
        }
        guard !verbose else { return }
        let output = RotateOutput(udid: simulatorUDID, direction: receipt.direction.rawValue,
            previousRotation: receipt.before.rotation, activeScreen: displays.activeScreen)
        try DeviceState.emit(output, text: output.textLines)
    }

    /// The orientation a quarter turn from `rotation` degrees, as Simulator's Rotate Left and Rotate
    /// Right give it. An iPhone has no upside-down portrait, so a turn that would land there goes on
    /// to the next landscape.
    static func turned(from rotation: Int, left: Bool, isPad: Bool) -> (rotation: Int, orientation: FBSimulatorHIDDeviceOrientation)? {
        let step = left ? 90 : 270
        var target = (((rotation % 360) + 360) % 360 + step) % 360
        if target == 180, !isPad { target = (target + step) % 360 }
        let orientations: [Int: FBSimulatorHIDDeviceOrientation] = [0: .portrait, 90: .landscapeLeft,
                                                                    180: .portraitUpsideDown, 270: .landscapeRight]
        return orientations[target].map { (target, $0) }
    }

    /// An ordinary iPhone or iPad simulator: sends the device orientation, as Simulator's Rotate menu
    /// does, and waits for the screen to follow. An app that does not take the orientation keeps the
    /// screen as it was, which is reported as `rotationUnconfirmed`.
    private func turnOneScreenSimulator(_ simulator: FBSimulator) async throws {
        guard screenID == nil, screenUUID == nil, expectedBoot == nil, !verbose else {
            throw CLIOutputFailure(code: "invalidArguments",
                message: "--screen-id, --screen-uuid and --verbose are for the iPhone Duo.")
        }
        let (_, before) = try await DeviceState.displays(for: simulator)
        let isPad = (simulator.device.deviceType?.name ?? "").hasPrefix("iPad")
        guard let rotation = before.activeScreen.rotation,
              let turn = Self.turned(from: rotation, left: direction == "left", isPad: isPad) else {
            throw CLIOutputFailure(code: "rotationFailed", message: "The screen's orientation could not be read.")
        }
        let hid = try await FBSimulatorHID.ready(for: simulator)
        try await FBSimulatorHIDEvent.deviceOrientation(turn.orientation).sendAsync(on: hid)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            try await Task.sleep(nanoseconds: 150_000_000)
            let (_, displays) = try await DeviceState.displays(for: simulator)
            if displays.activeScreen.rotation == turn.rotation {
                let output = RotateOutput(udid: simulatorUDID, direction: direction, previousRotation: rotation,
                    activeScreen: displays.activeScreen)
                try DeviceState.emit(output, text: output.textLines)
                return
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw CLIOutputFailure(code: "rotationUnconfirmed",
            message: "The screen did not turn within \(timeout) s. The app on screen may not take that orientation.")
    }

    /// `verbose` prints the receipt; the checks and codes are the same with or without it.
    static func receipt(from response: SelectedHIDResponse, verbose: Bool) throws -> FBSimulatorRotationReceipt {
        if verbose { try SelectedHIDBroker.writeReceipt(response) }
        guard response.error == nil, let receipt = response.rotation?.receipt else {
            throw DeviceStateFailure.rotation(response)
        }
        return receipt
    }
}

/// A physical device reports only the direction; the iPhone Duo adds its rotation before and the
/// active screen after.
struct RotateOutput: Encodable {
    let udid: String
    let direction: String
    let previousRotation: Int?
    let activeScreen: ScreenStateOutput?

    var textLines: [String] {
        ["Rotated \(direction)"] + (activeScreen.map { DeviceStateText.screenLines($0, active: true) } ?? [])
    }
}
