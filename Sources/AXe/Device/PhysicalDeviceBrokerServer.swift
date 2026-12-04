import Darwin
import Dispatch
import Foundation

/// A device's input service: one lease at a time, each running its operations on the device's owner.
@MainActor
enum PhysicalDeviceBrokerServer {
    private typealias Wire = PhysicalDeviceBrokerProtocol

    static func serve(udid: String, backend: PhysicalDeviceBrokerOwner) async throws {
        let task = Task { @MainActor in try await listen(udid: udid, backend: backend) }
        let signals = SignalObserver(signals: [SIGINT, SIGTERM]) { task.cancel() }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        signals.invalidate()
        try result.get()
    }

    private static func listen(udid: String, backend: PhysicalDeviceBrokerOwner) async throws {
        let endpoint = try Wire.endpoint(udid: udid)
        let build = try HIDBroker.BuildIdentity.current()
        let lifetime = try HIDBroker.acquireLifetimeLock(endpoint: endpoint)
        defer {
            _ = flock(lifetime, LOCK_UN)
            Darwin.close(lifetime)
        }
        try HIDBroker.removeOwnedSocket(endpoint)
        let listener = try PhysicalDeviceBrokerSocket(HIDBroker.makeListener(at: endpoint))
        let identity = try HIDBroker.socketIdentity(at: endpoint)
        defer { try? HIDBroker.removeOwnedSocket(endpoint, matching: identity) }

        var lastActivity = DispatchTime.now().uptimeNanoseconds
        var active: Task<Void, Never>?
        var reusable = true
        let result: Result<Void, Error>
        do {
            while !Task.isCancelled, reusable {
                let idle = DispatchTime.now().uptimeNanoseconds - lastActivity
                if active == nil, idle >= UInt64(Wire.leaseIdleMilliseconds) * 1_000_000 { break }
                guard let descriptor = try await PhysicalDeviceBrokerSocket.offMain({
                    try HIDBroker.acceptClient(listener.descriptor)
                }) else { continue }
                guard let socket = try? PhysicalDeviceBrokerSocket(descriptor),
                      (try? socket.verifiedPeerPID(executable: build.executable)) != nil else { continue }
                guard !Task.isCancelled, reusable else { break }
                let hello = HIDBroker.Hello(version: Wire.version, workerPID: getpid(), build: build, udid: udid,
                    failure: active == nil ? nil : HIDBroker.Failure(Wire.busy))
                if active != nil {
                    try? await write(hello, to: socket)
                    continue
                }
                active = Task { @MainActor in
                    reusable = await serveClient(socket, hello: hello, backend: backend)
                    lastActivity = DispatchTime.now().uptimeNanoseconds
                    active = nil
                }
            }
            result = .success(())
        } catch {
            result = .failure(error)
        }

        // Join the lease and release owned input before closing persistent device connections.
        active?.cancel()
        if let active { await active.value }
        await backend.shutdown()
        try result.get()
    }

    private static func serveClient(_ socket: PhysicalDeviceBrokerSocket, hello: HIDBroker.Hello,
                                    backend: PhysicalDeviceBrokerOwner) async -> Bool {
        var began = false
        do {
            try await write(hello, to: socket)
            let open = try await read(from: socket, timeout: Wire.frameTimeoutMilliseconds)
            guard case .open = open else { return true }
            began = true
            PhysicalDeviceTrace.note("lease.open")
            let begin = await runMonitored(on: socket) { try await PhysicalDeviceTrace.measure("lease.begin") { try await backend.begin() } }
            if case let .failure(error) = begin {
                let cleanup = await end(backend)
                try? await write(Wire.Response.opened(cleanup ?? HIDBroker.Failure(error)), to: socket)
                return cleanup == nil
            }
            try await write(Wire.Response.opened(nil), to: socket)

            while !Task.isCancelled {
                switch try await read(from: socket, timeout: Wire.leaseIdleMilliseconds) {
                case .open:
                    throw Wire.unavailable
                case .operation(let id, let operation):
                    let result = await runMonitored(on: socket, timeout: operation.timeoutMilliseconds) {
                        try operation.validate()
                        return try await backend.execute(operation)
                    }
                    let response: Wire.Response
                    switch result {
                    case .success(let value):
                        response = .value(id, value)
                    case .failure(let error):
                        response = .failed(id, HIDBroker.Failure(error))
                    }
                    try await write(response, to: socket)
                case .close:
                    let cleanup = await end(backend)
                    try? await write(Wire.Response.closed(cleanup), to: socket)
                    return cleanup == nil
                }
            }
        } catch {
            // An abandoned connection can leave input owned by this lease.
        }
        if began { return await end(backend) == nil }
        return true
    }

    private static func read(from socket: PhysicalDeviceBrokerSocket, timeout: Int) async throws -> Wire.Request {
        try await withTaskCancellationHandler {
            try await PhysicalDeviceBrokerSocket.offMain {
                try socket.read(Wire.Request.self, timeoutMilliseconds: timeout)
            }
        } onCancel: {
            socket.interrupt()
        }
    }

    private static func write(_ value: some Encodable & Sendable,
                              to socket: PhysicalDeviceBrokerSocket) async throws {
        try await PhysicalDeviceBrokerSocket.offMain {
            try socket.write(HIDBroker.frame(value))
        }
    }

    private static func end(_ backend: PhysicalDeviceBrokerOwner) async -> HIDBroker.Failure? {
        await Task.detached {
            do {
                try await backend.end()
                return nil
            } catch {
                return HIDBroker.Failure(error)
            }
        }.value
    }

    private static func runMonitored<T: Sendable>(
        on socket: PhysicalDeviceBrokerSocket, timeout: Int = Wire.operationTimeoutMilliseconds,
        _ work: @escaping @Sendable () async throws -> T
    ) async -> Result<T, Error> {
        let operation = Task { try await work() }
        let monitor = Task {
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout) * 1_000_000
            while !Task.isCancelled {
                let waiting = (try? await PhysicalDeviceBrokerSocket.offMain {
                    socket.peerIsWaiting(milliseconds: 50)
                }) == true
                if Task.isCancelled { return }
                guard waiting, DispatchTime.now().uptimeNanoseconds < deadline else {
                    socket.interrupt()
                    operation.cancel()
                    return
                }
            }
        }
        let result = await withTaskCancellationHandler {
            await operation.result
        } onCancel: {
            socket.interrupt()
            operation.cancel()
        }
        // The monitor checks cancellation again after poll. It cannot interrupt the
        // next request, and the current reply need not wait for the poll interval.
        monitor.cancel()
        return result
    }
}
