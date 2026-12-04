import Foundation
import FBSimulatorControl

/// Runs a batch's steps on the input service's batch connection.
@MainActor
struct BatchPlanRunner {
    private let owner: any OrdinaryBatchOwner
    let logger: AxeLogger

    init(duoOwner: any OrdinaryBatchOwner, logger: AxeLogger) {
        owner = duoOwner; self.logger = logger
    }

    func run(_ plan: BatchPlan) async throws {
        var pendingMergeable: [FBSimulatorHIDEvent] = []

        func flushPending() async throws {
            guard !pendingMergeable.isEmpty else { return }
            let event = pendingMergeable.count == 1 ? pendingMergeable[0] : FBSimulatorHIDEvent.composite(pendingMergeable)
            try await submit(event)
            pendingMergeable.removeAll(keepingCapacity: true)
        }

        for primitive in plan.primitives {
            switch primitive {
            case .hidMergeable(let event):
                pendingMergeable.append(event)
            case .hidBarrier(let event):
                try await flushPending()
                // A barrier prevents event coalescing; failures propagate without replaying
                // this event or any earlier event in the batch.
                try await submit(event)
            case .hostSleep(let seconds):
                try await flushPending()
                guard seconds > 0 else { continue }

                try await wait(seconds)
            case .physicalTap(let point, let preDelay, let postDelay):
                try await flushPending()
                if let preDelay, preDelay > 0 { try await wait(preDelay) }
                try await submit(.touch(direction: .down, x: point.x, y: point.y))
                try await wait(TapTiming.defaultHoldDuration)
                try await submit(.touch(direction: .up, x: point.x, y: point.y))
                if let postDelay, postDelay > 0 { try await wait(postDelay) }
            case .duoTouchUp(let point):
                try await flushPending()
                try await owner.releaseOrdinaryBatchTouch(at: point)
            }
        }

        try await flushPending()
    }

    private func submit(_ event: FBSimulatorHIDEvent) async throws {
        try await owner.submitOrdinaryBatchPart(event)
    }

    private func wait(_ seconds: Double) async throws {
        try await owner.waitForOrdinaryBatch(seconds: seconds)
    }
}
