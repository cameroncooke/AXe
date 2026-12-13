import FBSimulatorControl
import Foundation
import IOKit
import Testing

@Suite("iPhone Duo pose messages")
struct DuoPoseMessageTests {
    /// The control dictionary inside a vendor-defined message, as `locationd` reads it.
    private static func control(_ message: [String: RemoteXPCValue]?) throws -> (payload: [String: RemoteXPCValue], control: NSDictionary) {
        let message = try #require(message)
        #expect(message["messageType"] == .string("IndigoVendorDefinedEvent"))
        #expect(message["featureIdentifier"] == .string("com.apple.coredevice.feature.remote.hid.vendordefined"))
        let payload = try #require(message["payload"]?.dictionaryValue)
        let data = try #require(payload["data"]?.dataValue)
        let object = data.withUnsafeBytes { bytes in
            IOCFUnserializeBinary(bytes.bindMemory(to: CChar.self).baseAddress, bytes.count, kCFAllocatorDefault, 0, nil)
        }
        return (payload, try #require(object as? NSDictionary))
    }

    @Test("An orientation is a vendor-defined event of page 0xFF61, usage 0x5B, naming the orientation picker")
    func orientation() throws {
        let (payload, control) = try Self.control(CoreDeviceHIDMessage.duoOrientation(.landscapeRight))
        #expect(payload["usagePage"] == .uint64(0xFF61))
        #expect(payload["usage"] == .uint64(0x5B))
        #expect(payload["version"] == .uint64(0))
        #expect(control == ["provider": "com.apple.Virtualization.VirtualMachines", "source": "orientation-picker-control",
                            "type": "enum", "value": "landscape-right"] as NSDictionary)
        #expect(try Self.control(CoreDeviceHIDMessage.duoOrientation(.upsideDown)).control["value"] as? String == "pud")
    }

    @Test("Standby off is a six-byte button-up report for HID service 0x500 on the universal HID service")
    func standbyOff() throws {
        let message = CoreDeviceHIDMessage.duoStandbyOff
        #expect(message["featureIdentifier"] == .string("com.apple.coredevice.feature.remote.universalhidservice"))
        #expect(message["messageType"] == nil)
        let send = try #require(message["payload"]?.dictionaryValue?["send"]?.dictionaryValue)
        // Report ID 0x81, usage page 0xFF61 and usage 0x5B little-endian, then the button state: up.
        #expect(send["_0"] == .data(Data([0x81, 0x61, 0xFF, 0x5B, 0x00, 0x00])))
        #expect(send["_1"] == .uint64(0x500))
    }

    @Test("The inner screen turns a quarter on from the way the device is held, as the phone did under Device Hub")
    func innerTurns() throws {
        var rotation = 90
        var held: [FBSimulatorDuoOrientation] = []
        for _ in 0..<4 {
            let turn = try #require(FBSimulatorDuoOrientation.quarterTurn(.right, fromRotation: rotation, outerScreen: false))
            rotation = turn.rotation
            held.append(turn.orientation)
        }
        #expect(held == [.landscapeRight, .upsideDown, .landscapeLeft, .portrait])
        #expect(rotation == 90)
        let left = try #require(FBSimulatorDuoOrientation.quarterTurn(.left, fromRotation: 90, outerScreen: false))
        #expect(left.rotation == 0)
        #expect(left.orientation == .landscapeLeft)
    }

    @Test("The outer screen turns with the device and has no upside-down")
    func outerTurns() throws {
        let right = try #require(FBSimulatorDuoOrientation.quarterTurn(.right, fromRotation: 0, outerScreen: true))
        #expect(right.rotation == 90)
        #expect(right.orientation == .landscapeRight)
        let past = try #require(FBSimulatorDuoOrientation.quarterTurn(.right, fromRotation: 90, outerScreen: true))
        #expect(past.rotation == 270)
        #expect(past.orientation == .landscapeLeft)
        #expect(FBSimulatorDuoOrientation.quarterTurn(.left, fromRotation: 0, outerScreen: true)?.rotation == 270)
        #expect(FBSimulatorDuoOrientation.quarterTurn(.left, fromRotation: 180, outerScreen: true) == nil)
    }
}
