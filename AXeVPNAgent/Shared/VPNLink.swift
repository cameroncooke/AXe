import Darwin
import Foundation
import IrohLib
import struct Network.IPv6Address

/// A dedicated QUIC protocol and identities, independent of Mirror viewer access.
enum VPNLink {
    static let alpn = Data("axe/vpn/1".utf8)
    static let relay = "https://eu1.relay.axe-cli.com"
    static let host = "10.78.69.1"
    static let phone = "10.78.69.2"
    static let host6 = "fd78:6178:6500::1"
    static let phone6 = "fd78:6178:6500::2"
    private static let host6Bytes = IPv6Address(host6)?.rawValue
    private static let phone6Bytes = IPv6Address(phone6)?.rawValue
    static let mtu = 1280

    enum Failure: Error { case invalidPeer, invalidPacket, refused, disconnected }

    static func publicID(secret: Data) throws -> String {
        try SecretKey.fromBytes(bytes: secret).public().description
    }

    private final class VPNPreset: Preset {
        let mode: RelayMode
        init() throws { mode = try RelayMode.customFromUrls(urls: [VPNLink.relay]) }
        func apply(builder: EndpointBuilder) {
            builder.applyMinimal()
            builder.relayMode(mode: mode)
        }
    }

    static func bind(secret: Data, server: Bool, additionalALPNs: [Data] = []) async throws -> Endpoint {
        try await Endpoint.bind(options: EndpointOptions(
            preset: VPNPreset(), secretKey: secret, alpns: server ? [alpn] + additionalALPNs : []))
    }

    static func connect(_ endpoint: Endpoint, to id: String, resuming token: UUID? = nil) async throws -> (Connection, BiStream, Bool) {
        let peer = try EndpointId.fromString(s: id)
        let address = EndpointAddr(id: peer, relayUrl: relay, addresses: [])
        let connection = try await endpoint.connect(addr: address, alpn: alpn)
        guard connection.remoteId() == peer else { throw Failure.invalidPeer }
        let stream = try await connection.openBi()
        // A normal start always uses the original handshake. A resume belongs to one
        // running packet tunnel and can only reuse its own TCP stack on the Mac.
        let request = token.map { Data([3]) + Data($0.uuidString.utf8) } ?? Data([1])
        try await stream.send().writeAll(buf: request)
        let mode = try await stream.recv().readExact(size: 1)
        if mode == Data([1]) { return (connection, stream, false) }
        guard token == nil, mode == Data([2]), Bundle.main.bundleIdentifier == "com.cameroncooke.axevpnagent.tunnel"
        else { throw Failure.refused }
        return (connection, stream, true)
    }

    // Only TCP between these two addresses may cross the link.
    static func length(_ header: Data) throws -> Int {
        guard header.count == 2 else { throw Failure.disconnected }
        let size = header.reduce(0) { $0 * 256 + Int($1) }
        guard (40...mtu).contains(size) else { throw Failure.invalidPacket }
        return size
    }

    static func permits(_ packet: Data, fromPhone: Bool) -> Bool {
        permittedFamily(packet, fromPhone: fromPhone) != nil
    }

    // Accept a fixed IP header followed directly by TCP. No fragments or extension headers.
    static func permittedFamily(_ packet: Data, fromPhone: Bool) -> Int32? {
        guard (40...mtu).contains(packet.count) else { return nil }
        return packet.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Int32? in
            let family: Int32
            let tcpOffset: Int
            switch p[0] >> 4 {
            case 4:
                guard p[0] == 0x45, Int(p[2]) * 256 + Int(p[3]) == p.count,
                      p[6] & 0xbf == 0, p[7] == 0, p[9] == 6,
                      p[12] == 10, p[13] == 78, p[14] == 69, p[15] == (fromPhone ? 2 : 1),
                      p[16] == 10, p[17] == 78, p[18] == 69, p[19] == (fromPhone ? 1 : 2)
                else { return nil }
                family = AF_INET
                tcpOffset = 20
            case 6:
                guard p.count >= 60, Int(p[4]) * 256 + Int(p[5]) == p.count - 40,
                      p[6] == 6, let phone6Bytes, let host6Bytes,
                      p[8..<24].elementsEqual(fromPhone ? phone6Bytes : host6Bytes),
                      p[24..<40].elementsEqual(fromPhone ? host6Bytes : phone6Bytes)
                else { return nil }
                family = AF_INET6
                tcpOffset = 40
            default:
                return nil
            }
            let tcpHeaderSize = Int(p[tcpOffset + 12] >> 4) * 4
            guard tcpHeaderSize >= 20, tcpOffset + tcpHeaderSize <= p.count else { return nil }
            return family
        }
    }

    static func receive(_ stream: BiStream, fromPhone: Bool) async throws -> Data {
        try await receivePacket(stream, fromPhone: fromPhone).packet
    }

    static func receivePacket(_ stream: BiStream, fromPhone: Bool) async throws -> (packet: Data, family: Int32) {
        let input = stream.recv()
        let size = try length(await input.readExact(size: 2))
        let packet = try await input.readExact(size: UInt32(size))
        guard let family = permittedFamily(packet, fromPhone: fromPhone) else { throw Failure.invalidPacket }
        return (packet, family)
    }

    static func frame(_ packet: Data) -> Data {
        Data([UInt8(packet.count >> 8), UInt8(truncatingIfNeeded: packet.count)]) + packet
    }
}
