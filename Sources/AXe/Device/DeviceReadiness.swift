import Foundation

struct ReadinessCheck: Encodable {
    enum Status: String, Encodable {
        case ready, blocked, unchecked
    }

    let id: String
    let status: Status
    let message: String?

    init(_ id: String, observed: Bool?, fix: String) {
        self.id = id
        switch observed {
        case true?:
            status = .ready
            message = nil
        case false?:
            status = .blocked
            message = fix
        case nil:
            status = .unchecked
            message = fix
        }
    }
}

struct TargetReadiness: Encodable {
    let target: String
    let udid: String
    let name: String?
    let checks: [ReadinessCheck]
    var ready: Bool { checks.allSatisfy { $0.status == .ready } }

    private enum CodingKeys: String, CodingKey { case target, udid, name, checks, ready }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(target, forKey: .target)
        try values.encode(udid, forKey: .udid)
        try values.encodeIfPresent(name, forKey: .name)
        try values.encode(checks, forKey: .checks)
        try values.encode(ready, forKey: .ready)
    }

    var failure: CLIOutputFailure {
        let check = checks.first { $0.status == .blocked } ?? checks.first { $0.status == .unchecked }
        return CLIOutputFailure(code: check?.id ?? "targetNotReady",
            message: check?.message ?? "AXe could not verify target readiness.")
    }
}

struct DeviceInspection {
    let device: CoreDevice
    let report: TargetReadiness
    let directory: DeviceServiceDirectory?
    /// Why the lock state could not be read, when CoreDevice failed to give it.
    var lockStateFailure: String?

    static func inventoryChecks(for device: CoreDevice) -> [ReadinessCheck] {
        let connected = device.tunnelAddress != nil && device.tunnelConnected != false
        return [
            ReadinessCheck("notPaired", observed: device.paired,
                fix: "Pair the device in Xcode and confirm Trust on the device."),
            ReadinessCheck("developerModeDisabled", observed: device.developerModeEnabled,
                fix: "Enable Developer Mode in Settings on the device."),
            ReadinessCheck("deviceNotConnected", observed: connected,
                fix: "Connect the device by USB or reconnect it in Xcode."),
            ReadinessCheck("developerDiskImageUnavailable", observed: device.developerDiskImageMounted,
                fix: "Open the device in Xcode and wait for it to finish preparing the device.")
        ]
    }

    /// Checks `list-devices` can make from the inventory alone. The inventory list does not reconnect
    /// an idle tunnel; doctor and device commands do, so a paired device without one is unchecked.
    static func listChecks(for device: CoreDevice) -> [ReadinessCheck] {
        let inventory = inventoryChecks(for: device)
        let idle = device.paired == true
            && inventory.contains { $0.id == "deviceNotConnected" && $0.status == .blocked }
        return inventory.map { check in
            guard idle, check.id == "deviceNotConnected" || check.id == "developerDiskImageUnavailable" else { return check }
            return ReadinessCheck(check.id, observed: nil,
                fix: "CoreDevice has no active connection. Run axe doctor to connect and check.")
        } + [
            ReadinessCheck("deviceLocked", observed: nil, fix: "Run axe doctor to check the lock state."),
            ReadinessCheck("screenshotServiceUnavailable", observed: nil, fix: "Run axe doctor to check screenshot access."),
        ]
    }

    static func inspect(_ listedDevice: CoreDevice) async throws -> Self {
        let device = try await CoreDeviceInventory.details(for: listedDevice)
        var checks = inventoryChecks(for: device)
        let canConnect = checks.allSatisfy { $0.status == .ready }
        var unlocked: Bool?
        var lockStateFailure: String?
        var unlockFix = "Unlock the device and keep it awake."
        if canConnect {
            do {
                unlocked = try await CoreDeviceInventory.lockState(for: device).map { !$0 }
            } catch {
                try Task.checkCancellation()
                unlockFix = "AXe could not read the lock state. Unlock the device and run doctor again."
                lockStateFailure = error.localizedDescription
            }
        }
        checks.append(ReadinessCheck("deviceLocked", observed: unlocked, fix: unlockFix))

        var directory: DeviceServiceDirectory?
        var screenshotAvailable: Bool?
        var serviceFix = "Resolve the other device checks and run doctor again."
        if canConnect, unlocked == true {
            if let address = device.tunnelAddress, let udid = device.udid {
                do {
                    let connection = try await DeviceServiceDirectory.connect(tunnelAddress: address, expectedUDID: udid)
                    screenshotAvailable = connection.hasScreenshotService
                    if connection.hasScreenshotService {
                        directory = connection
                    } else {
                        connection.close()
                        serviceFix = "The device does not advertise the screenshot service. Check device preparation in Xcode."
                    }
                } catch {
                    try Task.checkCancellation()
                    screenshotAvailable = false
                    serviceFix = error.localizedDescription
                }
            } else {
                screenshotAvailable = false
                serviceFix = "CoreDevice did not report a tunnel address or hardware UDID. Reconnect the device in Xcode."
            }
        }
        checks.append(ReadinessCheck("screenshotServiceUnavailable", observed: screenshotAvailable, fix: serviceFix))

        return DeviceInspection(device: device,
            report: TargetReadiness(target: "device", udid: device.udid ?? device.identifier,
                                    name: device.name, checks: checks),
            directory: directory, lockStateFailure: lockStateFailure)
    }

    /// Doctor's report for a device: the checks of `inspect`, after one that CoreDevice on this Mac
    /// answers. CoreDeviceService can stop answering for a device it still lists as connected (every
    /// request fails or times out) until it is restarted; `restartService` does that when it is found so.
    static func doctorReport(for listed: CoreDevice, restartService: Bool,
                             restarted: Bool = false) async throws -> (report: TargetReadiness, restarted: Bool) {
        var restarted = restarted
        var (report, failure): (TargetReadiness?, String?)
        if restarted {
            (report, failure) = try await attemptAfterRestart(listed)
        } else {
            (report, failure) = try await serviceAttempt(listed)
            if restartService, failure != nil {
                CoreDeviceInventory.restartService()
                restarted = true
                (report, failure) = try await attemptAfterRestart(listed)
            }
        }
        let udid = listed.udid ?? listed.identifier
        let service = ReadinessCheck("deviceServiceUnresponsive", observed: failure == nil,
            fix: failure.map { serviceFix($0, udid: udid, restarted: restarted) } ?? "")
        return (TargetReadiness(target: "device", udid: report?.udid ?? udid, name: report?.name ?? listed.name,
                                checks: [service] + (report?.checks ?? [])), restarted)
    }

    /// The device takes a few seconds to connect again after a restart, so this tries for up to 30.
    private static func attemptAfterRestart(_ listed: CoreDevice) async throws -> (TargetReadiness?, String?) {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while true {
            try await Task.sleep(for: .seconds(2))
            do {
                guard let device = try await CoreDeviceInventory.list().first(where: { $0.identifier == listed.identifier }) else {
                    throw CLIOutputFailure(code: "targetNotFound", message: "CoreDevice no longer lists the device after its restart. Reconnect it.")
                }
                let attempt = try await serviceAttempt(device)
                if attempt.1 == nil || clock.now >= deadline { return attempt }
            } catch {
                try Task.checkCancellation()
                if clock.now >= deadline { throw error }
            }
        }
    }

    static func serviceFix(_ detail: String, udid: String, restarted: Bool) -> String {
        "CoreDevice on this Mac did not answer: \(detail) " + (restarted
            ? "It was restarted and still does not answer. Reconnect the device, or restart the Mac."
            : "Run axe doctor --udid \(udid) --restart-device-service to restart CoreDeviceService. Xcode and Device Hub reconnect by themselves; whatever another tool is doing with a device is cut off.")
    }

    /// One inspection, and CoreDevice's failure when it did not answer for a device it lists as connected.
    private static func serviceAttempt(_ listed: CoreDevice) async throws -> (TargetReadiness?, String?) {
        do {
            let inspection = try await inspect(listed)
            inspection.directory?.close()
            return (inspection.report, inspection.lockStateFailure)
        } catch {
            try Task.checkCancellation()
            guard inventoryChecks(for: listed).allSatisfy({ $0.status == .ready }) else { throw error }
            return (nil, error.localizedDescription)
        }
    }
}
