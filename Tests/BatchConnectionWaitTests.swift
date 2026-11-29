import FBSimulatorControl
import Testing
@testable import AXe

@Suite("Batch connection wait")
@MainActor
struct BatchConnectionWaitTests {
    private enum Failure: Error { case send }

    private final class Recorder {
        var log: [String] = []
        var failingSend: Int?
        private var sends = 0

        func input() -> BatchPlanRunner.LegacyInput {
            BatchPlanRunner.LegacyInput(
                send: { [self] _ in
                    sends += 1
                    log.append("send")
                    if sends == failingSend { throw Failure.send }
                },
                waitBeforeDisconnect: { [self] in log.append("wait") }
            )
        }
    }

    private static let tap = FBSimulatorHIDEvent.tapAt(x: 10, y: 20, duration: 0.01)

    @Test func stepsSendBackToBackAndTheBatchWaitsOnce() async throws {
        let recorder = Recorder()
        let runner = BatchPlanRunner(legacyInput: recorder.input(), logger: AxeLogger())
        try await runner.finishing {
            try await runner.run(BatchPlan(primitives: [.hidBarrier(Self.tap)]))
            try await runner.run(BatchPlan(primitives: [.hostSleep(0)]))
            try await runner.run(BatchPlan(primitives: [.physicalTap(point: (x: 10, y: 20), preDelay: nil, postDelay: nil)]))
            try await runner.run(BatchPlan(primitives: [.hidMergeable(Self.tap), .hidMergeable(Self.tap)]))
        }
        #expect(recorder.log == ["send", "send", "send", "wait"])
    }

    @Test func aSplitPressHasNoWaitBetweenDownAndUp() async throws {
        let recorder = Recorder()
        let runner = BatchPlanRunner(legacyInput: recorder.input(), logger: AxeLogger())
        try await runner.finishing {
            try await runner.run(BatchPlan(primitives: [.hidBarrier(.touch(direction: .down, x: 10, y: 20))]))
            try await runner.run(BatchPlan(primitives: [.hostSleep(0.01)]))
            try await runner.run(BatchPlan(primitives: [.hidBarrier(.touch(direction: .up, x: 10, y: 20))]))
        }
        #expect(recorder.log == ["send", "send", "wait"])
    }

    @Test func aFailedStepStillWaitsOnceForTheInputAlreadySent() async throws {
        let recorder = Recorder()
        recorder.failingSend = 2
        let runner = BatchPlanRunner(legacyInput: recorder.input(), logger: AxeLogger())
        await #expect(throws: Failure.self) {
            try await runner.finishing {
                try await runner.run(BatchPlan(primitives: [.hidBarrier(Self.tap)]))
                try await runner.run(BatchPlan(primitives: [.hidBarrier(Self.tap)]))
                try await runner.run(BatchPlan(primitives: [.hidBarrier(Self.tap)]))
            }
        }
        #expect(recorder.log == ["send", "send", "wait"])
    }
}
