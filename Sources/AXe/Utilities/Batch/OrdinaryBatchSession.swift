import Darwin
import Foundation
import FBSimulatorControl

/// What a batch asks of the owner of its input: the checks between steps, and the input itself.
///
/// `SelectedHIDOwner` is the owner. A batch does not make one of its own: `RemoteOrdinaryBatch`
/// reaches the owner inside the long-running input service, so a batch's input goes out on the
/// connection that service keeps open, as a single command's does. A connection a batch opened for
/// itself cost the simulator a little more set-up time on every later connection (measured on
/// iOS 27.3: `dtuhidd` keeps a listener for every connection it has had since boot).
@MainActor
protocol OrdinaryBatchOwner: AnyObject {
    func validateOrdinaryBatchContext() async throws
    func validateOrdinaryBatchBoundary() async throws
    func submitOrdinaryBatchPart(_ event: FBSimulatorHIDEvent) async throws
    func releaseOrdinaryBatchTouch(at point: (x: Double, y: Double)) async throws
    func waitForOrdinaryBatch(seconds: Double) async throws
}

extension SelectedHIDOwner: OrdinaryBatchOwner {}

/// How a batch ended, as the owner needs to know it.
enum OrdinaryBatchEnd: Sendable {
    /// Every step ran. The owner checks the screen once more before it closes the session.
    case completed
    /// A step failed before it reached the owner, such as an element that was not found. The input
    /// sent so far is complete, so the owner closes the session and keeps its connection.
    case abandoned
}

/// The request that opens a batch in the input service.
struct OrdinaryBatchOpen: Codable, Sendable, Equatable {
    /// A step types, so a connection opened for this batch reads its set-up from the log.
    let sendsKeys: Bool
}

/// One batch event on the wire: a flat list of numbers, so long typed text stays small.
///
/// The first number is 1 when the event was a composite. Then, for each event in order: 0 or 1 and a
/// point for a touch down or up, 2 or 3 and a key code for a key down or up, 4 and seconds for a
/// delay, 5 or 6 and a button for a button down or up. Edge touches use 7 or 8, an edge index, and a
/// point. Nested composites are sent in order as one.
struct OrdinaryBatchEvent: Codable, Sendable, Equatable {
    let values: [Double]

    private enum Operation: Double {
        case touchDown = 0, touchUp, keyDown, keyUp, delay, buttonDown, buttonUp, edgeDown, edgeUp
    }

    private static let edges: [FBSimulatorHIDLogicalEdge] = [.top, .left, .bottom, .right]

    init(_ event: FBSimulatorHIDEvent) throws {
        var values: [Double]
        if case .composite = event { values = [1] } else { values = [0] }
        try Self.append(event, to: &values)
        self.values = values
    }

    private static func append(_ event: FBSimulatorHIDEvent, to values: inout [Double]) throws {
        switch event {
        case let .touch(direction, x, y):
            values += [(direction == .down ? Operation.touchDown : .touchUp).rawValue, x, y]
        case let .edgeTouch(direction, x, y, edge):
            let index = edges.firstIndex(of: edge)!
            values += [(direction == .down ? Operation.edgeDown : .edgeUp).rawValue, Double(index), x, y]
        case let .keyboard(direction, keyCode):
            values += [(direction == .down ? Operation.keyDown : .keyUp).rawValue, Double(keyCode)]
        case let .delay(seconds):
            values += [Operation.delay.rawValue, seconds]
        case let .button(direction, button):
            values += [(direction == .down ? Operation.buttonDown : .buttonUp).rawValue, Double(button.rawValue)]
        case let .composite(events):
            for event in events { try append(event, to: &values) }
        default:
            throw SelectedHIDFailure.invalid("This input cannot be sent as a batch step")
        }
    }

    func event() throws -> FBSimulatorHIDEvent {
        func invalid() -> SelectedHIDFailure { .invalid("Invalid batch event") }
        guard let first = values.first, first == 0 || first == 1, values.allSatisfy(\.isFinite) else { throw invalid() }
        var events: [FBSimulatorHIDEvent] = []
        var index = 1
        func next() throws -> Double {
            guard index < values.count else { throw invalid() }
            defer { index += 1 }
            return values[index]
        }
        func keyCode() throws -> UInt32 {
            let value = try next()
            guard let code = UInt32(exactly: value) else { throw invalid() }
            return code
        }
        func button() throws -> FBSimulatorHIDButton {
            let value = try next()
            guard let raw = Int32(exactly: value), let button = FBSimulatorHIDButton(rawValue: raw) else { throw invalid() }
            return button
        }
        while index < values.count {
            guard let operation = Operation(rawValue: try next()) else { throw invalid() }
            switch operation {
            case .touchDown: events.append(.touch(direction: .down, x: try next(), y: try next()))
            case .touchUp: events.append(.touch(direction: .up, x: try next(), y: try next()))
            case .edgeDown, .edgeUp:
                guard let index = Int(exactly: try next()), Self.edges.indices.contains(index) else {
                    throw invalid()
                }
                events.append(.edgeTouch(direction: operation == .edgeDown ? .down : .up,
                    x: try next(), y: try next(), edge: Self.edges[index]))
            case .keyDown: events.append(.keyboard(direction: .down, keyCode: try keyCode()))
            case .keyUp: events.append(.keyboard(direction: .up, keyCode: try keyCode()))
            case .delay: events.append(.delay(try next()))
            case .buttonDown: events.append(.button(direction: .down, button: try button()))
            case .buttonUp: events.append(.button(direction: .up, button: try button()))
            }
        }
        if first == 1 { return .composite(events) }
        guard events.count == 1 else { throw invalid() }
        return events[0]
    }
}

/// What the client asks next, after the opening request.
struct OrdinaryBatchMessage: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case part, touchUp, wait, validateContext, validateBoundary
        /// The three ways a batch ends: every step ran, a step failed before it reached the owner,
        /// or a step failed in the owner.
        case end, abandon, fail
    }
    var kind: Kind
    var event: OrdinaryBatchEvent? = nil
    var x: Double? = nil
    var y: Double? = nil
    var seconds: Double? = nil
}

/// The answer to the opening request and to every message: nothing when it worked, or the failure.
struct OrdinaryBatchReply: Codable, Sendable, Equatable {
    var code: String? = nil
    var message: String? = nil
    /// On the reply that closes the batch: what the owner had to release, as `--verbose` reports it.
    var cleanup: String? = nil

    static let done = OrdinaryBatchReply()

    init() {}
    init(_ error: Error) {
        let failure = CLIErrorMapping.failure(for: error)
        code = failure.code
        message = failure.message
    }

    func check() throws {
        if let code { throw CLIOutputFailure(code: code, message: message ?? "The batch step failed") }
    }
}

/// Messages and replies, one frame each (`HIDBroker.frame`), off the main actor.
struct OrdinaryBatchChannel: Sendable {
    let descriptor: Int32
    private static let io = DispatchQueue(label: "axe.ordinary-batch.socket", attributes: .concurrent)

    /// A batch waits as long as its steps take: an accessibility wait, a sleep, a long text.
    func waitWithoutLimit() throws {
        var timeout = timeval()
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw HIDBroker.posixError("configure batch socket")
        }
    }

    func send(_ value: some Encodable & Sendable) async throws {
        let descriptor = descriptor
        try await Self.offMain { try HIDBroker.writeAll(HIDBroker.frame(value), to: descriptor) }
    }

    func receive<Value: Decodable & Sendable>(_ type: Value.Type) async throws -> Value {
        let descriptor = descriptor
        return try await Self.offMain {
            try HIDBroker.readFrame(type, from: descriptor, maximumBytes: OrdinaryBrokerKeyboard.maximumMessageBytes)
        }
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            io.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// A batch's side of the session it opens in the input service.
@MainActor
final class RemoteOrdinaryBatch: OrdinaryBatchOwner {
    private let socket: Socket
    private let channel: OrdinaryBatchChannel
    private let logger: AxeLogger
    /// The owner reported a failed part, so it cannot vouch for the input it has sent.
    private var ownerFailed = false

    /// Takes over a socket whose opening request has been sent. The batch closes it.
    init(descriptor: Int32, logger: AxeLogger = AxeLogger()) {
        // An owner that has gone away must fail the write, not end this process.
        HIDBroker.configureNoSignalPipe(descriptor)
        socket = Socket(descriptor: descriptor)
        channel = OrdinaryBatchChannel(descriptor: descriptor)
        self.logger = logger
    }

    /// Opens the batch on the measured screen. Starts the input service if none is running.
    static func open(context: SelectedHIDContext, sendsKeys: Bool, simulatorUDID: String,
                     logger: AxeLogger) async throws -> RemoteOrdinaryBatch {
        guard let uuid = UUID(uuidString: context.screenUUID) else {
            throw SelectedHIDFailure.invalid("Invalid measured display identity")
        }
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: context.screenID, screenUUID: uuid, operation: .complete, token: nil,
            payload: .ordinaryBatch(OrdinaryBatchOpen(sendsKeys: sendsKeys)), expectedContext: context)
        let batch = RemoteOrdinaryBatch(descriptor: try SelectedHIDBroker.openOrdinaryBatch(request, simulatorUDID: simulatorUDID),
            logger: logger)
        do {
            try batch.channel.waitWithoutLimit()
            try await batch.reply().check()
        } catch {
            batch.socket.close()
            throw error
        }
        return batch
    }

    /// Runs the batch's steps and tells the owner how they ended. A failed batch says, as before,
    /// that its input was not repeated.
    func run(_ steps: @MainActor () async throws -> Void) async throws {
        defer { socket.close() }
        do {
            try await steps()
        } catch {
            // What the owner found while closing, such as input it could not confirm released,
            // matters more than the step that failed.
            if let closing = try? await close(ownerFailed ? .fail : .abandon), closing.code != nil {
                try closing.check()
            }
            if error is CancellationError { throw error }
            let failure = CLIErrorMapping.failure(for: error)
            throw CLIOutputFailure(code: failure.code, message: failure.message + " Input was not repeated.")
        }
        try await close(.end).check()
    }

    /// Ends the batch in the owner. `--verbose` shows what the owner released, as it did when the
    /// owner ran in this process.
    private func close(_ kind: OrdinaryBatchMessage.Kind) async throws -> OrdinaryBatchReply {
        let reply = try await exchange(OrdinaryBatchMessage(kind: kind))
        if let cleanup = reply.cleanup { logger.info().log("Batch closed; cleanup=\(cleanup)") }
        return reply
    }

    func validateOrdinaryBatchContext() async throws {
        try await perform(OrdinaryBatchMessage(kind: .validateContext))
    }

    func validateOrdinaryBatchBoundary() async throws {
        try await perform(OrdinaryBatchMessage(kind: .validateBoundary))
    }

    func submitOrdinaryBatchPart(_ event: FBSimulatorHIDEvent) async throws {
        try await perform(OrdinaryBatchMessage(kind: .part, event: try OrdinaryBatchEvent(event)))
    }

    func releaseOrdinaryBatchTouch(at point: (x: Double, y: Double)) async throws {
        try await perform(OrdinaryBatchMessage(kind: .touchUp, x: point.x, y: point.y))
    }

    func waitForOrdinaryBatch(seconds: Double) async throws {
        try await perform(OrdinaryBatchMessage(kind: .wait, seconds: seconds))
    }

    private func perform(_ message: OrdinaryBatchMessage) async throws {
        let reply = try await exchange(message)
        if reply.code != nil { ownerFailed = true }
        try reply.check()
    }

    private func exchange(_ message: OrdinaryBatchMessage) async throws -> OrdinaryBatchReply {
        try Task.checkCancellation()
        let socket = socket
        return try await withTaskCancellationHandler {
            do { try await channel.send(message) } catch { throw try lostContact() }
            return try await reply()
        } onCancel: {
            // The owner reads the closed socket as the end of the batch and releases its input.
            socket.shutdown()
        }
    }

    private func reply() async throws -> OrdinaryBatchReply {
        do { return try await channel.receive(OrdinaryBatchReply.self) } catch { throw try lostContact() }
    }

    /// A socket that failed because this batch was cancelled is the cancellation, not a lost service.
    private func lostContact() throws -> CLIError {
        try Task.checkCancellation()
        return CLIError(errorDescription: "AXe lost contact with its input service, so the result is unknown. The batch was not repeated; read the screen before trying again.", code: .inputFailed)
    }

    /// Cancellation arrives on another thread; the descriptor is never used after it is closed.
    private final class Socket: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32?

        init(descriptor: Int32) { self.descriptor = descriptor }

        func shutdown() {
            lock.lock(); defer { lock.unlock() }
            if let descriptor { _ = Darwin.shutdown(descriptor, SHUT_RDWR) }
        }

        func close() {
            lock.lock(); defer { lock.unlock() }
            if let descriptor { Darwin.close(descriptor); self.descriptor = nil }
        }
    }
}
