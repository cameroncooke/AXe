import Foundation
import IrohLib
import Network
import OSLog

/// First-time Xcode pairing with a Mac this device has never shared a network with. It asks the
/// Mac whether it can be paired with, and while it can, lists that Mac in this device's Settings ›
/// Privacy & Security › Developer Mode and carries Apple's own pairing to it, unread. A try that
/// fails or is abandoned is followed by another. Apple's services do the pairing and check its
/// code on both sides.
final class PhonePairingRelay: @unchecked Sendable {
    /// What to tell this device's owner.
    enum Notice: Equatable {
        /// The code the Mac made for the pairing under way, and the Mac's name.
        case code(String, mac: String?)
        /// There is no code to show any more.
        case cleared
    }

    private enum Outcome { case notNeeded, paired, unavailable, ended(listed: Bool) }
    private enum Failure: Error { case timeout }
    private enum ListenerEvent { case ready(UInt16), client(NWConnection), failed(Error) }

    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var connection: Connection?
    private var listener: NWListener?
    private var client: NWConnection?
    private var advert: LocalOnlyBonjourRegistrar?
    private var stopped = false
    private let notice: @Sendable (Notice) -> Void
    private let report: @Sendable (String) -> Void
    private let log = Logger(subsystem: "com.cameroncooke.axe.vpn", category: "pairing-relay")

    /// - Parameters:
    ///   - notice: the pairing code to show, and when to stop showing it.
    ///   - report: a line for the Mac's log, which is where anyone looks when this goes wrong.
    init(notice: @escaping @Sendable (Notice) -> Void, report: @escaping @Sendable (String) -> Void) {
        self.notice = notice
        self.report = report
    }

    func start(endpoint: Endpoint, hostID: String) {
        lock.withLock {
            guard task == nil, !stopped else { return }
            task = Task { await run(endpoint: endpoint, hostID: hostID) }
        }
    }

    func stop() {
        let running = lock.withLock {
            stopped = true
            defer { task = nil }
            return task
        }
        running?.cancel()
        release()
        notice(.cleared)
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    /// Ends what one try holds: its connection, its listener and the Mac's listing in Settings.
    private func release() {
        let held = lock.withLock {
            defer { (connection, listener, client, advert) = (nil, nil, nil, nil) }
            return (connection, listener, client, advert)
        }
        try? held.0?.close(errorCode: 0, reason: Data())
        held.1?.cancel()
        held.2?.cancel()
        held.3?.stop()
    }

    private func note(_ message: String) {
        // Within the Mac's limit for a line from this device, with nothing but plain text in it.
        let plain = message.unicodeScalars.map { (32...126).contains($0.value) ? String($0) : " " }.joined()
        let line = String(plain.prefix(200))
        log.notice("\(line, privacy: .public)")
        report("pair-relay \(line)")
    }

    private func run(endpoint: Endpoint, hostID: String) async {
        guard let peer = try? EndpointId.fromString(s: hostID) else { return }
        var listings = 0, refusals = 0, misses = 0
        var everListed = false
        while !Task.isCancelled, !isStopped {
            let outcome = await attempt(endpoint: endpoint, peer: peer)
            release()
            notice(.cleared)
            guard !Task.isCancelled, !isStopped else { return }
            let delay: Int
            switch outcome {
            case .paired:
                note("paired")
                return
            case .notNeeded:
                // Asked again after a try, this is how a pairing that worked is heard of when
                // the Mac's word that it did was lost on the way.
                note(everListed ? "paired" : "not-needed")
                return
            case .unavailable:
                refusals += 1
                note("unavailable")
                // The Mac said why in its own status. It may be able to later: Xcode installed,
                // or its pairing service started.
                guard refusals < 5 else { return }
                delay = 30
            case .ended(let listed):
                if listed {
                    (listings, misses, everListed) = (listings + 1, 0, true)
                    // Each listing lasts as long as the Mac allows, about ten minutes. After an
                    // hour of nobody pairing, the Mac stops being offered until the VPN is
                    // connected again: a Mac is not left open to pairing for good.
                    guard listings < 6 else {
                        note("gave-up")
                        return
                    }
                    delay = 2
                } else {
                    misses += 1
                    guard misses < 12 else {
                        note("gave-up")
                        return
                    }
                    delay = min(1 << min(misses, 5), 30)
                }
            }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    /// What the Mac said about the pairing under way, heard on a stream beside Apple's bytes.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var paired: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private func attempt(endpoint: Endpoint, peer: EndpointId) async -> Outcome {
        var listed = false
        let heard = Heard()
        do {
            let connection = try await connect(endpoint, to: peer)
            let accepted = lock.withLock {
                guard !stopped else { return false }
                self.connection = connection
                return true
            }
            guard accepted else {
                try? connection.close(errorCode: 0, reason: Data())
                return .ended(listed: false)
            }
            // The Mac may take a few seconds to tell a device Xcode already trusts from a new one.
            let deadline = PairingRelayProtocol.deadline(connection, seconds: 45)
            defer { deadline.cancel() }
            let stream = try await connection.openBi()
            try await stream.send().writeAll(buf: PairingRelayProtocol.header)
            let reply = try await stream.recv().readExact(size: 1)
            switch reply.first.flatMap(PairingOfferReply.init) {
            case .notNeeded: return .notNeeded
            case .unavailable: return .unavailable
            case .offered: break
            case nil: throw PairingRelayProtocol.Failure.refused
            }
            let descriptor = try await PairingRelayProtocol.receiveDescriptor(on: stream)
            deadline.cancel()

            let mac = descriptor.hostName
            let notice = self.notice
            let listening = Task {
                guard let lines = try? await connection.acceptUni() else { return }
                var buffer = Data()
                while let chunk = try? await lines.read(sizeLimit: 256), !chunk.isEmpty {
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                        buffer.removeSubrange(buffer.startIndex...newline)
                        // A try that has ended shows nothing more.
                        guard !Task.isCancelled else { return }
                        switch PairingEvent(line: line) {
                        case .code(let code): notice(.code(code, mac: mac))
                        case .paired:
                            heard.paired = true
                            notice(.cleared)
                        case .failed: notice(.cleared)
                        case nil: break
                        }
                    }
                    guard buffer.count <= PairingEvent.maximumLineLength else { return }
                }
            }
            defer { listening.cancel() }
            // The Mac closes this connection when what it offered ends. Nothing here would
            // otherwise notice while it waits for a tap in Settings.
            let watching = Task { [weak self] in
                _ = await connection.closed()
                self?.release()
            }
            defer { watching.cancel() }

            let tcp = try await waitForClient(descriptor) { listed = true }
            let ready = Task {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                tcp.cancel()
                try? connection.close(errorCode: 1, reason: Data())
            }
            defer { ready.cancel() }
            try await TCPBiStreamRelay.start(tcp, queue: DispatchQueue(label: "AXe.PairingClient"))
            try await stream.send().writeAll(buf: Data([1]))
            guard try await stream.recv().readExact(size: 1) == Data([1]) else {
                throw PairingRelayProtocol.Failure.refused
            }
            ready.cancel()
            note("connected")
            let counts = try await TCPBiStreamRelay.run(tcp: tcp, stream: stream, connection: connection)
            note("ended to-mac=\(counts.tcpToStream) from-mac=\(counts.streamToTCP)")
            // The Mac says how it went, then closes the connection.
            let limit = Task {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                try? connection.close(errorCode: 0, reason: Data())
            }
            await listening.value
            limit.cancel()
        } catch {
            if !Task.isCancelled, !isStopped { note("ended \(type(of: error))") }
        }
        return heard.paired ? .paired : .ended(listed: listed)
    }

    /// The library's own wait for a Mac that never answers is longer than anybody should.
    private func connect(_ endpoint: Endpoint, to peer: EndpointId) async throws -> Connection {
        let address = EndpointAddr(id: peer, relayUrl: VPNLink.relay, addresses: [])
        let claim = NSLock()
        var claimed = false
        func first() -> Bool {
            claim.withLock {
                defer { claimed = true }
                return !claimed
            }
        }
        let connection: Connection = try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    let connection = try await endpoint.connect(addr: address, alpn: PairingRelayProtocol.alpn)
                    if first() { continuation.resume(returning: connection) }
                    else { try? connection.close(errorCode: 0, reason: Data()) }
                } catch {
                    if first() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(20))
                if first() { continuation.resume(throwing: Failure.timeout) }
            }
        }
        guard connection.remoteId() == peer else {
            try? connection.close(errorCode: 1, reason: Data())
            throw VPNLink.Failure.invalidPeer
        }
        return connection
    }

    /// Listens on this device alone, lists the Mac in Settings at that address, and returns the
    /// connection Apple's pairing service makes when its owner taps the Mac there.
    private func waitForClient(_ descriptor: PairingDescriptor, listed: () -> Void) async throws -> NWConnection {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters, on: .any)
        let (events, sink) = AsyncStream<ListenerEvent>.makeStream()
        let accepted = lock.withLock {
            guard !stopped, connection != nil else { return false }
            self.listener = listener
            return true
        }
        guard accepted else { throw CancellationError() }
        listener.newConnectionHandler = { tcp in
            let accepted = self.lock.withLock {
                guard !self.stopped, self.client == nil, self.listener === listener else { return false }
                self.client = tcp
                return true
            }
            guard accepted else { tcp.cancel(); return }
            sink.yield(.client(tcp))
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let port = listener.port { sink.yield(.ready(port.rawValue)) }
            case .failed(let error):
                sink.yield(.failed(error))
            case .cancelled:
                listener.newConnectionHandler = nil
                listener.stateUpdateHandler = nil
                sink.finish()
            default:
                break
            }
        }
        listener.start(queue: DispatchQueue(label: "AXe.PairingListener"))
        defer { listener.cancel(); sink.finish() }
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .ready(let port):
                let advert = LocalOnlyBonjourRegistrar(name: descriptor.name, serviceType: descriptor.type,
                                                      txtRecord: descriptor.txt, port: port)
                let registered = lock.withLock {
                    guard !stopped, self.listener === listener else { return false }
                    self.advert = advert
                    return true
                }
                guard registered else { throw CancellationError() }
                try advert.start()
                var state = advert.state()
                for _ in 0..<50 where !(state.addressRegistered && state.serviceRegistered) {
                    if let error = state.error { throw LocalOnlyBonjourRegistrar.Failure.dns(error) }
                    try await Task.sleep(for: .milliseconds(100))
                    state = advert.state()
                }
                guard state.addressRegistered && state.serviceRegistered else {
                    note("not-listed address=\(state.addressRegistered) service=\(state.serviceRegistered)")
                    throw PairingRelayProtocol.Failure.listenerStopped
                }
                note("listed")
                listed()
            case .client(let tcp):
                // The Mac stays listed until the pairing's connection ends: Settings looks for
                // it again part of the way through.
                note("tapped")
                return tcp
            case .failed(let error):
                throw error
            }
        }
        throw PairingRelayProtocol.Failure.listenerStopped
    }
}
