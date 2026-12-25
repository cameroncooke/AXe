import Foundation
import IrohLib
import Network

/// One device asking this Mac for a first-time pairing. The destination is this Mac's own
/// pairing service and nothing else: the device cannot choose where its bytes go.
enum HostPairingRelay {
    static func run(_ connection: Connection, offer: PairingOffer, report: @escaping @Sendable (String) -> Void) async {
        // A device asks once at a time; a second asking overlaps the first only while it reconnects.
        guard await offer.attach() else {
            try? connection.close(errorCode: 1, reason: Data())
            return
        }
        do {
            try await serve(connection, offer: offer, report: report)
        } catch {
            report("pair-relay ended \(error)")
        }
        try? connection.close(errorCode: 0, reason: Data())
        await offer.detach()
    }

    private static func serve(_ connection: Connection, offer: PairingOffer,
                              report: @escaping @Sendable (String) -> Void) async throws {
        // Long enough for the wait that tells a device Xcode already trusts from a new one.
        let deadline = PairingRelayProtocol.deadline(connection, seconds: 40)
        defer { deadline.cancel() }
        let stream = try await connection.acceptBi()
        guard try await stream.recv().readExact(size: UInt32(PairingRelayProtocol.header.count))
                == PairingRelayProtocol.header else { throw PairingRelayProtocol.Failure.refused }
        let offered: PairingOffer.Offer?
        do {
            offered = try await offer.offer()
        } catch PairingOffer.Failure.withdrawn {
            // The device's VPN went while it asked. It asks again when it is back.
            return
        } catch {
            report("pair-unavailable \(reason(error))")
            try await answer(.unavailable, on: stream)
            return
        }
        guard let offered else {
            try await answer(.notNeeded, on: stream)
            return
        }
        try await stream.send().writeAll(buf: Data([PairingOfferReply.offered.rawValue]) + offered.descriptor.framed())
        report("pair-relay offered")

        // The code and the outcome, in order. When what is on offer ends, so does this
        // connection: the device asks again and is told what there is now.
        let (id, events) = await offer.events()
        defer { Task { await offer.forget(id) } }
        // Still inside the first deadline: a device that never lets the stream open is not
        // waited for.
        let lines = try await connection.openUni()
        deadline.cancel()
        let telling = Task {
            for await event in events {
                try? await lines.writeAll(buf: Data((event.line + "\n").utf8))
            }
            try? await lines.finish()
            // Apple's last bytes may still be on their way to the device.
            try? await Task.sleep(for: .seconds(3))
            try? connection.close(errorCode: 0, reason: Data())
        }
        defer { telling.cancel() }

        // Until somebody taps this Mac in the device's Settings there is nothing to carry.
        let waiting = PairingRelayProtocol.deadline(connection, seconds: 660)
        defer { waiting.cancel() }
        guard try await stream.recv().readExact(size: 1) == Data([1]) else {
            throw PairingRelayProtocol.Failure.refused
        }
        waiting.cancel()
        let tcp = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: offered.port)!, using: .tcp)
        defer { tcp.cancel() }
        let connecting = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            tcp.cancel()
        }
        defer { connecting.cancel() }
        try await TCPBiStreamRelay.start(tcp, queue: DispatchQueue(label: "AXe.PairingHost"))
        connecting.cancel()
        try await stream.send().writeAll(buf: Data([1]))
        report("pair-relay connected")
        await offer.tryBegan()
        // However this ends, the try is over once Apple's service has had its say below.
        defer { Task { await offer.tryEnded() } }
        // Apple's exchange takes seconds, and a person types the code within a minute or two.
        let carrying = PairingRelayProtocol.deadline(connection, seconds: 600)
        do {
            let counts = try await TCPBiStreamRelay.run(tcp: tcp, stream: stream, connection: connection)
            report("pair-relay ended to-phone=\(counts.tcpToStream) from-phone=\(counts.streamToTCP)")
        } catch {
            report("pair-relay ended \(error)")
        }
        carrying.cancel()
        // Apple's service says how it went a moment after its connection closes, and the
        // device is told before this connection does.
        let limit = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            telling.cancel()
        }
        await telling.value
        limit.cancel()
    }

    private static func answer(_ reply: PairingOfferReply, on stream: BiStream) async throws {
        try await stream.send().writeAll(buf: Data([reply.rawValue]))
        try await stream.send().finish()
        // Give the byte time to leave before the connection is closed behind it.
        try? await Task.sleep(for: .milliseconds(500))
    }

    private static func reason(_ error: Error) -> String {
        if case PairingOffer.Failure.unavailable(let text) = error { return text }
        return "Pairing could not start."
    }
}
