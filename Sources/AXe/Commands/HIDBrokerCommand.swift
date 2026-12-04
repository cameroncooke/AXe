import ArgumentParser
import FBControlCore

struct HIDBrokerCommand: AsyncParsableCommand {
    // This hidden command is the process entry point used by AXe's HID client. It is an internal
    // implementation detail rather than a supported public CLI command.
    static let configuration = CommandConfiguration(
        commandName: "hid-broker",
        shouldDisplay: false
    )

    @Option(name: .customLong("udid"))
    var simulatorUDID: String

    @Flag(name: .customLong("selected"))
    var selected = false

    func run() async throws {
        // The selected broker is AXe's only simulator input service; the raw touch broker is gone.
        guard selected else { throw ValidationError("hid-broker requires --selected.") }
        let logger = AxeLogger()
        try await setup(logger: logger)
        try await performGlobalSetup(logger: logger)
        try await SelectedHIDBroker.serve(simulatorUDID: simulatorUDID, logger: logger)
    }
}
