import ArgumentParser
import FBControlCore

/// The input service AXe's commands start for a simulator or a physical device: one long-lived
/// process per target, which the UDID chooses. An internal entry point, not a public command.
struct HIDBrokerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "hid-broker",
        shouldDisplay: false
    )

    @Option(name: .customLong("udid"))
    var udid: String

    @MainActor
    func run() async throws {
        if AutomationTarget.isPhysicalInputUDID(udid) {
            // Listens before resolving the device, so a missing device reaches the client as `targetNotFound`.
            try await PhysicalDeviceBrokerServer.serve(udid: udid, backend: PhysicalDeviceBrokerOwner(udid: udid))
            return
        }
        let logger = AxeLogger()
        try await setup(logger: logger)
        try await performGlobalSetup(logger: logger)
        try await SelectedHIDBroker.serve(simulatorUDID: udid, logger: logger)
    }
}
