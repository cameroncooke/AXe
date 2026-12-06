import Darwin
import Foundation
import Testing
import FBSimulatorControl
@testable import AXe

@Suite("Ordinary batch session")
struct OrdinaryBatchSessionTests {
    // MARK: Events on the wire

    @Test func aBatchEventSurvivesTheWire() throws {
        let events: [FBSimulatorHIDEvent] = [
            .touch(direction: .down, x: 12.5, y: 300),
            .keyboard(direction: .up, keyCode: 44),
            .button(direction: .down, button: .homeButton),
            .delay(0.25),
            .composite([.keyboard(direction: .down, keyCode: 4), .keyboard(direction: .up, keyCode: 4)]),
            .composite([.touch(direction: .down, x: 1, y: 2)]),
            .composite([]),
        ]
        for event in events {
            let data = try JSONEncoder().encode(OrdinaryBatchEvent(event))
            #expect(try JSONDecoder().decode(OrdinaryBatchEvent.self, from: data).event() == event)
        }
    }

    @Test func nestedCompositesAreSentInOrderAsOne() throws {
        let tap = FBSimulatorHIDEvent.composite([.touch(direction: .down, x: 1, y: 2), .touch(direction: .up, x: 1, y: 2)])
        let event = FBSimulatorHIDEvent.composite([.delay(0.1), tap, .delay(0.2)])
        #expect(try OrdinaryBatchEvent(event).event() == .composite([
            .delay(0.1), .touch(direction: .down, x: 1, y: 2), .touch(direction: .up, x: 1, y: 2), .delay(0.2),
        ]))
    }

    @Test func typedTextStaysSmallOnTheWire() throws {
        let keys = (0..<400).flatMap { _ in
            [FBSimulatorHIDEvent.keyboard(direction: .down, keyCode: 4), .keyboard(direction: .up, keyCode: 4)]
        }
        let bytes = try JSONEncoder().encode(OrdinaryBatchEvent(.composite(keys))).count
        #expect(bytes < 8 * 1024)
    }

    @Test func inputABatchStepNeverSendsIsRefused() {
        #expect(throws: (any Error).self) { try OrdinaryBatchEvent(.shake) }
        #expect(throws: (any Error).self) {
            try OrdinaryBatchEvent(.composite([.twoFingerTouch(direction: .down, finger1: .zero, finger2: .zero)]))
        }
    }

    @Test(arguments: [
        [],                 // nothing
        [2, 0, 1, 2],       // not a composite flag
        [0],                // a single event with no event
        [0, 0, 1],          // a touch with no y
        [1, 2, 4.5],        // a key code that is not a whole number
        [1, 5, 99],         // a button that does not exist
        [1, 9, 1],          // an operation that does not exist
        [0, 4, 0.1, 4, 0.1], // two events without the composite flag
    ])
    func aMalformedEventIsRefused(values: [Double]) throws {
        let data = try JSONEncoder().encode(["values": values])
        let event = try JSONDecoder().decode(OrdinaryBatchEvent.self, from: data)
        #expect(throws: (any Error).self) { try event.event() }
    }

    // MARK: The opening request

    private static let context = try! JSONDecoder().decode(SelectedHIDContext.self, from: Data("""
        {"bootIdentity":"boot","screenID":1,"screenUUID":"769ED878-389B-4346-9C56-CB0703AB3E58",
         "logicalWidth":393,"logicalHeight":852,"rotationDegrees":0,"nativePixelWidth":1179,
         "nativePixelHeight":2556,"scale":3,"poseRevision":"rigid"}
        """.utf8))

    private static func opening(context: SelectedHIDContext? = context, operation: SelectedHIDRequest.Operation = .complete) -> SelectedHIDRequest {
        SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(), screenID: 1,
            screenUUID: UUID(uuidString: "769ED878-389B-4346-9C56-CB0703AB3E58"), operation: operation, token: nil,
            payload: .ordinaryBatch(OrdinaryBatchOpen(sendsKeys: true)), expectedContext: context)
    }

    @Test func aBatchOpensWithOneCompleteRequestOnItsMeasuredScreen() throws {
        try Self.opening().validate()
        let decoded = try JSONDecoder().decode(SelectedHIDRequest.self, from: JSONEncoder().encode(Self.opening()))
        #expect(decoded.ordinaryBatch == OrdinaryBatchOpen(sendsKeys: true))
        #expect(throws: (any Error).self) { try Self.opening(context: nil).validate() }
        #expect(throws: (any Error).self) { try Self.opening(operation: .begin).validate() }
        var bound = Self.opening(context: nil)
        bound.screenID = nil; bound.screenUUID = nil; bound.activeDisplay = true
        #expect(throws: (any Error).self) { try bound.validate() }
    }

    // MARK: The client against a scripted owner

    /// The owner's end of a socket pair: records each message and answers it from `replies`, in order.
    private final class Owner: @unchecked Sendable {
        let client: Int32
        private let server: Int32
        private let lock = NSLock()
        private var received: [OrdinaryBatchMessage] = []
        private let finished = DispatchSemaphore(value: 0)
        var messages: [OrdinaryBatchMessage] {
            finished.wait(); finished.signal()
            lock.lock(); defer { lock.unlock() }
            return received
        }

        /// `replies` answer the messages in order; when they run out the owner hangs up.
        init(replies: [OrdinaryBatchReply]) {
            var pair: [Int32] = [0, 0]
            precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
            client = pair[0]; server = pair[1]
            // As the real sockets are: a write to an end that has hung up fails, and does not end
            // the process with SIGPIPE. Without this the test run died whenever the owner closed
            // before the client wrote (CI, 6 Dec).
            HIDBroker.configureNoSignalPipe(client); HIDBroker.configureNoSignalPipe(server)
            let server = server
            Thread.detachNewThread { [self] in
                defer { Darwin.close(server); finished.signal() }
                for reply in replies {
                    guard let message = try? HIDBroker.readFrame(OrdinaryBatchMessage.self, from: server) else { return }
                    lock.lock(); received.append(message); lock.unlock()
                    guard (try? HIDBroker.writeAll(HIDBroker.frame(reply), to: server)) != nil else { return }
                }
            }
        }
    }

    private static let refused = OrdinaryBatchReply(CLIOutputFailure(code: "inputFailed", message: "The owner refused it"))

    @Test @MainActor func aBatchThatRunsEveryStepEndsTheSession() async throws {
        let owner = Owner(replies: [.done, .done, .done, .done])
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        try await batch.run {
            try await batch.validateOrdinaryBatchContext()
            try await batch.submitOrdinaryBatchPart(.touch(direction: .down, x: 3, y: 4))
            try await batch.waitForOrdinaryBatch(seconds: 0.5)
        }
        let messages = owner.messages
        #expect(messages.map(\.kind) == [.validateContext, .part, .wait, .end])
        #expect(try messages[1].event?.event() == .touch(direction: .down, x: 3, y: 4))
        #expect(messages[2].seconds == 0.5)
    }

    @Test @MainActor func aStepThatFailsBeforeTheOwnerAbandonsTheBatchAndKeepsItsOwnError() async throws {
        let owner = Owner(replies: [.done, .done])
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        do {
            try await batch.run {
                try await batch.releaseOrdinaryBatchTouch(at: (x: 5, y: 6))
                throw CLIOutputFailure(code: "elementNotFound", message: "Step 2 failed: [tap]\nNo element")
            }
            Issue.record("The batch must fail")
        } catch let failure as CLIOutputFailure {
            #expect(failure.code == "elementNotFound")
            #expect(failure.message == "Step 2 failed: [tap]\nNo element Input was not repeated.")
        }
        let messages = owner.messages
        #expect(messages.map(\.kind) == [.touchUp, .abandon])
        #expect(messages[0].x == 5 && messages[0].y == 6)
    }

    @Test @MainActor func aPartTheOwnerFailsEndsTheBatchAsFailed() async throws {
        let owner = Owner(replies: [Self.refused, .done])
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        do {
            try await batch.run { try await batch.submitOrdinaryBatchPart(.delay(0.1)) }
            Issue.record("The batch must fail")
        } catch let failure as CLIOutputFailure {
            #expect(failure.code == "inputFailed")
            #expect(failure.message == "The owner refused it Input was not repeated.")
        }
        #expect(owner.messages.map(\.kind) == [.part, .fail])
    }

    @Test @MainActor func whatTheOwnerFindsWhileClosingReplacesTheStepFailure() async throws {
        let uncertain = OrdinaryBatchReply(CLIOutputFailure(code: "cleanupUncertain", message: "A touch may still be down"))
        let owner = Owner(replies: [Self.refused, uncertain])
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        do {
            try await batch.run { try await batch.submitOrdinaryBatchPart(.delay(0.1)) }
            Issue.record("The batch must fail")
        } catch let failure as CLIOutputFailure {
            #expect(failure.code == "cleanupUncertain" && failure.message == "A touch may still be down")
        }
    }

    @Test @MainActor func aFailedCloseFailsABatchWhoseStepsAllRan() async throws {
        let owner = Owner(replies: [OrdinaryBatchReply(CLIOutputFailure(code: "inputFailed", message: "The screen changed"))])
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        do {
            try await batch.run {}
            Issue.record("The batch must fail")
        } catch let failure as CLIOutputFailure {
            #expect(failure.message == "The screen changed")
        }
        #expect(owner.messages.map(\.kind) == [.end])
    }

    /// The owner may hang up before the client's first write or after it: the write fails in one
    /// order and the read in the other, and both are lost contact.
    @Test(arguments: [true, false]) @MainActor
    func anOwnerThatGoesAwayIsReportedAsLostContact(beforeTheClientWrites: Bool) async throws {
        let owner = Owner(replies: [])
        if beforeTheClientWrites { _ = owner.messages }     // waits until the owner has closed its end
        let batch = RemoteOrdinaryBatch(descriptor: owner.client)
        do {
            try await batch.run { try await batch.submitOrdinaryBatchPart(.delay(0.1)) }
            Issue.record("The batch must fail")
        } catch let failure as CLIOutputFailure {
            #expect(failure.message.contains("lost contact with its input service"))
        }
    }
}
