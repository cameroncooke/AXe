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
/// The bridge that started this host tells it things on its input, and the host ends when that
/// input closes: a bridge that has gone must not leave this Mac's VPN, or its pairing, open.
private let controlFlag = "--control"

@main
struct VPNHost {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do {
            let args = CommandLine.arguments
            let flags = Set(args.dropFirst(3))
            guard (args.count == 2 && args[1] == "id") ||
                    (args.count >= 3 && args.count == 3 + flags.count && args[1] == "serve"
                        && flags.isSubset(of: [holdFirstOpenFlag, controlFlag])) else {
                throw HostError.usage
            }
            let holdFirstOpen = flags.contains(holdFirstOpenFlag)
            let secret = try identity()
            let id = try VPNLink.publicID(secret: secret)
            if args[1] == "id" { note(id); return }

            let device = try EndpointId.fromString(s: args[2])
            guard device.description == args[2], args[2] != id else { throw VPNLink.Failure.invalidPeer }
            let folder = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent()
            let stack = folder.appendingPathComponent("axe-vpn-stack")
            guard FileManager.default.isExecutableFile(atPath: stack.path) else { throw HostError.stackUnavailable }

            note("mac \(id)")
            // First-time pairing needs the helper beside this host. Without it the VPN still
            // serves a device that Xcode already trusts.
            let helper = folder.appendingPathComponent("axe-pair-listen")
            let offer = FileManager.default.isExecutableFile(atPath: helper.path) && !holdFirstOpen
                ? PairingOffer(helper: helper, report: note) : nil
            let endpoint = try await VPNLink.bind(secret: secret, server: true,
                additionalALPNs: offer == nil ? [] : [PairingRelayProtocol.alpn])
            let gate = Gate(deviceRecord: { Task { await offer?.sawDeviceRecord() } },
                            sessionEnded: { Task { await offer?.withdraw() } })
            let end: @Sendable () -> Void = {
                Task {
                    await offer?.stop()
                    await gate.stop()
                    try? await endpoint.close()
                    exit(0)
                }
            }
            let stops = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler(handler: end)
                source.resume()
                return source
            }
            defer { stops.forEach { $0.cancel() } }
            if flags.contains(controlFlag) {
                FileHandle.standardInput.eachLine({ line in
                    // Xcode on this Mac trusts the device the bridge is for: "known" from a
                    // bridge started for that device, "settled" for the VPN session under way.
                    if line == "known" { Task { await offer?.settle(forGood: true) } }
                    if line == "settled" { Task { await offer?.settle() } }
                }, then: end)
            }
            await endpoint.online()
            note("online \(endpoint.addr().relayUrl() ?? "direct")")
            while let incoming = await endpoint.acceptNext() {
                Task {
                    do {
                        let connection = try await incoming.accept().connect()
                        defer { try? connection.close(errorCode: 0, reason: Data()) }
                        guard connection.remoteId() == device else { throw VPNLink.Failure.invalidPeer }
                        if connection.alpn() == PairingRelayProtocol.alpn {
                            // Only the device whose VPN is connected now may ask.
                            // It asks again in a moment when it asked before its VPN was up.
                            guard let offer, await gate.permitsPairing() else {
                                note("pair-relay refused")
                                return
                            }
                            await HostPairingRelay.run(connection, offer: offer, report: note)
                        } else {
                            guard connection.alpn() == VPNLink.alpn else { throw VPNLink.Failure.refused }
                            try await gate.run(connection, executable: stack, holdFirstOpen: holdFirstOpen)
                        }
                    } catch {
                        note("session-ended \(error)")
                    }
                }
            }
            throw VPNLink.Failure.disconnected
        } catch {
            FileHandle.standardError.write(Data("AXe VPN host: \(error)\nUsage: axe-vpn-host id | serve DEVICE_ID [\(holdFirstOpenFlag)] [\(controlFlag)]\n".utf8))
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

/// One stack owns the bridge socket and TCP state. Its lifetime can span several
/// authenticated QUIC connections from the same running packet tunnel.
private actor Gate {
    private let deviceRecord: @Sendable () -> Void
    private let sessionEnded: @Sendable () -> Void
    private var current: Connection?
    private var stream: BiStream?
    private var stack: Stack?
    private var token: Data?
    private var expiry: Task<Void, Never>?
    private var stopping = false
    private var pairing = PairingReplies()

    init(deviceRecord: @escaping @Sendable () -> Void, sessionEnded: @escaping @Sendable () -> Void) {
        self.deviceRecord = deviceRecord
        self.sessionEnded = sessionEnded
    }

    func permitsPairing() -> Bool {
        !stopping && current != nil && stack?.process.isRunning == true
    }

    func stop() {
        stopping = true
        endSession()
    }

    private func endSession() {
        expiry?.cancel()
        expiry = nil
        token = nil
        stream = nil
        try? current?.close(errorCode: 0, reason: Data())
        current = nil
        pairing = PairingReplies()
        if let stack {
            self.stack = nil
            stack.close()
            note("disconnected")
            // Only a device whose VPN is connected may pair: with it gone, so is the offer.
            sessionEnded()
        }
    }

    private func detach(_ connection: Connection) {
        guard current === connection else { return }
        current = nil
        stream = nil
        guard token != nil else {
            endSession()
            return
        }
        guard expiry == nil else { return }
        note("reconnecting")
        expiry = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !Task.isCancelled else { return }
            endSession()
        }
    }

    func run(_ connection: Connection, executable: URL, holdFirstOpen: Bool) async throws {
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            try connection.close(errorCode: 1, reason: Data())
        }
        defer { deadline.cancel() }
        let link = try await connection.acceptBi()
        let mode = try await link.recv().readExact(size: 1)
        let resume = mode == Data([3])
        if resume {
            let requested = try await link.recv().readExact(size: 36)
            guard !stopping, !holdFirstOpen, requested == token, stack?.process.isRunning == true else {
                try await link.send().writeAll(buf: Data([0]))
                throw VPNLink.Failure.refused
            }
            // The phone may detect the loss first. A stale reader must never
            // write to the replacement stream or tear down its session.
            try? current?.close(errorCode: 0, reason: Data())
            stream = nil
        } else {
            guard mode == Data([1]) else { throw VPNLink.Failure.refused }
            guard !stopping, current == nil else { throw HostError.alreadyConnected }
            endSession()
            stack = try Stack(executable: executable, holdFirstOpen: holdFirstOpen)
        }
        current = connection
        defer { detach(connection) }
        guard let stack else { throw HostError.stackUnavailable }
        if !resume {
            try await stack.waitForSocket()
            guard current === connection else { return }
        }
        try await link.send().writeAll(buf: Data([holdFirstOpen ? 2 : 1]))
        guard current === connection else { return }
        deadline.cancel()
        expiry?.cancel()
        expiry = nil
        stream = link
        if resume {
            note("resumed")
        } else {
            note("connected \(stack.socket)")
            Task { await sendPackets(from: stack) }
        }

        let keepAlive = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(10))
                guard current === connection else { return }
                do { try connection.sendDatagram(data: Data([0])) }
                catch { note("keepalive-failed") }
            }
        }
        let reports = Task {
            while !Task.isCancelled {
                let bytes = try await connection.readDatagram()
                guard current === connection else { return }
                report(bytes, canResume: !holdFirstOpen)
            }
        }
        // Someone building on this Mac may be waiting for the signing key of the device's owner,
        // whose app may be closed. The VPN is still connected then, so the device is told here,
        // and shows a notification. Said again while it stands, as one datagram can be lost, and
        // said to be over a few times for the same reason.
        let signing = Task {
            var told: String?
            var overLeft = 0
            while !Task.isCancelled {
                guard current === connection else { return }
                if let pending = SigningRequestFile.pendingID() {
                    try? connection.sendDatagram(data: SigningNotice.asking(id: pending, mac: Host.current().localizedName).datagram)
                    told = pending
                    overLeft = 3
                } else if let was = told {
                    try? connection.sendDatagram(data: SigningNotice.over(id: was).datagram)
                    overLeft -= 1
                    if overLeft == 0 { told = nil }
                }
                try await Task.sleep(for: .seconds(2))
            }
        }
        defer { keepAlive.cancel(); reports.cancel(); signing.cancel() }
        if holdFirstOpen {
            // The phone needs the first outgoing TCP packet before it can report the hold.
            guard try await link.recv().readExact(size: 1) == Data([2]) else { throw VPNLink.Failure.refused }
            note("opening-queued")
            guard try await link.recv().readExact(size: 1) == Data([3]) else { throw VPNLink.Failure.refused }
            note("cellular-path-lost")
        }
        while current === connection {
            let packet: Data
            do {
                packet = try await VPNLink.receive(link, fromPhone: true)
            } catch VPNLink.Failure.invalidPacket {
                if current === connection { endSession() }
                throw VPNLink.Failure.invalidPacket
            }
            guard current === connection else { return }
            pairing.observe(packet, fromPhone: true)
            try stack.input.fileHandleForWriting.write(contentsOf: VPNLink.frame(packet))
        }
    }

    private func report(_ bytes: Data, canResume: Bool) {
        guard bytes.count <= 512, let line = String(data: bytes, encoding: .utf8),
              line.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return }
        if bytes.starts(with: DeviceDiscoveryRecord.prefix) {
            guard (try? DeviceDiscoveryRecord.decode(bytes)) != nil else { return }
            deviceRecord()
            note("device-record " + line.dropFirst(DeviceDiscoveryRecord.prefix.count))
        } else if line.hasPrefix("axe-service/1 ") {
            note("developer-service " + line.dropFirst("axe-service/1 ".count))
        } else if canResume, line == "axe-stop/1" {
            endSession()
        } else if canResume, token == nil, line.hasPrefix("axe-resume/1 ") {
            let id = String(line.dropFirst("axe-resume/1 ".count))
            guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return }
            token = Data(id.utf8)
            note("resume-enabled")
        }
    }

    // Keep a single pipe reader across handoffs. Drop frames while offline;
    // the inner TCP sockets retransmit them without an unbounded packet queue.
    private func sendPackets(from source: Stack) async {
        do {
            while stack === source {
                let frame = try await nextFrame(source.output.fileHandleForReading)
                guard stack === source else { return }
                guard let current, let stream else { continue }
                pairing.observe(frame, fromPhone: false)
                do { try await stream.send().writeAll(buf: frame) }
                catch { try? current.close(errorCode: 3, reason: Data()) }
            }
        } catch {
            if stack === source { endSession() }
        }
    }
}

private final class Stack {
    let process = Process()
    let input = Pipe(), output = Pipe()
    private let directory = "/private/tmp/axe-vpn-\(UUID().uuidString)"
    var socket: String { directory + "/agent.sock" }

    init(executable: URL, holdFirstOpen: Bool) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        process.executableURL = executable
        process.arguments = holdFirstOpen ? [socket, holdFirstOpenFlag] : [socket]
        process.standardInput = input
        process.standardOutput = output
        do { try process.run() }
        catch {
            rmdir(directory)
            throw error
        }
    }

    func waitForSocket() async throws {
        for _ in 0..<100 {
            guard process.isRunning else { break }
            if FileManager.default.fileExists(atPath: socket) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw HostError.stackUnavailable
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        unlink(socket)
        rmdir(directory)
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

extension FileHandle {
    /// Calls `line` with each line read from here, and `then` once there is no more. On a
    /// thread of its own: the read blocks for as long as the other end stays open, and must not
    /// hold one of the few threads that run everything else on a small Mac (a virtual one has two).
    func eachLine(_ line: @escaping (String) -> Void, then: @escaping () -> Void) {
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = self.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    line(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...end)
                }
                // A line this long is nothing either side sends.
                if buffer.count > 4096 { buffer.removeAll() }
            }
            then()
        }
    }
}
