import Foundation
import IrohLib

/// How a device asks its Mac for a first-time Xcode pairing, on a connection of its own beside
/// the VPN's. The device sends the header. The Mac answers with one PairingOfferReply byte and,
/// when it offers, its descriptor, then opens a stream of PairingEvent lines. Once Apple's
/// pairing service on the device connects, the device sends one byte, the Mac connects to its
/// own pairing service and answers with one, and from there every byte is Apple's.
enum PairingRelayProtocol {
    static let alpn = Data("axe/pairing-relay/1".utf8)
    static let header = Data("axe-pairing-relay/1\n".utf8)

    enum Failure: Error {
        case refused, listenerStopped
    }

    static func receiveDescriptor(on stream: BiStream) async throws -> PairingDescriptor {
        let count = try PairingDescriptor.length(header: try await stream.recv().readExact(size: 4))
        return try PairingDescriptor.decode(try await stream.recv().readExact(size: UInt32(count)))
    }

    static func deadline(_ connection: Connection, seconds: Int) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            try? connection.close(errorCode: 1, reason: Data())
        }
    }
}
