import ArgumentParser
import Foundation
import FBControlCore
import FBSimulatorControl

struct Displays: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show a simulator's or device's screens, their sizes in points, the active one and the hinge angle.",
        discussion: """
        Waits for a fold or rotation to finish before reading. Sizes are in points, the units of every AXe coordinate. Pass the active screen's id and uuid as --screen-id and --screen-uuid when a command must refuse to act on any other screen.

        Example:
          axe displays --udid <UDID>
        """
    )

    @Option(name: .customLong("udid"), help: "UDID of the simulator or physical device.")
    var simulatorUDID: String

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions

    @Flag(name: .customLong("verbose"), help: "Print the full display measurements as JSON, including pixels and boot identity.")
    var verbose = false

    func validate() throws {
        if AutomationTarget.isPhysicalInputUDID(simulatorUDID) { return }
        guard UUID(uuidString: simulatorUDID) != nil else {
            throw ValidationError("--udid must be a simulator UDID.")
        }
    }

    func run() async throws {
        if let device = try await AutomationTarget.physicalInputDevice(udid: simulatorUDID) {
            try await runOnDevice(device)
            return
        }
        let logger = AxeLogger()
        let simulator = try await DeviceState.bootedSimulator(udid: simulatorUDID, logger: logger)
        let discovery = try await DeviceState.settledDiscovery(for: simulator)
        if verbose {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let output = DisplayDiscoveryOutput(snapshot: discovery.readback.snapshot,
                bootIdentity: discovery.bootIdentity, startedUptime: discovery.startedUptime,
                finishedUptime: discovery.finishedUptime)
            try CLIOutput.writeJSONText(String(decoding: try encoder.encode(output), as: UTF8.self))
            return
        }
        let (_, output) = try await DeviceState.displays(for: simulator, discovery: discovery)
        try DeviceState.emit(output, text: output.textLines)
    }
}

extension Displays {
    /// A physical device's screen in use. Its display report names the active display's geometry and
    /// orientation; AXe reads no other display from it, so an iPhone Duo's unlit screen is not listed,
    /// and a device has no hinge reading. The id and uuid are the ones an agent capture's context
    /// carries for this screen.
    @MainActor
    private func runOnDevice(_ device: CoreDevice) async throws {
        let display = try await PhysicalDeviceInput.withSession(for: device) { input in try await input.display() }
        let context = try PhysicalAgentTree.context(udid: simulatorUDID, display: display)
        let role = display.hidTarget == 0 ? "main" : (display.isSecondaryBuiltIn ? "inner" : "outer")
        let screen = ScreenStateOutput(id: context.screenID, uuid: context.screenUUID, role: role,
            width: context.logicalWidth, height: context.logicalHeight, scale: Int(context.scale.rounded()),
            rotation: context.rotationDegrees,
            orientation: context.logicalWidth > context.logicalHeight ? "landscape" : "portrait", state: .on)
        let name = (try? await AutomationTarget.physicalDeviceRecord(udid: simulatorUDID))?.name ?? "Physical device"
        let output = DisplaysOutput(udid: simulatorUDID, name: name, hinge: nil, activeScreen: screen, otherScreens: [])
        if verbose {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try CLIOutput.writeJSONText(String(decoding: try encoder.encode(output), as: UTF8.self))
            return
        }
        try DeviceState.emit(output, text: output.textLines)
    }
}

/// The complete measured catalogue printed by `displays --verbose`.
struct DisplayDiscoveryOutput: Encodable {
    let snapshot: ActivePanelSnapshot
    let bootIdentity: String
    let startedUptime: Double
    let finishedUptime: Double

    private enum CodingKeys: String, CodingKey { case bootIdentity, readInterval }
    private struct ReadInterval: Encodable {
        let startedUptime: Double
        let finishedUptime: Double
    }

    func encode(to encoder: Encoder) throws {
        try snapshot.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(bootIdentity, forKey: .bootIdentity)
        try values.encode(ReadInterval(startedUptime: startedUptime, finishedUptime: finishedUptime),
            forKey: .readInterval)
    }
}

/// A fold or unfold changes the display configuration for a while: on iOS 27.3 the catalogue
/// reads as changing for about a second. Observation commands wait for the change to finish
/// instead of failing, and never report a catalogue read across the change.
enum DisplayTransition {
    /// The default display coherence budget, shared with `hinge set --readiness-timeout`.
    static let settleBudgetSeconds: Double = 8
    /// The pause between reads, matching the hinge rotation observation interval.
    static let rereadIntervalNanoseconds: UInt64 = 100_000_000

    static func settledDiscovery(for simulator: FBSimulator) async throws -> ActivePanelDiscoveryResult {
        let deadline = ProcessInfo.processInfo.systemUptime + settleBudgetSeconds
        while true {
            do {
                return try await ActivePanelReader.discoverWithMetadata(for: simulator)
            } catch FBSimulatorContextError.changedDuringRead
                where ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: rereadIntervalNanoseconds)
            }
        }
    }
}
