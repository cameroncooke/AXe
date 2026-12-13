import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

// Fixtures follow the field shapes of CoreDevice 689.2 `devicectl` JSON (jsonVersion 6) and the
// RemoteXPC and display-info replies recorded from an iPhone 16 Pro Max and an iPad Pro 11-inch
// (3rd generation) on iOS 27.2. Identifiers, names and addresses are invented.

// MARK: - CoreDevice JSON

@Suite("CoreDevice inventory JSON")
struct CoreDeviceInventoryJSONTests {
    /// Current shape: `properties` plus the deprecated `connectionProperties`/`deviceProperties` copies.
    static let currentList = #"""
    {
      "info": {"jsonVersion": 6, "outcome": "success", "version": "689.2"},
      "result": {"devices": [
        {
          "identifier": "11111111-1111-4111-8111-111111111111",
          "visibilityClass": "default",
          "properties": {
            "hardware": {"udid": "00000001-0000000000000001", "marketingName": "iPhone 16 Pro Max",
                         "productType": "iPhone17,2", "productFamily": "iPhone", "fidelity": "physical"},
            "connection": {"pairingState": "paired", "state": "connected", "transportType": "wired",
                           "tunnelIPAddressString": "fd00:1::1"},
            "software": {"osVersionNumber": {"stringValue": "27.2"}},
            "state": {"name": "Test iPhone", "developerModeStatus": {"enabled": {"mode": 1}},
                      "areDeveloperDiskImageServicesAvailable": true}
          },
          "hardwareProperties": {"udid": "00000001-0000000000000001", "reality": "physical", "deviceType": "iPhone"},
          "connectionProperties": {"pairingState": "paired", "tunnelState": "connected",
                                   "tunnelIPAddress": "fd00:1::1", "transportType": "wired"},
          "deviceProperties": {"name": "Test iPhone", "osVersionNumber": "27.2",
                               "developerModeStatus": "enabled", "ddiServicesAvailable": true}
        },
        {
          "identifier": "22222222-2222-4222-8222-222222222222",
          "visibilityClass": "default",
          "properties": {
            "hardware": {"udid": "00000002-0000000000000002", "marketingName": "iPad Pro (11-inch) (3rd generation)",
                         "productType": "iPad13,4", "productFamily": "iPad", "fidelity": "physical"},
            "connection": {"pairingState": "paired", "state": "disconnected", "transportType": "localNetwork"},
            "state": {"name": "Idle iPad", "developerModeStatus": {"enabled": {"mode": 1}}}
          }
        },
        {
          "identifier": "33333333-3333-4333-8333-333333333333",
          "properties": {
            "hardware": {"udid": "00000003-0000000000000003", "productType": "iPhone18,1", "fidelity": "physical"},
            "connection": {"pairingState": "unpaired", "state": "disconnected", "transportType": "wired"},
            "state": {"name": "Unpaired iPhone"}
          }
        },
        {
          "identifier": "44444444-4444-4444-8444-444444444444",
          "properties": {
            "hardware": {"udid": "00000004-0000000000000004", "productType": "iPad16,2", "productFamily": "iPad",
                         "fidelity": "physical"},
            "connection": {"pairingState": "paired", "state": "connected", "transportType": "wired",
                           "tunnelIPAddressString": "fd00:4::1"},
            "state": {"name": "Locked-down iPad", "developerModeStatus": {"disabled": {}},
                      "areDeveloperDiskImageServicesAvailable": false}
          }
        },
        {
          "identifier": "55555555-5555-4555-8555-555555555555",
          "visibilityClass": "simulators",
          "properties": {"hardware": {"productType": "iPhone19,2", "productFamily": "iPhone", "fidelity": "simulated"},
                         "connection": {"transportType": "sameMachine", "pairingState": "paired"}},
          "connectionProperties": {"transportType": "sameMachine"}
        }
      ]}
    }
    """#

    /// Older shape: only `connectionProperties`, `deviceProperties` and `hardwareProperties`.
    static let legacyList = #"""
    {
      "info": {"version": "600.1"},
      "result": {"devices": [{
        "identifier": "66666666-6666-4666-8666-666666666666",
        "hardwareProperties": {"udid": "00000006-0000000000000006", "marketingName": "iPhone 15",
                               "productType": "iPhone15,4", "deviceType": "iPhone", "reality": "physical"},
        "connectionProperties": {"pairingState": "paired", "tunnelState": "connected",
                                 "tunnelIPAddress": "fd00:6::1", "transportType": "localNetwork"},
        "deviceProperties": {"name": "Legacy iPhone", "osVersionNumber": "26.5",
                             "developerModeStatus": "enabled", "ddiServicesAvailable": true}
      }]}
    }
    """#

    static let details = #"""
    {
      "info": {"version": "689.2"},
      "result": {
        "identifier": "11111111-1111-4111-8111-111111111111",
        "properties": {
          "hardware": {"udid": "00000001-0000000000000001", "productType": "iPhone17,2", "fidelity": "physical"},
          "connection": {"pairingState": "paired", "state": "connected", "transportType": "localNetwork",
                         "tunnelIPAddressString": "fd00:1::1"},
          "state": {"name": "Test iPhone", "developerModeStatus": {"enabled": {"mode": 1}},
                    "areDeveloperDiskImageServicesAvailable": true}
        }
      }
    }
    """#

    static let failure = #"""
    {"info": {"version": "689.2", "outcome": "failed"}, "result": null,
     "error": {"userInfo": {"NSLocalizedDescription": {"string": "The device is not connected."}}}}
    """#

    private func devices(_ json: String) throws -> [CoreDevice] {
        try CoreDeviceInventory.devices(fromListJSON: Data(json.utf8))
    }

    private func status(_ id: String, in checks: [ReadinessCheck]) -> ReadinessCheck.Status? {
        checks.first { $0.id == id }?.status
    }

    @Test("Current shape decodes physical devices and drops simulators")
    func currentShape() throws {
        let list = try devices(Self.currentList)
        #expect(list.map(\.identifier) == [
            "11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222",
            "33333333-3333-4333-8333-333333333333", "44444444-4444-4444-8444-444444444444",
        ])
        let phone = try #require(list.first)
        #expect(phone.udid == "00000001-0000000000000001")
        #expect(phone.name == "Test iPhone")
        #expect(phone.model == "iPhone 16 Pro Max")
        #expect(phone.osVersion == "27.2")
        #expect(phone.tunnelAddress == "fd00:1::1")
        #expect(phone.tunnelConnected == true)
        #expect(phone.transport == "wired")
        #expect(phone.paired == true)
        #expect(phone.developerModeEnabled == true)
        #expect(phone.developerDiskImageMounted == true)
        #expect(phone.coreDeviceVersion == "689.2")
        #expect(phone.matches("00000001-0000000000000001"))
        #expect(phone.matches("11111111-1111-4111-8111-111111111111".lowercased()))
    }

    @Test("Older shape decodes from the deprecated fields alone")
    func legacyShape() throws {
        let device = try #require(try devices(Self.legacyList).first)
        #expect(device.udid == "00000006-0000000000000006")
        #expect(device.name == "Legacy iPhone")
        #expect(device.osVersion == "26.5")
        #expect(device.tunnelAddress == "fd00:6::1")
        #expect(device.tunnelConnected == true)
        #expect(device.paired == true)
        #expect(device.developerModeEnabled == true)
        #expect(device.developerDiskImageMounted == true)
        #expect(device.coreDeviceVersion == "600.1")
        #expect(DeviceInspection.inventoryChecks(for: device).allSatisfy { $0.status == .ready })
    }

    @Test("Details decode the same device record")
    func details() throws {
        let device = try CoreDeviceInventory.device(fromDetailsJSON: Data(Self.details.utf8))
        #expect(device.identifier == "11111111-1111-4111-8111-111111111111")
        #expect(device.tunnelConnected == true)
        #expect(device.developerDiskImageMounted == true)
    }

    @Test("A failed devicectl envelope reports its description")
    func failureEnvelope() {
        do {
            _ = try devices(Self.failure)
            Issue.record("Expected a failure")
        } catch let error as CLIError {
            #expect(error.errorDescription == "devicectl list devices: The device is not connected.")
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test("Unrecognized JSON is rejected")
    func malformed() {
        #expect(throws: (any Error).self) { try devices("{\"result\": {\"devices\": 3}}") }
    }

    @Test("Readiness checks name each blocker")
    func readiness() throws {
        let list = try devices(Self.currentList)
        let ready = DeviceInspection.inventoryChecks(for: list[0])
        #expect(ready.allSatisfy { $0.status == .ready })

        let unpaired = DeviceInspection.inventoryChecks(for: list[2])
        #expect(status("notPaired", in: unpaired) == .blocked)
        #expect(status("deviceNotConnected", in: unpaired) == .blocked)

        let developerMode = DeviceInspection.inventoryChecks(for: list[3])
        #expect(status("developerModeDisabled", in: developerMode) == .blocked)
        #expect(status("developerDiskImageUnavailable", in: developerMode) == .blocked)
        #expect(status("deviceNotConnected", in: developerMode) == .ready)
    }

    @Test("list-devices reports an idle paired tunnel as unchecked, not blocked")
    func idleTunnel() throws {
        let list = try devices(Self.currentList)
        let idle = DeviceInspection.listChecks(for: list[1])
        #expect(status("deviceNotConnected", in: idle) == .unchecked)
        #expect(status("developerDiskImageUnavailable", in: idle) == .unchecked)
        #expect(idle.first { $0.id == "deviceNotConnected" }?.message?.contains("axe doctor") == true)

        // An unpaired device stays blocked: doctor cannot reconnect it.
        let unpaired = DeviceInspection.listChecks(for: list[2])
        #expect(status("deviceNotConnected", in: unpaired) == .blocked)
        #expect(status("deviceLocked", in: unpaired) == .unchecked)
    }
}

@Suite("Doctor's simulator checks")
struct DoctorSimulatorCheckTests {
    private func statuses(_ checks: [ReadinessCheck]) -> [String: ReadinessCheck.Status] {
        Dictionary(uniqueKeysWithValues: checks.map { ($0.id, $0.status) })
    }

    @Test("A frozen simulator is told apart from a stuck service, and each says what a restart costs")
    func checks() {
        let healthy = Doctor.simulatorChecks(udid: "U", state: "Booted", serviceFailure: nil, answers: true, restarted: false)
        #expect(healthy.allSatisfy { $0.status == .ready })

        let frozen = Doctor.simulatorChecks(udid: "U", state: "Booted", serviceFailure: nil, answers: false, restarted: false)
        #expect(statuses(frozen) == ["simulatorServiceUnresponsive": .ready, "simulatorNotBooted": .ready, "simulatorNotAnswering": .blocked])
        let advice = frozen[2].message ?? ""
        // Restarting the one simulator comes first; the service restart says it takes every simulator down.
        #expect(advice.contains("simctl shutdown U") && advice.contains("--restart-simulator-service") && advice.contains("every simulator"))

        let off = Doctor.simulatorChecks(udid: "U", state: "Shutdown", serviceFailure: nil, answers: nil, restarted: false)
        #expect(statuses(off) == ["simulatorServiceUnresponsive": .ready, "simulatorNotBooted": .blocked, "simulatorNotAnswering": .unchecked])

        let stuck = Doctor.simulatorChecks(udid: "U", state: "unknown", serviceFailure: "simctl list did not finish.", answers: nil, restarted: false)
        #expect(statuses(stuck) == ["simulatorServiceUnresponsive": .blocked, "simulatorNotBooted": .unchecked, "simulatorNotAnswering": .unchecked])
        #expect(stuck[0].message?.contains("simctl list did not finish.") == true && stuck[0].message?.contains("--restart-simulator-service") == true)

        // After a restart that did not help, the flag is not offered again.
        let still = Doctor.simulatorChecks(udid: "U", state: "unknown", serviceFailure: "x", answers: nil, restarted: true)
        #expect(still[0].message?.contains("--restart-simulator-service") == false && still[0].message?.contains("Restart the Mac") == true)
    }
}

// MARK: - RemoteXPC wire

@Suite("RemoteXPC wire codec")
struct RemoteXPCWireTests {
    @Test("An empty dictionary message has the documented bytes")
    func emptyDictionary() throws {
        let bytes = try RemoteXPCMessage(flags: 0x1, messageID: 0, body: .dictionary([:])).encode()
        let expected: [UInt8] = [
            0x92, 0x0B, 0xB0, 0x29,                         // wrapper magic
            0x01, 0x00, 0x00, 0x00,                         // flags
            0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // body length 20
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // message ID
            0x42, 0x37, 0x13, 0x42, 0x05, 0x00, 0x00, 0x00, // payload magic and version
            0x00, 0xF0, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // empty dictionary
        ]
        #expect(Array(bytes) == expected)
    }

    @Test("A message without a body has only the header")
    func noBody() throws {
        let bytes = try RemoteXPCMessage(flags: 0x201, messageID: 0, body: nil).encode()
        #expect(bytes.count == 24)
        let decoded = try #require(try RemoteXPCMessage.decodePrefix(bytes))
        #expect(decoded.message.body == nil)
        #expect(decoded.message.flags == 0x201)
    }

    @Test("Strings include the terminator and pad to four bytes")
    func stringPadding() throws {
        let bytes = try RemoteXPCMessage(flags: 0x1, messageID: 1, body: .string("ab")).encode()
        let object = Array(bytes.suffix(from: 32))
        #expect(object == [0x00, 0x90, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x61, 0x62, 0x00, 0x00])
    }

    @Test("Every value type round-trips")
    func roundTrip() throws {
        let body: RemoteXPCValue = .dictionary([
            "null": .null, "bool": .bool(true), "int": .int64(-42), "uint": .uint64(UInt64.max),
            "double": .double(1.5), "date": .date(815_933_640_000_000_000), "data": .data(Data([1, 2, 3])),
            "string": .string("CoreDevice.featureIdentifier"),
            "uuid": .uuid(UUID(uuidString: "11111111-1111-4111-8111-111111111111")!),
            "array": .array([.uint64(1), .string("x"), .dictionary([:])]),
            "nested": .dictionary(["currentMode": .dictionary(["size": .array([.double(2778), .double(1940)])])]),
        ])
        let message = RemoteXPCMessage(flags: 0x10101, messageID: 7, body: body)
        let bytes = try message.encode()
        let decoded = try #require(try RemoteXPCMessage.decodePrefix(bytes))
        #expect(decoded.message == message)
        #expect(decoded.bytesConsumed == bytes.count)
    }

    @Test("A partial frame waits and two frames decode one at a time")
    func framing() throws {
        let first = try RemoteXPCMessage(flags: 0x20101, messageID: 1, body: .string("one")).encode()
        let second = try RemoteXPCMessage(flags: 0x20101, messageID: 2, body: .string("two")).encode()
        #expect(try RemoteXPCMessage.decodePrefix(first.prefix(first.count - 1)) == nil)
        let joined = first + second
        let decoded = try #require(try RemoteXPCMessage.decodePrefix(joined))
        #expect(decoded.message.messageID == 1)
        #expect(decoded.bytesConsumed == first.count)
        let next = try #require(try RemoteXPCMessage.decodePrefix(joined.suffix(from: decoded.bytesConsumed)))
        #expect(next.message.messageID == 2)
    }

    @Test("A wrong wrapper magic is rejected")
    func badMagic() throws {
        var bytes = try RemoteXPCMessage(flags: 0x1, messageID: 0, body: .dictionary([:])).encode()
        bytes[bytes.startIndex] = 0x00
        #expect(throws: (any Error).self) { try RemoteXPCMessage.decodePrefix(bytes) }
    }
}

// MARK: - Display orientation

@Suite("Physical display orientation")
struct PhysicalDeviceDisplayTests {
    private static func response(native: String, current: String, mode: (Double, Double), scale: Double,
                                 sensor: String?) -> [String: RemoteXPCValue] {
        let primary: RemoteXPCValue = .dictionary([
            "primary": .bool(true), "external": .bool(false), "displayId": .uint64(1),
            "nativeOrientation": .string(native), "currentOrientation": .string(current),
            "currentMode": .dictionary([
                "size": .array([.double(mode.0), .double(mode.1)]), "preferredUIScale": .uint64(UInt64(scale)),
            ]),
        ])
        let wireless: RemoteXPCValue = .dictionary([
            "primary": .bool(false), "external": .bool(true), "displayId": .uint64(7),
            "nativeOrientation": .string("rot0"), "currentOrientation": .string("rot0"),
            "currentMode": .dictionary(["size": .array([.double(0), .double(0)]), "preferredUIScale": .uint64(1)]),
        ])
        var output: [String: RemoteXPCValue] = ["current": .bool(true), "displays": .array([primary, wireless])]
        if let sensor {
            output["orientation"] = .dictionary([
                "currentDeviceOrientation": .string(sensor), "currentDeviceNonFlatOrientation": .string(sensor),
                "currentDeviceOrientationLocked": .bool(false),
            ])
        }
        return ["CoreDevice.output": .dictionary(output)]
    }

    private static func iPad(_ current: String, _ sensor: String) throws -> PhysicalDeviceDisplay {
        try PhysicalDeviceDisplay(response: response(native: "rot270", current: current,
            mode: (2778, 1940), scale: 2, sensor: sensor))
    }

    private static func iPhone(_ current: String, _ sensor: String) throws -> PhysicalDeviceDisplay {
        try PhysicalDeviceDisplay(response: response(native: "rot0", current: current,
            mode: (1320, 2868), scale: 3, sensor: sensor))
    }

    private static func point(_ value: CGPoint) -> (Double, Double)? { (Double(value.x), Double(value.y)) }

    private static func failureCode(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch let failure as CLIOutputFailure { return failure.code } catch { return "other" }
    }

    /// Physical rotation of the iPad, Tap Test readback of raw taps at normalized (0.2, 0.3) and (0.7, 0.6).
    @Test("iPad measurements map back to the digitizer points", arguments: [
        ("rot90", "portrait", 970.0, 1389.0, [(194.0, 416.0), (679.0, 833.0)]),
        ("rot180", "landscapeRight", 1389.0, 970.0, [(972.0, 194.0), (555.0, 679.0)]),
        ("rot270", "portraitUpsideDown", 970.0, 1389.0, [(776.0, 972.0), (291.0, 555.0)]),
        ("rot0", "landscapeLeft", 1389.0, 970.0, [(416.0, 776.0), (833.0, 291.0)]),
    ])
    func iPadMeasurements(current: String, sensor: String, width: Double, height: Double,
                          taps: [(Double, Double)]) throws {
        let display = try Self.iPad(current, sensor)
        #expect(try display.width == width)
        #expect(try display.height == height)
        #expect(display.matches(deviceOrientation: sensor))
        for (tap, expected) in zip(taps, [(0.2, 0.3), (0.7, 0.6)]) {
            let normalized = try #require(Self.point(try display.normalized(CGPoint(x: tap.0, y: tap.1))))
            // The app reports whole points.
            #expect(abs(normalized.0 - expected.0) < 0.002)
            #expect(abs(normalized.1 - expected.1) < 0.002)
        }
    }

    @Test("iPhone portrait and landscape keep the rot0 mapping")
    func iPhone() throws {
        let portrait = try Self.iPhone("rot0", "portrait")
        #expect(try portrait.width == 440)
        #expect(try portrait.height == 956)
        let centre = try #require(Self.point(try portrait.normalized(CGPoint(x: 220, y: 478))))
        #expect(centre == (0.5, 0.5))

        let landscape = try Self.iPhone("rot90", "landscapeRight")
        #expect(try landscape.width == 956)
        #expect(landscape.matches(deviceOrientation: "landscapeRight"))
        #expect(try Self.iPhone("rot270", "landscapeLeft").matches(deviceOrientation: "landscapeLeft"))
    }

    @Test("A lagging iPad display refuses touches before any input")
    func iPadMismatch() throws {
        // Observed after a simulated rotation: interface and sensor at landscapeLeft, display still upside down.
        let stale = try Self.iPad("rot270", "landscapeLeft")
        #expect(!stale.matches(deviceOrientation: "landscapeLeft"))
        #expect(Self.failureCode { _ = try stale.normalized(CGPoint(x: 10, y: 10)) } == "displayOrientationMismatch")
        #expect(Self.failureCode { _ = try stale.width } == "displayOrientationMismatch")
        #expect(Self.failureCode { try stale.requireResolvedOrientation() } == "displayOrientationMismatch")
    }

    @Test("A screen-sized app frame settles a lagging iPad display, and nothing else does")
    func iPadSettlement() throws {
        // Observed on 3 December 2026: sensor landscapeLeft, app frame 1389 × 970, display upside down.
        let stale = try Self.iPad("rot270", "landscapeLeft")
        #expect(stale.needsSettling)
        let settled = try #require(stale.settled(byApplicationFrames: [CGSize(width: 1389, height: 970)]))
        #expect(!settled.needsSettling)
        #expect(settled == stale)
        #expect(try settled.width == 1389)
        #expect(try settled.interfaceDegrees == 270)
        #expect(settled.nativeFrameRotation == 0)
        #expect(Self.failureCode { _ = try settled.normalized(CGPoint(x: 10, y: 10)) } == nil)
        // A portrait app frame means the app kept the display's orientation.
        let kept = try #require(stale.settled(byApplicationFrames: [CGSize(width: 970, height: 1389)]))
        #expect(try kept.interfaceDegrees == 180)
        #expect(kept.nativeFrameRotation == 270)
        // A window, or no frame, says nothing.
        #expect(stale.settled(byApplicationFrames: [CGSize(width: 700, height: 900)]) == nil)
        #expect(stale.settled(byApplicationFrames: []) == nil)
        // Frames that disagree say nothing.
        #expect(stale.settled(byApplicationFrames: [CGSize(width: 1389, height: 970), CGSize(width: 970, height: 1389)]) == nil)
        // The two landscapes cannot be told apart by shape.
        let opposite = try Self.iPad("rot180", "landscapeLeft")
        #expect(opposite.needsSettling)
        #expect(opposite.settled(byApplicationFrames: [CGSize(width: 1389, height: 970)]) == nil)
        // Agreeing reports need nothing.
        #expect(try !Self.iPad("rot0", "landscapeLeft").needsSettling)
        #expect(try Self.iPad("rot0", "landscapeLeft").settled(byApplicationFrames: [CGSize(width: 1389, height: 970)]) == nil)
    }

    @Test("A turn the display report lags behind counts as made once the app's frame has turned, and not otherwise")
    func iPadRotationLag() throws {
        // Observed on 13 December 2026 after `rotate right`: the iPad reported landscapeLeft, its display
        // report stayed upside down, and the app's frame was 1389 × 970.
        let stale = try Self.iPad("rot270", "landscapeLeft")
        #expect(stale.lags(behind: "landscapeLeft"))
        #expect(!stale.interfaceMatches(deviceOrientation: "landscapeLeft"))
        let turned = try #require(stale.settled(byApplicationFrames: [CGSize(width: 1389, height: 970)]))
        #expect(turned.interfaceMatches(deviceOrientation: "landscapeLeft"))
        #expect(!turned.lags(behind: "landscapeLeft"))
        // An app that kept its portrait frame did not turn.
        let kept = try #require(stale.settled(byApplicationFrames: [CGSize(width: 970, height: 1389)]))
        #expect(!kept.interfaceMatches(deviceOrientation: "landscapeLeft"))
        // A display report that agrees with the device is no lag, and an iPhone's never is one.
        #expect(try !Self.iPad("rot0", "landscapeLeft").lags(behind: "landscapeLeft"))
        #expect(try Self.iPad("rot0", "landscapeLeft").interfaceMatches(deviceOrientation: "landscapeLeft"))
        #expect(try !Self.iPhone("rot90", "portraitUpsideDown").lags(behind: "portraitUpsideDown"))
    }

    @Test("An iPad reply without its orientation field refuses; a reported unknown does not")
    func iPadMissingOrientation() throws {
        let missing = try PhysicalDeviceDisplay(response: Self.response(native: "rot270", current: "rot0",
            mode: (2778, 1940), scale: 2, sensor: nil))
        #expect(Self.failureCode { _ = try missing.normalized(CGPoint(x: 10, y: 10)) } == "displayOrientationMismatch")
        let flat = try Self.iPad("rot0", "unknown")
        #expect(Self.failureCode { try flat.requireResolvedOrientation() } == nil)
        // An iPhone reply without the field is unaffected.
        let phone = try PhysicalDeviceDisplay(response: Self.response(native: "rot0", current: "rot0",
            mode: (1320, 2868), scale: 3, sensor: nil))
        #expect(Self.failureCode { try phone.requireResolvedOrientation() } == nil)
    }

    @Test("An iPhone that will not turn upside down is not treated as a mismatch")
    func iPhoneUpsideDown() throws {
        let display = try Self.iPhone("rot270", "portraitUpsideDown")
        #expect(Self.failureCode { try display.requireResolvedOrientation() } == nil)
        #expect(!display.matches(deviceOrientation: "portraitUpsideDown"))
        #expect(try display.width == 956)
    }

    @Test("A native rot90 panel swaps the mode axes")
    func nativeRot90() throws {
        let display = try PhysicalDeviceDisplay(response: Self.response(native: "rot90", current: "rot0",
            mode: (2778, 1940), scale: 2, sensor: "landscapeRight"))
        #expect(try display.width == 1389)
        #expect(try display.height == 970)
    }

    @Test("Points outside the display are refused")
    func outside() throws {
        let display = try Self.iPad("rot90", "portrait")
        #expect(Self.failureCode { _ = try display.normalized(CGPoint(x: 970, y: 10)) } == "pointOutsideDisplay")
    }

    @Test("Unknown orientations and missing displays are protocol errors")
    func invalid() {
        #expect(throws: (any Error).self) {
            try PhysicalDeviceDisplay(response: Self.response(native: "rot45", current: "rot0",
                mode: (1320, 2868), scale: 3, sensor: "portrait"))
        }
        #expect(throws: (any Error).self) { try PhysicalDeviceDisplay(response: [:]) }
    }

    /// An iPhone Duo reply, with the IDs and mode sizes a physical one reported on iOS 27.3: the outer
    /// display stays `primary` whichever display is `active`.
    private static func duo(outerActive: Bool?, innerActive: Bool?, innerCurrent: String = "rot0") -> [String: RemoteXPCValue] {
        func row(id: UInt64, unique: String, primary: Bool, active: Bool?, current: String,
                 mode: (Double, Double)) -> RemoteXPCValue {
            var fields: [String: RemoteXPCValue] = [
                "primary": .bool(primary), "external": .bool(false), "displayId": .uint64(id),
                "uniqueId": .string(unique), "nativeOrientation": .string("rot0"),
                "currentOrientation": .string(current),
                "currentMode": .dictionary([
                    "size": .array([.double(mode.0), .double(mode.1)]), "preferredUIScale": .uint64(3),
                ]),
            ]
            if let active { fields["active"] = .bool(active) }
            return .dictionary(fields)
        }
        let wireless: RemoteXPCValue = .dictionary([
            "primary": .bool(false), "external": .bool(true), "displayId": .uint64(4), "active": .bool(false),
            "nativeOrientation": .string("rot0"), "currentOrientation": .string("rot0"),
            "currentMode": .dictionary(["size": .array([.double(0), .double(0)]), "preferredUIScale": .uint64(1)]),
        ])
        return ["CoreDevice.output": .dictionary(["current": .bool(true), "displays": .array([
            row(id: 1, unique: "987-654-321", primary: true, active: outerActive, current: "rot0", mode: (1398, 2034)),
            wireless,
            row(id: 2, unique: "123-456-789", primary: false, active: innerActive, current: innerCurrent, mode: (2007, 2853)),
        ])])]
    }

    @Test("An open iPhone Duo uses its active inner display, not the primary outer one")
    func duoOpen() throws {
        let display = try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true))
        #expect(try display.width == 669)
        #expect(try display.height == 951)
        #expect(display.displayID == 2)
        #expect(display.hidTarget == 2)
        #expect(display.screenshotDisplayUniqueID == "123-456-789")
        let centre = try #require(Self.point(try display.normalized(CGPoint(x: 334.5, y: 475.5))))
        #expect(centre == (0.5, 0.5))

        let sideways = try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true,
                                                                    innerCurrent: "rot90"))
        #expect(try sideways.width == 951)
        #expect(try sideways.height == 669)
    }

    @Test("A closed iPhone Duo uses its outer display and still names it")
    func duoClosed() throws {
        let display = try PhysicalDeviceDisplay(response: Self.duo(outerActive: true, innerActive: false))
        #expect(try display.width == 466)
        #expect(try display.height == 678)
        #expect(display.hidTarget == 1)
        #expect(display.screenshotDisplayUniqueID == "987-654-321")
        #expect(display != (try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true))))
    }

    @Test("Only an iPhone Duo's screens turn from its pose; an iPhone's and an iPad's turn from the device orientation")
    func duoTurnsFromPose() throws {
        #expect(try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true)).turnsFromPose)
        #expect(try PhysicalDeviceDisplay(response: Self.duo(outerActive: true, innerActive: false)).turnsFromPose)
        #expect(try !Self.iPhone("rot0", "portrait").turnsFromPose)
        #expect(try !Self.iPad("rot0", "landscapeLeft").turnsFromPose)
    }

    @Test("A folding iPhone Duo with no single active display is refused as a screen change", arguments: [
        (true, true), (false, false), (nil, nil),
    ] as [(Bool?, Bool?)])
    func duoFolding(outer: Bool?, inner: Bool?) {
        #expect(Self.failureCode {
            _ = try PhysicalDeviceDisplay(response: Self.duo(outerActive: outer, innerActive: inner))
        } == "screenChanged")
    }

    @Test("Only an iPhone Duo's inner display is treated as able to show two apps")
    func secondaryBuiltIn() throws {
        #expect(try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true)).isSecondaryBuiltIn)
        #expect(try !PhysicalDeviceDisplay(response: Self.duo(outerActive: true, innerActive: false)).isSecondaryBuiltIn)
        #expect(try !Self.iPhone("rot0", "portrait").isSecondaryBuiltIn)
    }

    /// Measured on the open Duo in landscape: the hit test that found Settings in the right pane took the
    /// upright point (200, 300), and SpringBoard reported its divider at {{0.17, 470.33}, {669, 10}}.
    @Test("A landscape Duo converts between interface points and the display's upright points")
    func duoNativeCoordinates() throws {
        let display = try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true,
                                                                   innerCurrent: "rot90"))
        #expect(try display.nativePoint(CGPoint(x: 651, y: 200)) == CGPoint(x: 200, y: 300))
        let handle = try display.interfaceRect(fromNative: CGRect(x: 0, y: 470 + 1.0 / 3, width: 669, height: 10))
        #expect(abs(handle.minX - (470 + 2.0 / 3)) < 0.001)
        #expect(abs(handle.maxX - (480 + 2.0 / 3)) < 0.001)
        #expect(handle.minY == 0)
        #expect(handle.height == 669)
        // SpringBoard's card for Settings in the left pane, and the pane measured across the handle.
        let card = try display.interfaceRect(fromNative: CGRect(x: 0, y: 482, width: 669, height: 469))
        #expect(card == CGRect(x: 0, y: 0, width: 469, height: 669))
        let bounds = CGRect(x: 0, y: 0, width: 951, height: 669)
        let panes = FBAXSplitView.panes(handle: handle, card: card, bounds: bounds)
        #expect(panes.leading == card)
        // Settings' rows measured 482 points from the left edge when it was in the right pane.
        #expect(abs(panes.trailing.minX - 482) < 0.5)
        #expect(panes.trailing.maxX == 951)
        #expect(panes.trailing.minY == 0)
        #expect(panes.trailing.height == 669)
        // A card for the right pane: it is that pane exactly, and the left one keeps the same gap.
        let right = FBAXSplitView.panes(handle: handle, card: CGRect(x: 482, y: 0, width: 469, height: 669), bounds: bounds)
        #expect(right.trailing == CGRect(x: 482, y: 0, width: 469, height: 669))
        #expect(right.leading.minX == 0)
        #expect(abs(right.leading.maxX - 469) < 0.5)
        // No card, as with the home screen in one half: the gap measured on the device.
        let bare = FBAXSplitView.panes(handle: handle, card: nil, bounds: bounds)
        #expect(bare.leading.minX == 0)
        #expect(abs(bare.leading.maxX - 469) < 0.5)
        #expect(abs(bare.trailing.minX - 482) < 0.01)
        #expect(bare.trailing.maxX == 951)

        let upright = try PhysicalDeviceDisplay(response: Self.duo(outerActive: false, innerActive: true))
        #expect(try upright.nativePoint(CGPoint(x: 10, y: 20)) == CGPoint(x: 10, y: 20))
        #expect(try upright.interfaceRect(fromNative: CGRect(x: 1, y: 2, width: 3, height: 4)) == CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    @Test("The frontmost app's pane is where its own elements answer")
    func splitViewPaneOwner() {
        let app: Int32 = 73040, page: Int32 = 75398, widgets: Int32 = 70001, springBoard: Int32 = 61740
        let leading = CGRect(x: 0, y: 0, width: 469, height: 669), trailing = CGRect(x: 482, y: 0, width: 469, height: 669)
        // An app with a toolbar button of its own and a web page under it.
        let tree: [[String: Any]] = [["pid": app, "frame": ["x": 0, "y": 0, "width": 669, "height": 951], "children": [
            ["pid": app, "frame": ["x": 20, "y": 30, "width": 40, "height": 40], "children": [[String: Any]]()],
            ["pid": page, "frame": ["x": 30, "y": 200, "width": 300, "height": 100], "children": [[String: Any]]()],
        ] as [[String: Any]]]]
        func leadingPane(_ hit: (CGPoint) -> Int32?) -> Bool {
            FBAXSplitView.frontmostIsLeading(application: tree, panes: (leading, trailing), springBoard: springBoard, hit: hit)
        }
        // Measured on the device: the home screen left, with a widget in its middle, and the app right,
        // with the page in its middle.
        #expect(!leadingPane { point in
            if point.x < 469 { return point.y < 300 ? widgets : springBoard }
            return point.y < 100 ? app : page
        })
        // The app in the left pane and another in the right.
        #expect(leadingPane { point in point.x < 469 ? (point.y < 100 ? app : page) : 71209 })
        // No element answers anywhere and the home screen is on the left: the app has the right half.
        #expect(!leadingPane { point in point.x < 469 ? springBoard : 4242 })
        // Nothing to go on: the frontmost app is the left pane's.
        #expect(leadingPane { _ in 4242 })
        #expect(FBAXSplitView.elements(in: tree, within: leading, limit: 3).map(\.pid) == [app, page])
    }

    @Test("An app is looked up at its controls, not in the middle of the groups that hold them")
    func splitViewProbes() {
        let leading = CGRect(x: 0, y: 0, width: 469, height: 669), trailing = CGRect(x: 482, y: 0, width: 469, height: 669)
        func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> [String: Any] {
            ["x": x, "y": y, "width": width, "height": height]
        }
        // Measured on the simulator: three groups that fill the pane, then the controls. With the page
        // scrolled the middle of the pane was a gap between two controls, where nothing answered.
        let controls: [[String: Any]] = [
            ["pid": 10, "frame": frame(84, 38, 104, 21), "children": [[String: Any]]()],
            ["pid": 10, "frame": frame(108, 296, 337, 34), "children": [[String: Any]]()],
        ]
        let inner: [String: Any] = ["pid": 10, "frame": frame(0, 0, 469, 669), "children": controls]
        let middle: [String: Any] = ["pid": 10, "frame": frame(0, 0, 469, 669), "children": [inner]]
        let outer: [String: Any] = ["pid": 10, "frame": frame(0, 0, 469, 669), "children": [middle]]
        let app: [[String: Any]] = [["pid": 10, "AXLabel": "Playground", "frame": frame(0, 0, 669, 951), "children": [outer]]]
        let probes = FBAXSplitView.elements(in: app, within: leading, limit: 3)
        #expect(probes.map(\.frame.minY) == [38, 296, 0])
        let hit: (CGPoint) -> Int32? = { point in
            guard point.x < 469 else { return 20 }
            return controls.contains { ($0["frame"] as? [String: Double]).map {
                CGRect(x: $0["x"]!, y: $0["y"]!, width: $0["width"]!, height: $0["height"]!).contains(point) } == true } ? 10 : nil
        }
        let other: [[String: Any]] = [["pid": 20, "AXLabel": "Settings", "frame": frame(0, 0, 669, 951), "children": [
            ["pid": 20, "frame": frame(20, 100, 300, 50), "children": [[String: Any]]()]]]]
        let both = FBAXSplitView.arrange(frontmost: app, frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: hit, read: { $0 == 20 ? other : nil })
        #expect(both.compactMap { $0["AXLabel"] as? String } == ["Playground", "Settings"])
    }

    @Test("Split view lists the apps SpringBoard names, left first, and drops one that has left the screen")
    func splitViewArrange() {
        let leading = CGRect(x: 0, y: 0, width: 469, height: 669), trailing = CGRect(x: 482, y: 0, width: 469, height: 669)
        func app(_ pid: Int32, _ label: String) -> [[String: Any]] {
            [["pid": pid, "AXLabel": label, "frame": ["x": 0, "y": 0, "width": 669, "height": 951], "children": [
                ["pid": pid, "AXLabel": "\(label) row", "frame": ["x": 20, "y": 100, "width": 300, "height": 50], "children": [[String: Any]]()],
            ] as [[String: Any]]]]
        }
        func labels(_ apps: [[String: Any]]) -> [String] { apps.compactMap { $0["AXLabel"] as? String } }
        func rowX(_ apps: [[String: Any]], _ index: Int) -> Double? {
            (((apps[index]["children"] as? [[String: Any]])?.first?["frame"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue
        }
        // Settings left and Reminders right; the frontmost tree is Settings'.
        let both = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { $0.x < 469 ? 10 : 20 }, read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(both) == ["Settings", "Reminders"])
        #expect(rowX(both, 0) == 20 && rowX(both, 1) == 502)
        // The home screen left and Reminders right, but the frontmost tree is still Settings', which has
        // just left the screen, as the simulator reported for a second or two.
        let stale = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [20], springBoard: 1,
            panes: (leading, trailing), hit: { $0.x < 469 ? 1 : 20 }, read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(stale) == ["Reminders"])
        #expect(rowX(stale, 0) == 502)
        // The same, with SpringBoard's list still naming Settings as well: nothing of Settings answers.
        let listed = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { $0.x < 469 ? 1 : 20 }, read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(listed) == ["Reminders"])
        #expect(rowX(listed, 0) == 502)
        // Nothing can be placed, as under an alert that covers both halves: the tree is returned as it came.
        let covered = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { _ in 1 }, read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(covered) == ["Settings"] && rowX(covered, 0) == 20)
        // An app whose elements do not answer where they were moved to is left out.
        let wrong = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { $0.x < 469 ? 10 : 99 }, read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(wrong) == ["Settings"])
        // The frontmost app alone in the right half.
        let right = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10], springBoard: 1,
            panes: (leading, trailing), hit: { $0.x < 469 ? 1 : 10 }, read: { _ in nil })
        #expect(labels(right) == ["Settings"] && rowX(right, 0) == 502)
    }

    @Test("Two apps on screen are placed with one lookup each, and a wrong order still takes the long way")
    func splitViewArrangeLookups() {
        let leading = CGRect(x: 0, y: 0, width: 469, height: 669), trailing = CGRect(x: 482, y: 0, width: 469, height: 669)
        func app(_ pid: Int32, _ label: String) -> [[String: Any]] {
            [["pid": pid, "AXLabel": label, "frame": ["x": 0, "y": 0, "width": 669, "height": 951], "children": [
                ["pid": pid, "AXLabel": "\(label) row", "frame": ["x": 20, "y": 100, "width": 300, "height": 50], "children": [[String: Any]]()],
            ] as [[String: Any]]]]
        }
        func labels(_ apps: [[String: Any]]) -> [String] { apps.compactMap { $0["AXLabel"] as? String } }
        var lookups = 0
        let both = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { lookups += 1; return $0.x < 469 ? 10 : 20 },
            read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(both) == ["Settings", "Reminders"])
        #expect(lookups == 2)
        // SpringBoard lists the frontmost app first, but it is in the right half: the lookup in the left
        // half fails and the half is found as before.
        lookups = 0
        let swapped = FBAXSplitView.arrange(frontmost: app(10, "Settings"), frontmostPID: 10, onScreen: [10, 20], springBoard: 1,
            panes: (leading, trailing), hit: { lookups += 1; return $0.x < 469 ? 20 : 10 },
            read: { $0 == 20 ? app(20, "Reminders") : nil })
        #expect(labels(swapped) == ["Reminders", "Settings"])
        #expect(lookups > 2)
    }

    @Test("An iPad window's frames move to where SpringBoard's card puts the window")
    func padWindowPlacement() {
        func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> [String: Any] {
            ["x": x, "y": y, "width": width, "height": height]
        }
        func app(_ pid: Int32, _ label: String, _ width: Double, _ height: Double) -> [[String: Any]] {
            [["pid": pid, "AXLabel": label, "frame": frame(0, 0, width, height), "children": [
                ["pid": pid, "AXUniqueId": "\(label).button", "frame": frame(24, 248, 100, 38), "children": [[String: Any]]()]]]]
        }
        func buttonX(_ apps: [[String: Any]], _ index: Int) -> Double? {
            (((apps[index]["children"] as? [[String: Any]])?.first?["frame"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue
        }
        func rootX(_ apps: [[String: Any]], _ index: Int) -> Double? {
            ((apps[index]["frame"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue
        }
        let screen = CGSize(width: 820, height: 1180)
        // Measured: a window 442 by 760 whose corner is at (189, 153).
        let floating: [FBAXSplitView.WindowCard] = [("Playground", CGRect(x: 189, y: 153, width: 442, height: 760))]
        #expect(FBAXSplitView.windowOrigin(applicationLabel: "Playground", size: CGSize(width: 442, height: 760), cards: floating)
            == CGPoint(x: 189, y: 153))
        #expect(FBAXSplitView.windowOrigin(applicationLabel: "Settings", size: CGSize(width: 442, height: 760), cards: floating) == nil)
        let moved = FBAXSplitView.placingWindows([app(10, "Playground", 442, 760)], cards: floating, screen: screen) { _ in 10 }
        #expect(moved.frontmostPlaced && rootX(moved.applications, 0) == 189 && buttonX(moved.applications, 0) == 213)
        // Two windows side by side, each with its own card.
        let pair: [FBAXSplitView.WindowCard] = [("Settings", CGRect(x: 415, y: 0, width: 405, height: 1057)),
                                                ("Playground", CGRect(x: 0, y: 0, width: 405, height: 1057))]
        let both = FBAXSplitView.placingWindows([app(10, "Playground", 405, 1057), app(20, "Settings", 405, 1057)],
            cards: pair, screen: screen) { $0.x < 410 ? 10 : 20 }
        #expect(both.applications.count == 2 && buttonX(both.applications, 0) == 24 && buttonX(both.applications, 1) == 439)
        // Set aside for the home screen: the card is drawn at three quarters of the window's size.
        let aside: [FBAXSplitView.WindowCard] = [("Playground", CGRect(x: -261, y: 114, width: 303, height: 824))]
        #expect(FBAXSplitView.windowIsAside(applicationLabel: "Playground", size: CGSize(width: 405, height: 1057), cards: aside, screen: screen))
        #expect(!FBAXSplitView.windowIsAside(applicationLabel: "Playground", size: CGSize(width: 405, height: 1057), cards: pair, screen: screen))
        #expect(!FBAXSplitView.windowIsAside(applicationLabel: "Notes", size: CGSize(width: 405, height: 1057), cards: aside, screen: screen))
        let away = FBAXSplitView.placingWindows([app(10, "Playground", 405, 1057)], cards: aside, screen: screen) { _ in 10 }
        #expect(!away.frontmostPlaced && away.applications.isEmpty)
        // An app with a smaller window of its own reports a smaller frame than its card, which has the whole screen.
        let wholeScreen: [FBAXSplitView.WindowCard] = [("Playground", CGRect(origin: .zero, size: screen))]
        #expect(!FBAXSplitView.windowIsAside(applicationLabel: "Playground", size: CGSize(width: 738, height: 1062), cards: wholeScreen, screen: screen))
        let inset = FBAXSplitView.placingWindows([app(10, "Playground", 738, 1062)], cards: wholeScreen, screen: screen) { _ in nil }
        #expect(inset.frontmostPlaced && inset.applications.count == 1 && rootX(inset.applications, 0) == 0)
        // A window that is not where its card says, because nothing of it answers there, is left out.
        let covered = FBAXSplitView.placingWindows([app(10, "Playground", 442, 760)], cards: floating, screen: screen) { _ in 1 }
        #expect(!covered.frontmostPlaced && covered.applications.isEmpty)
        // A window that has the whole screen is returned as it came, whatever answers.
        let full: [FBAXSplitView.WindowCard] = [("Playground", CGRect(x: 0, y: 0, width: 820, height: 1180))]
        let whole = FBAXSplitView.placingWindows([app(10, "Playground", 820, 1180)], cards: full, screen: screen) { _ in 1 }
        #expect(whole.frontmostPlaced && buttonX(whole.applications, 0) == 24)
        // The cards in SpringBoard's own tree.
        let springBoard: [[String: Any]] = [["pid": 1, "AXLabel": " ", "children": [["children": [
            ["AXUniqueId": "card:com.example.Playground:sceneID:1", "AXLabel": "Playground", "frame": frame(0, 0, 405, 1057)],
            ["AXUniqueId": "Multitasking Dock", "frame": frame(0, 1065, 820, 115)]]]]]]
        let cards = FBAXSplitView.windowCards(in: springBoard)
        #expect(cards.count == 1 && cards[0].application == "Playground" && cards[0].frame.width == 405)
    }

    @Test("A right-pane app's frames move to where they are on screen, children included")
    func splitViewShift() throws {
        let app: [String: Any] = [
            "AXFrame": "{{0, 0}, {669, 951}}", "frame": ["x": 0, "y": 0, "width": 669, "height": 951],
            "children": [[
                "AXFrame": "{{20, 312}, {365, 52}}", "AXLabel": "Airplane Mode",
                "frame": ["x": 20, "y": 312, "width": 365, "height": 52], "children": [[String: Any]](),
            ] as [String: Any]],
        ]
        let moved = FBAXSplitView.shifted(application: app, by: CGPoint(x: 482, y: 0))
        let child = try #require((moved["children"] as? [[String: Any]])?.first)
        let frame = try #require(child["frame"] as? [String: Any])
        #expect((frame["x"] as? NSNumber)?.doubleValue == 502)
        #expect((frame["y"] as? NSNumber)?.doubleValue == 312)
        #expect((frame["width"] as? NSNumber)?.doubleValue == 365)
        #expect(child["AXFrame"] as? String == "{{502, 312}, {365, 52}}")
        #expect(child["AXLabel"] as? String == "Airplane Mode")
        // The application's own frame is the whole display and stays.
        #expect(moved["AXFrame"] as? String == "{{0, 0}, {669, 951}}")

        let same = FBAXSplitView.shifted(application: app, by: .zero)
        #expect(((same["children"] as? [[String: Any]])?.first?["AXFrame"]) as? String == "{{20, 312}, {365, 52}}")
    }

    @Test("A device with one built-in display names no display to the digitizer or the screenshot service")
    func singleDisplayDefaults() throws {
        let phone = try Self.iPhone("rot0", "portrait")
        #expect(phone.hidTarget == 0)
        #expect(phone.screenshotDisplayUniqueID == nil)
        #expect(phone.displayID == 1)
    }

    @Test("Equality tracks the iPad sensor but ignores it on the iPhone")
    func equality() throws {
        #expect(try Self.iPad("rot0", "landscapeLeft") == Self.iPad("rot0", "landscapeLeft"))
        #expect(try Self.iPad("rot0", "landscapeLeft") != Self.iPad("rot0", "portrait"))
        #expect(try Self.iPhone("rot0", "portrait") == Self.iPhone("rot0", "faceUp"))
    }
}

// MARK: - Gesture timing

@Suite("Physical path timing")
struct PhysicalPathTimingTests {
    private static func steps(_ path: SelectedHIDPath) throws -> [SelectedHIDPrimitive] {
        try path.primitives(logicalSize: CGSize(width: 440, height: 956))
    }

    /// The touches, each with the wait after it.
    private static func waits(_ primitives: [SelectedHIDPrimitive]) -> [(kind: SelectedHIDPrimitive.Kind, after: Double)] {
        primitives.reduce(into: []) { steps, primitive in
            if primitive.kind == .delay { steps[steps.count - 1].after += primitive.duration ?? 0 }
            else { steps.append((primitive.kind, 0)) }
        }
    }

    private static func drag(steps: Int, duration: Double) -> SelectedHIDPath {
        SelectedHIDPath(kind: .drag, startX: 100, startY: 200, endX: 300, endY: 600, duration: duration, steps: steps)
    }

    @Test("A drag keeps its whole duration, including the interval before the first move",
          arguments: [1, 4, 60])
    func dragDuration(steps: Int) throws {
        let plan = Self.waits(try Self.steps(Self.drag(steps: steps, duration: 2)))
        #expect(plan.map(\.kind) == Array(repeating: .down, count: steps + 1) + [.up])
        // 0.05 s hold after the down, the full duration across the moves, 0.05 s before the lift.
        #expect(abs(plan.reduce(0) { $0 + $1.after } - 2.1) < 1e-9)
        #expect(abs(plan[0].after - (0.05 + 2 / Double(steps))) < 1e-9)
        #expect(plan.last?.after == 0)
    }

    @Test("A swipe spreads its duration over the moves")
    func swipeDuration() throws {
        let swipe = SelectedHIDPath(kind: .swipe, startX: 100, startY: 800, endX: 100, endY: 200,
                                    duration: 0.5, delta: 100)
        let plan = Self.waits(try Self.steps(swipe))
        #expect(plan.count == 27) // down, a move every 20 ms, up
        #expect(abs(plan.reduce(0) { $0 + $1.after } - 0.5) < 1e-9)
    }

    @Test("Delays after the lift are left to the caller")
    func trailingDelay() throws {
        var path = Self.drag(steps: 2, duration: 1)
        path.postDelay = 3
        let plan = Self.waits(try Self.steps(path))
        #expect(plan.last?.kind == .up)
        // The primitives' post-delay follows the lift; `path(_:edge:on:)` removes it and sleeps in the client.
        #expect(plan.last?.after == 3)
    }
}

// MARK: - Lock recheck

@Suite("Physical lock recheck")
struct PhysicalLockRecheckTests {
    @Test("Input within the quiet gap needs no lock check; input after it does")
    func quietGap() {
        let start = ContinuousClock.now
        var policy = PhysicalLockRecheck()
        policy.leaseStarted(at: start)
        var checks = 0
        // A batch of steps a few seconds apart: no device call at all.
        for second in stride(from: 2, through: 60, by: 4) {
            let now = start.advanced(by: .seconds(second))
            if policy.needsCheck(at: now) { checks += 1 }
            policy.inputSent(at: now, lockButton: false)
        }
        #expect(checks == 0)
        // Then a 30-second sleep before the next step.
        let late = start.advanced(by: .seconds(90))
        #expect(policy.needsCheck(at: late))
        policy.inputSent(at: late, lockButton: false)
        #expect(!policy.needsCheck(at: late.advanced(by: .seconds(1))))
    }

    @Test("The lock button refuses later input until the next lease")
    func lockButton() {
        let start = ContinuousClock.now
        var policy = PhysicalLockRecheck()
        policy.leaseStarted(at: start)
        #expect(!policy.lockedByButton)
        policy.inputSent(at: start.advanced(by: .seconds(1)), lockButton: true)
        #expect(policy.lockedByButton)
        policy.leaseStarted(at: start.advanced(by: .seconds(5)))
        #expect(!policy.lockedByButton)
    }

    @Test("A new lease skips the readiness reads only for the quiet gap after input the broker sent")
    func newLease() {
        let start = ContinuousClock.now
        var policy = PhysicalLockRecheck()
        // Nothing sent yet, and a readiness read alone is not input.
        #expect(!policy.coversNewLease(at: start))
        policy.leaseStarted(at: start)
        #expect(!policy.coversNewLease(at: start.advanced(by: .seconds(1))))

        policy.inputSent(at: start.advanced(by: .seconds(2)), lockButton: false)
        #expect(policy.coversNewLease(at: start.advanced(by: .seconds(3))))
        #expect(policy.coversNewLease(at: start.advanced(by: .seconds(26))))
        #expect(!policy.coversNewLease(at: start.advanced(by: .seconds(27))))
        // A covered lease still asks for a lock check before input that follows the quiet gap.
        #expect(policy.needsCheck(at: start.advanced(by: .seconds(27))))
    }

    @Test("A failed readiness read leaves nothing that skips the lock check or the next lease's readiness")
    func readinessFailed() {
        let start = ContinuousClock.now
        var policy = PhysicalLockRecheck()
        policy.leaseStarted(at: start)
        policy.inputSent(at: start.advanced(by: .seconds(1)), lockButton: false)
        #expect(!policy.needsCheck(at: start.advanced(by: .seconds(2))))
        policy.readinessFailed()
        // Input a moment later in the same lease is checked, and the next lease reads readiness.
        #expect(policy.needsCheck(at: start.advanced(by: .seconds(2))))
        #expect(!policy.coversNewLease(at: start.advanced(by: .seconds(2))))
    }

    @Test("A failed operation or the lock button makes the next lease read readiness")
    func newLeaseAfterFailureOrLock() {
        let start = ContinuousClock.now
        var policy = PhysicalLockRecheck()
        policy.leaseStarted(at: start)
        policy.inputSent(at: start, lockButton: false)
        policy.operationFailed()
        #expect(!policy.coversNewLease(at: start.advanced(by: .seconds(1))))

        policy.inputSent(at: start.advanced(by: .seconds(2)), lockButton: true)
        #expect(!policy.coversNewLease(at: start.advanced(by: .seconds(3))))
        policy.leaseStarted(at: start.advanced(by: .seconds(4)))
        policy.inputSent(at: start.advanced(by: .seconds(5)), lockButton: false)
        #expect(policy.coversNewLease(at: start.advanced(by: .seconds(6))))
    }
}

extension Array where Element == FBSimulatorHIDEvent {
    /// For tests: the key codes of the key transitions in order.
    var keyCodes: [UInt32] { compactMap { if case let .keyboard(_, code) = $0 { code } else { nil } } }
}

extension FBSimulatorHIDEvent {
    /// For tests: a key event's code.
    var keyCodes: [UInt32] { [self].keyCodes }
}

@Suite("A device's process names")
struct DeviceProcessNameTests {
    private let list = Data(#"{"result":{"deviceIdentifier":"X","runningProcesses":[{"executable":"file:///Applications/Siri%20AI.app/Siri%20AI","processIdentifier":223},{"processIdentifier":9},{"executable":"file:///usr/libexec/nesessionmanager","processIdentifier":2450}]}}"#.utf8)

    @Test("The name is the executable's last path component, unescaped")
    func nameOfAProcess() {
        #expect(CoreDeviceInventory.processName(pid: 223, fromProcessesJSON: list) == "Siri AI")
        #expect(CoreDeviceInventory.processName(pid: 2450, fromProcessesJSON: list) == "nesessionmanager")
    }

    @Test("A process that is not listed, or has no executable, has no name")
    func noName() {
        #expect(CoreDeviceInventory.processName(pid: 1, fromProcessesJSON: list) == nil)
        #expect(CoreDeviceInventory.processName(pid: 9, fromProcessesJSON: list) == nil)
        #expect(CoreDeviceInventory.processName(pid: 223, fromProcessesJSON: Data("{}".utf8)) == nil)
    }
}
