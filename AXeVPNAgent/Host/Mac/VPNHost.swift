import CryptoKit
import Foundation
import IrohLib

private func note(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

private enum HostError: Error {
    case usage, identity, stackUnavailable, alreadyConnected
}

private let holdFirstOpenFlag = "--hold-first-open"

@main
struct VPNHost {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do {
            let args = CommandLine.arguments
            let holdFirstOpen = args.count == 4 && args[3] == holdFirstOpenFlag
            guard (args.count == 2 && args[1] == "id") ||
                    ((args.count == 3 || holdFirstOpen) && args[1] == "serve") else {
                throw HostError.usage
            }
            let secret = try identity()
            let id = try VPNLink.publicID(secret: secret)
            if args[1] == "id" { note(id); return }

            let device = try EndpointId.fromString(s: args[2])
            guard device.description == args[2], args[2] != id else { throw VPNLink.Failure.invalidPeer }
            let stack = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
                .deletingLastPathComponent().appendingPathComponent("axe-vpn-stack")
            guard FileManager.default.isExecutableFile(atPath: stack.path) else { throw HostError.stackUnavailable }

            note("mac \(id)")
            let endpoint = try await VPNLink.bind(secret: secret, server: true)
            let gate = Gate()
            let stops = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    Task {
                        await gate.stop()
                        try? await endpoint.close()
                        exit(0)
                    }
                }
                source.resume()
                return source
            }
            defer { stops.forEach { $0.cancel() } }
            await endpoint.online()
            note("online \(endpoint.addr().relayUrl() ?? "direct")")
            while let incoming = await endpoint.acceptNext() {
                Task {
                    do {
                        let connection = try await incoming.accept().connect()
                        defer { try? connection.close(errorCode: 0, reason: Data()) }
                        guard connection.remoteId() == device else { throw VPNLink.Failure.invalidPeer }
                        try await gate.run(connection, executable: stack, holdFirstOpen: holdFirstOpen)
                    } catch {
                        note("session-ended \(error)")
                    }
                }
            }
            throw VPNLink.Failure.disconnected
        } catch {
            FileHandle.standardError.write(Data("AXe VPN host: \(error)\nUsage: axe-vpn-host id | serve DEVICE_ID [\(holdFirstOpenFlag)]\n".utf8))
            exit(1)
        }
    }

    private static func identity() throws -> Data {
        let fm = FileManager.default
        // AXE_REMOTE_HOME names another folder, as it does for axe, which reads the same key.
        let given = ProcessInfo.processInfo.environment["AXE_REMOTE_HOME"] ?? ""
        let directory = given.hasPrefix("/")
            ? URL(fileURLWithPath: given, isDirectory: true).appendingPathComponent("VPN")
            : try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                         appropriateFor: nil, create: true).appendingPathComponent("AXe/VPN")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let key = directory.appendingPathComponent("host.key")
        if !fm.fileExists(atPath: key.path) {
            let secret = Curve25519.Signing.PrivateKey().rawRepresentation
            let old = umask(0o077)
            defer { umask(old) }
            try secret.write(to: key, options: .withoutOverwriting)
        }
        let info = try fm.attributesOfItem(atPath: key.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              info[.posixPermissions] as? Int == 0o600,
              info[.ownerAccountID] as? UInt32 == geteuid() else { throw HostError.identity }
        let secret = try Data(contentsOf: key)
        guard secret.count == 32 else { throw HostError.identity }
        return secret
    }
}

private actor Gate {
    private var current: Connection?
    private var stopping = false
    private var pairing = PairingReplies()

    func stop() async {
        stopping = true
        try? current?.close(errorCode: 0, reason: Data())
        while current != nil { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func run(_ connection: Connection, executable: URL, holdFirstOpen: Bool) async throws {
        guard !stopping, current == nil else { throw HostError.alreadyConnected }
        current = connection
        defer {
            current = nil
            pairing = PairingReplies()
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            try connection.close(errorCode: 1, reason: Data())
        }
        defer { deadline.cancel() }
        let stream = try await connection.acceptBi()
        guard try await stream.recv().readExact(size: 1) == Data([1]) else { throw VPNLink.Failure.refused }

        let directory = "/private/tmp/axe-vpn-\(UUID().uuidString)"
        let socket = directory + "/agent.sock"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { unlink(socket); rmdir(directory) }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = holdFirstOpen ? [socket, holdFirstOpenFlag] : [socket]
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { _ in try? connection.close(errorCode: 2, reason: Data()) }
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            note("disconnected")
        }
        for _ in 0..<100 {
            if !process.isRunning || FileManager.default.fileExists(atPath: socket) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard process.isRunning, FileManager.default.fileExists(atPath: socket) else { throw HostError.stackUnavailable }
        try await stream.send().writeAll(buf: Data([holdFirstOpen ? 2 : 1]))
        deadline.cancel()
        note("connected \(socket)")
        let sender = Task {
            do {
                while !Task.isCancelled {
                    let frame = try await nextFrame(output.fileHandleForReading)
                    pairing.observe(frame, fromPhone: false)
                    try await stream.send().writeAll(buf: frame)
                }
            } catch {
                try? connection.close(errorCode: 3, reason: Data())
            }
        }
        let keepAlive = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(10))
                try connection.sendDatagram(data: Data([0]))
            }
        }
        let reports = Task {
            while !Task.isCancelled {
                let bytes = try await connection.readDatagram()
                guard bytes.count <= 512, let line = String(data: bytes, encoding: .utf8),
                      line.hasPrefix("axe-service/1 "),
                      line.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
                else { continue }
                note("developer-service " + line.dropFirst("axe-service/1 ".count))
            }
        }
        defer { sender.cancel(); keepAlive.cancel(); reports.cancel() }
        if holdFirstOpen {
            // The phone needs the first outgoing TCP packet before it can report the hold.
            guard try await stream.recv().readExact(size: 1) == Data([2]) else { throw VPNLink.Failure.refused }
            note("opening-queued")
            guard try await stream.recv().readExact(size: 1) == Data([3]) else { throw VPNLink.Failure.refused }
            note("cellular-path-lost")
        }
        while true {
            let packet = try await VPNLink.receive(stream, fromPhone: true)
            pairing.observe(packet, fromPhone: true)
            try input.fileHandleForWriting.write(contentsOf: VPNLink.frame(packet))
        }
    }
}

/// Observe the last opening request per family, before the Mac TCP stack processes
/// the reply. Both directions have already passed VPNLink's peer and header checks.
private struct PairingReplies {
    private struct Opening {
        let clientPort: UInt16
        let expectedAck: UInt32
    }

    private var pending: [UInt8: Opening] = [:]
    private var previous: [UInt8: UInt8] = [:]

    mutating func observe(_ data: Data, fromPhone: Bool) {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            // Only the outbound frame still includes the two-byte length.
            let start = fromPhone ? 0 : 2
            let version = bytes[start] >> 4
            let tcp = start + (version == 4 ? 20 : 40)
            let flags = bytes[tcp + 13] & 0x17
            guard flags == 0x02 || flags == 0x12 || flags == 0x14 else { return }
            let source = bytes.loadUnaligned(fromByteOffset: tcp, as: UInt16.self).bigEndian
            let destination = bytes.loadUnaligned(fromByteOffset: tcp + 2, as: UInt16.self).bigEndian
            if !fromPhone {
                guard flags == 0x02, destination == 49152 else { return }
                let sequence = bytes.loadUnaligned(fromByteOffset: tcp + 4, as: UInt32.self).bigEndian
                pending[version] = Opening(clientPort: source, expectedAck: sequence &+ 1)
                return
            }
            guard source == 49152, flags == 0x12 || flags == 0x14,
                  let opening = pending[version], opening.clientPort == destination,
                  bytes.loadUnaligned(fromByteOffset: tcp + 8, as: UInt32.self).bigEndian == opening.expectedAck
            else { return }
            pending[version] = nil
            guard previous[version] != flags else { return }
            previous[version] = flags
            let reply = flags == 0x12 ? "SYN-ACK" : "RST-ACK"
            note("pairing-reply IPv\(version) 49152 \(reply)")
        }
    }
}

// Block only a dispatch worker while the userspace stack has no TCP traffic.
private func nextFrame(_ handle: FileHandle) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result {
                let header = handle.readData(ofLength: 2)
                let packet = handle.readData(ofLength: try VPNLink.length(header))
                guard VPNLink.permits(packet, fromPhone: false) else { throw VPNLink.Failure.invalidPacket }
                return header + packet
            })
        }
    }
}
