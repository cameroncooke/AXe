import ArgumentParser
import Foundation
import FBControlCore
import FBSimulatorControl

struct Key: PhysicalDeviceCommand {
    static let configuration = CommandConfiguration(
        abstract: "Press one key by HID keycode.",
        discussion: """
        Common keycodes: 40 Return, 41 Escape, 42 Backspace, 43 Tab, 44 Space, 4 to 29 the letters a to z. With --agent, pass the --snapshot-id and --ref of the focused TextField, or of a web field (wN), which AXe taps first so the caret is at the end of its text.

        Examples:
          axe key 40 --udid <UDID>
          axe key 42 --duration 1 --udid <UDID>
        """
    )
    
    @Argument(help: "HID keycode, 0 to 255.")
    var keycode: Int
    
    @Option(name: .customLong("duration"), help: "Seconds to hold the key, up to 10; not with --agent.")
    var duration: Double?
    
    @Option(name: .customLong("udid"), help: "UDID of the simulator or physical device.")
    var simulatorUDID: String

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions

    @OptionGroup var selectedInput: SelectedInputOptions
    @OptionGroup var selectedOutput: SelectedOutputOptions
    @OptionGroup var selectedKeyboard: SelectedKeyboardOptions
    @OptionGroup var agentMode: AgentModeOptions

    func validate() throws {
        try agentMode.validate()
        if agentMode.enabled {
            try selectedKeyboard.validateFocusCheckInterval()
            try AgentModeCommandAdapter.validateContext(input: selectedInput, expectedPID: selectedKeyboard.expectedPID)
            guard agentMode.elementRef != nil, selectedKeyboard.focusID == nil, duration == nil else {
                throw ValidationError("Agent key requires --snapshot-id and --ref for an already focused TextField, with no --focus-id or --duration.")
            }
        } else {
            try selectedKeyboard.validate(input: selectedInput)
        }
        // Validate keycode range
        guard keycode >= 0 && keycode <= 255 else {
            throw ValidationError("Keycode must be between 0 and 255.")
        }
        
        // Validate duration if provided
        if let duration = duration {
            guard duration > 0 else {
                throw ValidationError("Duration must be greater than 0.")
            }
            guard duration <= 10.0 else {
                throw ValidationError("Duration must not exceed 10 seconds.")
            }
        }
    }

    func agentRequest() throws -> SelectedHIDRequest {
        let events = try KeyboardPrimitives.from(selectedKeyboardEvent())
        return try AgentModeCommandAdapter.request(AgentModeRequest(kind: .keyPress,
            expectedPID: selectedKeyboard.expectedPID, snapshotID: agentMode.snapshotID,
            ref: agentMode.elementRef, keyEvents: events,
            focusCheckInterval: selectedKeyboard.focusCheckInterval), input: selectedInput)
    }

    func validateOnDevice(inBatch: Bool) throws {
        try selectedInput.refuseOnDevice(agent: agentMode.enabled,
            "Physical key presses do not support agent or selected display options.")
    }

    func runOnDevice(_ input: PhysicalDeviceInput) async throws {
        let code = UInt64(keycode)
        try await input.keys([PhysicalKeyStep(code: code, pressed: true, delayAfter: duration ?? 0.03),
                              PhysicalKeyStep(code: code, pressed: false)])
    }

    func run() async throws {
        if agentMode.enabled {
            // Agent mode is the same command on a simulator and on a physical device.
            try await AgentModeCommandAdapter.send(agentRequest(), simulatorUDID: simulatorUDID)
            return
        }
        if try await runOnDeviceIfTargeted() { return }
        if selectedInput.mode == .selected {
            try selectedKeyboard.send(input: selectedInput, event: selectedKeyboardEvent(), simulatorUDID: simulatorUDID,
                verbose: selectedOutput.verbose)
            return
        }
        let logger = AxeLogger()
        try await setup(logger: logger)
        
        try await performGlobalSetup(logger: logger)

        logger.info().log("Pressing key with keycode: \(keycode)")
        if let duration = duration {
            logger.info().log("Duration: \(duration) seconds")
        }

        try await OrdinaryBrokerInput.performKeyboard(
            hidEvent, simulatorUDID: simulatorUDID, logger: logger,
            verbose: selectedOutput.verbose
        )
        
        logger.info().log("Key press completed successfully")
    }

    /// The one key event for every route: ordinary, selected, agent and batch.
    var hidEvent: FBSimulatorHIDEvent {
        if let duration {
            return .composite([.keyboard(direction: .down, keyCode: UInt32(keycode)),
                .delay(duration), .keyboard(direction: .up, keyCode: UInt32(keycode))])
        }
        return .shortKeyPress(UInt32(keycode))
    }

    func selectedKeyboardEvent() throws -> FBSimulatorHIDEvent {
        try validate()
        return hidEvent
    }
} 
