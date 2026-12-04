import Foundation
import FBSimulatorControl

enum BatchPrimitive {
    case hidMergeable(FBSimulatorHIDEvent)
    case hidBarrier(FBSimulatorHIDEvent)
    case hostSleep(TimeInterval)
    /// A touch up that releases only a contact the batch's owner holds.
    case touchUp(point: (x: Double, y: Double))
}

struct BatchPlan {
    let primitives: [BatchPrimitive]
}

