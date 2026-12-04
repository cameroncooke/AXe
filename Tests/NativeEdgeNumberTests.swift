import FBSimulatorControl
import Foundation
import Testing

@Suite("Native edge numbers")
struct NativeEdgeNumberTests {
    @Test("The Duo's inner screen at rotation 270 has its bottom on the panel's left, which a simulator numbers 2")
    func bottomAtRotation270() {
        let edge = FBSimulatorHIDLogicalEdge.bottom.nativeEdge(for: .rot270)
        #expect(edge == .left)
        #expect(edge.simulatorNumber == 2)
        #expect(edge.deviceNumber == 1)
    }

    @Test("A simulator numbers the panel's edges top 1, left 2, bottom 3, right 4")
    func simulatorNumbers() {
        #expect(FBSimulatorHIDNativeEdge.allCases.map(\.simulatorNumber) == [0, 1, 2, 3, 4])
    }

    @Test("A device numbers left 1, bottom 3, right 4, and a stroke from the top carries none")
    func deviceNumbers() {
        #expect(FBSimulatorHIDNativeEdge.allCases.map(\.deviceNumber) == [0, 0, 1, 3, 4])
    }

    @Test("Each logical edge lands on its own native edge at every rotation")
    func everyRotation() {
        for rotation in [FBSimulatorHIDDisplayRotation.rot0, .rot90, .rot180, .rot270] {
            let native = FBSimulatorHIDLogicalEdge.allCases.map { $0.nativeEdge(for: rotation) }
            #expect(Set(native) == [.top, .left, .bottom, .right])
        }
        #expect(FBSimulatorHIDLogicalEdge.bottom.nativeEdge(for: .rot0) == .bottom)
        #expect(FBSimulatorHIDLogicalEdge.bottom.nativeEdge(for: .rot90) == .right)
    }

    @Test("The touch message carries the number it is given")
    func messageCarriesNumber() {
        let message = CoreDeviceHIDMessage.touch(CGPoint(x: 0.5, y: 0.99), phase: .start, edge: 2, target: 3)
        guard case let .dictionary(payload)? = message["payload"] else {
            Issue.record("no payload")
            return
        }
        #expect(payload["edge"]?.integer == 2)
        #expect(payload["target"]?.integer == 3)
    }
}
