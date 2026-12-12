import ArgumentParser
import FBControlCore

struct ListDevices: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the physical iPhones and iPads that Xcode knows, with any readiness problems.")

    func run() async throws {
        let devices = try await CoreDeviceInventory.list()
            .map(DeviceSummary.init)
            .sorted { $0.udid < $1.udid }

        if CLIOutput.isFormatted {
            try CLIOutput.writeJSON(Inventory(devices: devices))
            return
        }
        if devices.isEmpty {
            CLIOutput.message("No physical iPhones or iPads found.")
        }
        for device in devices {
            let description = [device.name ?? "iOS Device", device.model, device.osVersion]
                .compactMap { $0 }.joined(separator: " · ")
            CLIOutput.message("\(device.udid)  \(description)")
            for check in device.checks where check.status != .ready {
                if let message = check.message {
                    CLIOutput.message("  \(check.id) (\(check.status.rawValue)): \(message)")
                }
            }
        }
    }

    struct Inventory: Encodable {
        let devices: [DeviceSummary]
    }

    struct DeviceSummary: Encodable {
        let udid: String
        let name: String?
        let model: String?
        let osVersion: String?
        let transport: String?
        let checks: [ReadinessCheck]

        init(_ device: CoreDevice) {
            udid = device.udid ?? device.identifier
            name = device.name
            model = device.model
            osVersion = device.osVersion
            transport = device.transport
            checks = DeviceInspection.listChecks(for: device)
        }
    }
}

struct DevicePort: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "device-port",
        abstract: "Save a physical device's service directory port when AXe cannot find it.",
        discussion: """
        AXe reads the port with nettop. Some Macs hide network connections from AXe; then the device error prints a line to paste in Terminal, where netstat lists them, and that line runs this command. AXe checks the port with the device before saving it, and uses it until the device's tunnel is recreated. Without --port, prints that line.

        Example:
          axe device-port --udid <UDID>
        """)

    @Option(help: "Hardware UDID of the physical device.")
    var udid: String

    @Option(help: "The service directory port. Omit it to print the command that finds it.")
    var port: String?

    func run() async throws {
        guard let listed = try await AutomationTarget.physicalDeviceRecord(udid: udid) else {
            throw CLIOutputFailure(code: "invalidArguments",
                message: "device-port takes a physical device's hardware UDID. Run axe list-devices.")
        }
        let device = try await CoreDeviceInventory.details(for: listed)
        guard let address = device.tunnelAddress, let hardwareUDID = device.udid else {
            throw CLIOutputFailure(code: "deviceNotConnected",
                message: "CoreDevice reported no tunnel for the device. Connect it by USB or reconnect it in Xcode.")
        }
        let tunnel = try DeviceTunnelAddress(address)

        guard let port else {
            let command = tunnel.savePortCommand(udid: hardwareUDID)
            if CLIOutput.isFormatted {
                try CLIOutput.writeJSON(["udid": hardwareUDID, "tunnel": address, "command": command])
            } else {
                CLIOutput.message("Run this in Terminal to save the port:\n  \(command)")
            }
            return
        }
        let value = try Self.parsePort(port, tunnel: address)
        do {
            try await DeviceServiceDirectory.savePort(value, tunnelAddress: address, expectedUDID: hardwareUDID)
        } catch let error as DeviceServiceError {
            if case .targetMismatch = error { throw error }
            throw CLIOutputFailure(code: "invalidArguments",
                message: "Port \(value) is not the device's service directory on \(address) (\(error.localizedDescription)) Nothing was saved. Run axe device-port --udid \(hardwareUDID) for the line that finds it.")
        }
        if CLIOutput.isFormatted {
            try CLIOutput.writeJSON(Saved(udid: hardwareUDID, tunnel: address, port: value))
        } else {
            CLIOutput.message("Saved port \(value) for \(hardwareUDID) on \(address).")
        }
    }

    static func parsePort(_ text: String, tunnel: String) throws -> UInt16 {
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else {
            throw CLIOutputFailure(code: "invalidArguments", message: lines.isEmpty
                ? "netstat listed no remoted connection to \(tunnel). Check the device connection in Xcode and run the line again."
                : "netstat listed more than one remoted connection to \(tunnel). Reconnect the device in Xcode and run the line again.")
        }
        guard let port = UInt16(lines[0].trimmingCharacters(in: .whitespaces)), port != 0 else {
            throw CLIOutputFailure(code: "invalidArguments",
                message: "--port must be a port number from 1 to 65535, not \"\(lines[0])\".")
        }
        return port
    }

    struct Saved: Encodable {
        let udid: String
        let tunnel: String
        let port: UInt16
    }
}

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check whether a simulator or physical device is ready for AXe.",
        discussion: """
        A physical device must be paired, in Developer Mode, connected, unlocked, with its developer disk image and screenshot service available, and CoreDevice on this Mac must answer for it; a simulator must be booted and answering, and the Mac's simulator service must list it. A failed check exits nonzero.

        CoreDeviceService can stop answering for a device it still lists as connected. --restart-device-service restarts it when doctor finds it so, and checks again. Xcode and Device Hub reconnect by themselves; whatever another tool is doing with a device is cut off.

        Examples:
          axe doctor --udid <UDID>
          axe doctor --udid <UDID> --restart-device-service

        A booted simulator can stop answering, and so can CoreSimulatorService. Restart the simulator first. --restart-simulator-service restarts the service when doctor finds either stuck: EVERY simulator on this Mac shuts down, whoever is using it, so it is never a flag to pass as a habit. Boot the simulator again afterwards.
        """)

    @Option(help: "UDID of the simulator or physical device.")
    var udid: String

    @Flag(help: "Restart CoreDeviceService on this Mac when it does not answer for a connected device, then check again.")
    var restartDeviceService = false

    @Flag(help: "Restart CoreSimulatorService when it, or a booted simulator, does not answer. Shuts down every simulator on this Mac.")
    var restartSimulatorService = false

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions

    /// A simulator's checks: the service lists it, it is booted, and it starts a process when asked.
    /// `serviceFailure` is why simctl could not list, when it could not.
    static func simulatorChecks(udid: String, state: String, serviceFailure: String?, answers: Bool?, restarted: Bool) -> [ReadinessCheck] {
        let restart = restarted
            ? "It was restarted and still does not answer. Restart the Mac."
            : "Run axe doctor --udid \(udid) --restart-simulator-service to restart CoreSimulatorService. That shuts down every simulator on this Mac, whoever is using it."
        return [
            ReadinessCheck("simulatorServiceUnresponsive", observed: serviceFailure == nil,
                fix: "CoreSimulator on this Mac did not answer: \(serviceFailure ?? "") \(restart)"),
            ReadinessCheck("simulatorNotBooted", observed: serviceFailure == nil ? state == "Booted" : nil,
                fix: serviceFailure == nil ? "Simulator state: \(state). Boot the simulator and run doctor again."
                                           : "Resolve the simulator service check and run doctor again."),
            ReadinessCheck("simulatorNotAnswering", observed: answers,
                fix: answers == nil ? "Boot the simulator and run doctor again."
                    : "It is booted but did not start a process within 8 seconds. On a busy Mac it may only be slow. Otherwise restart it: xcrun simctl shutdown \(udid), then xcrun simctl boot \(udid). If it still does not answer: \(restart)"),
        ]
    }

    /// Doctor's report for a simulator, restarting the simulator service when asked and it is stuck.
    private func simulatorReport(udid: String, name: String?) async throws -> (TargetReadiness, restarted: Bool) {
        func observe() async -> (state: String, serviceFailure: String?, answers: Bool?) {
            do {
                let state = try await MirrorSimulatorControl.state(of: udid, timeout: 10) ?? "unknown"
                return (state, nil, state == "Booted" ? await MirrorSimulatorControl.answers(udid: udid) : nil)
            } catch {
                return ("unknown", String(describing: error), nil)
            }
        }
        var seen = await observe()
        var restarted = false
        if restartSimulatorService, seen.serviceFailure != nil || seen.answers == false {
            try await MirrorSimulatorControl.restartService()
            restarted = true
            seen = await observe()
        }
        return (TargetReadiness(target: "simulator", udid: udid, name: name,
            checks: Self.simulatorChecks(udid: udid, state: seen.state, serviceFailure: seen.serviceFailure,
                                         answers: seen.answers, restarted: restarted)), restarted)
    }

    @MainActor
    func run() async throws {
        let report: TargetReadiness
        var restarted = false
        var restartedSimulators = false
        // A simulator's UDID is a UUID. Its service is asked first, by simctl with a time limit: with
        // the service stuck, finding the simulator in this process may never return.
        if UUID(uuidString: udid.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            do {
                _ = try await MirrorSimulatorControl.simctl(["list", "devices", "--json"], timeout: 10)
            } catch {
                try Task.checkCancellation()
                guard restartSimulatorService else {
                    let stuck = TargetReadiness(target: "simulator", udid: udid, name: nil,
                        checks: Self.simulatorChecks(udid: udid, state: "unknown", serviceFailure: String(describing: error),
                                                     answers: nil, restarted: false))
                    if CLIOutput.isFormatted { try CLIOutput.writeJSON(stuck) }
                    throw stuck.failure
                }
                try await MirrorSimulatorControl.restartService()
                restartedSimulators = true
            }
        }
        let target: AutomationTarget
        do {
            target = try await AutomationTarget.resolve(udid: udid)
        } catch let error as CLIError where error.code == .commandFailed || error.code == .timeout {
            // No simulator has this UDID and CoreDevice could not list its devices.
            guard restartDeviceService else {
                throw CLIOutputFailure(code: "deviceServiceUnresponsive",
                    message: DeviceInspection.serviceFix(error.errorDescription, udid: udid, restarted: false))
            }
            CoreDeviceInventory.restartService()
            restarted = true
            try await Task.sleep(for: .seconds(2))
            target = try await AutomationTarget.resolve(udid: udid)
        }
        switch target {
        case let .simulator(simulator):
            let seen = try await simulatorReport(udid: simulator.udid, name: simulator.name)
            report = seen.0
            restartedSimulators = restartedSimulators || seen.restarted
        case let .device(device):
            (report, restarted) = try await DeviceInspection.doctorReport(for: device, restartService: restartDeviceService,
                                                                             restarted: restarted)
        }

        if CLIOutput.isFormatted {
            try CLIOutput.writeJSON(report)
            guard report.ready else { throw report.failure }
            return
        }
        if restarted { CLIOutput.message("Restarted CoreDeviceService.") }
        if restartedSimulators { CLIOutput.message("Restarted CoreSimulatorService. Every simulator on this Mac was shut down.") }
        CLIOutput.message("\(report.name ?? report.target) (\(report.udid)): \(report.ready ? "ready" : "not ready")")
        for check in report.checks {
            let message = check.message.map { " — " + $0 } ?? ""
            CLIOutput.message("  \(Self.labels[check.id] ?? check.id): \(check.status.rawValue)\(message)")
        }
        // The report above already names each failed check and its fix.
        guard report.ready else {
            throw CLIOutputFailure(code: report.failure.code, message: "\(report.name ?? report.target) is not ready.")
        }
    }

    /// Text labels for the check IDs, which name the failure and double as JSON error codes.
    private static let labels = [
        "simulatorNotBooted": "Booted", "simulatorServiceUnresponsive": "Mac simulator service",
        "simulatorNotAnswering": "Answering", "deviceServiceUnresponsive": "Mac device service", "notPaired": "Paired", "developerModeDisabled": "Developer Mode",
        "deviceNotConnected": "Connected", "developerDiskImageUnavailable": "Disk image",
        "deviceLocked": "Unlocked", "screenshotServiceUnavailable": "Screenshot service",
    ]
}
