import Foundation
import IrohLib
import Network

/// Owns one ready TCP connection and one QUIC stream for the duration of run().
/// Each direction holds at most one 16 KiB application buffer and awaits its write.
/// The supplied QUIC connection must be dedicated to this relay operation.
/// IrohLib 1.2 does not cancel a pending read when its Swift task is cancelled;
/// closing the dedicated connection releases pending reads and writes.
enum TCPBiStreamRelay {
    static let chunkSize = 16 * 1024

    struct Counts: Sendable {
        let tcpToStream: Int
        let streamToTCP: Int
    }

    static func run(tcp: NWConnection, stream: BiStream, connection: Connection) async throws -> Counts {
        let send = stream.send()
        let receive = stream.recv()
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let result = try await withThrowingTaskGroup(of: (Bool, Int).self) { group in
                    group.addTask {
                        var count = 0
                        while true {
                            try Task.checkCancellation()
                            let (data, ended) = try await read(tcp)
                            if let data, !data.isEmpty {
                                try await send.writeAll(buf: data)
                                count += data.count
                            }
                            if ended {
                                try await send.finish()
                                return (true, count)
                            }
                        }
                    }
                    group.addTask {
                        var count = 0
                        while true {
                            try Task.checkCancellation()
                            let data = try await receive.read(sizeLimit: UInt32(chunkSize))
                            if data.isEmpty {
                                try await write(tcp, data: nil, final: true)
                                return (false, count)
                            }
                            try await write(tcp, data: data)
                            count += data.count
                        }
                    }
                    var sent = 0
                    var received = 0
                    do {
                        for try await (outbound, count) in group {
                            if outbound { sent = count } else { received = count }
                        }
                    } catch {
                        group.cancelAll()
                        tcp.cancel()
                        try? connection.close(errorCode: 1, reason: Data())
                        throw error
                    }
                    return Counts(tcpToStream: sent, streamToTCP: received)
                }
                tcp.cancel()
                return result
            } onCancel: {
                tcp.cancel()
                try? connection.close(errorCode: 1, reason: Data())
            }
        } catch {
            tcp.cancel()
            try? connection.close(errorCode: 1, reason: Data())
            // The group has joined: no read or write still owns a stream lock.
            try? await send.reset(errorCode: 1)
            try? await receive.stop(errorCode: 1)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Resumes a continuation once, whichever of the things that can end the wait comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool {
            lock.withLock {
                defer { done = true }
                return !done
            }
        }
    }

    static func start(_ tcp: NWConnection, queue: DispatchQueue) async throws {
        let once = Once()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let finish: @Sendable (Error?) -> Void = { error in
                    guard once.first() else { return }
                    tcp.stateUpdateHandler = nil
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
                // A connection that was cancelled before it started never says anything.
                if case .cancelled = tcp.state { return finish(CancellationError()) }
                tcp.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(nil)
                    case .failed(let error): finish(error)
                    case .cancelled: finish(CancellationError())
                    default: break
                    }
                }
                tcp.start(queue: queue)
                // Nor does one that was cancelled as it started. Loopback connects at once.
                queue.asyncAfter(deadline: .now() + 20) { finish(NWError.posix(.ETIMEDOUT)) }
            }
        } onCancel: {
            tcp.cancel()
        }
    }

    private static func read(_ tcp: NWConnection) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            tcp.receive(minimumIncompleteLength: 1, maximumLength: chunkSize) { data, _, complete, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: (data, complete)) }
            }
        }
    }

    private static func write(_ tcp: NWConnection, data: Data?, final: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            tcp.send(content: data, contentContext: final ? .finalMessage : .defaultMessage,
                     isComplete: final, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
}
