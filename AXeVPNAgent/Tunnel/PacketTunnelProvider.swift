import Foundation
import Network
import IrohLib
import NetworkExtension
import OSLog

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lock = NSLock()
    private var endpoint: Endpoint?
    private var active: Connection?
    private var outgoing: BiStream?
    private var serviceObservation: Task<Void, Never>?
    private var recovery: Task<Void, Never>?
    private var resumeID: UUID?
    /// First-time Xcode pairing, while the Mac says it has it and until this device is paired.
    private var pairingRelay: PhonePairingRelay?
    private var deviceDiscovery: PhoneDeviceDiscovery?
    private let log = Logger(subsystem: "com.cameroncooke.axe.vpn", category: "tunnel")

    override func startTunnel(options: [String: NSObject]?) async throws {
        guard let config = protocolConfiguration as? NETunnelProviderProtocol,
              let hostID = config.providerConfiguration?["hostID"] as? String else {
            throw VPNLink.Failure.invalidPeer
        }
        let local = try await VPNLink.bind(secret: AgentIdentity.loadOrCreate(), server: false)
        lock.withLock { endpoint = local }
        let deadline = Task {
            try await Task.sleep(for: .seconds(20))
            try? await local.close()
        }
        defer { deadline.cancel() }
        do {
            let (connection, stream, holdOpening) = try await VPNLink.connect(local, to: hostID)
            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: VPNLink.host)
            // Put the peers on-link, but request routes only to the paired Mac.
            let ipv4 = NEIPv4Settings(addresses: [VPNLink.phone], subnetMasks: ["255.255.255.252"])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: VPNLink.host, subnetMask: "255.255.255.255")]
            settings.ipv4Settings = ipv4
            let ipv6 = NEIPv6Settings(addresses: [VPNLink.phone6], networkPrefixLengths: [64])
            ipv6.includedRoutes = [NEIPv6Route(destinationAddress: VPNLink.host6, networkPrefixLength: 128)]
            settings.ipv6Settings = ipv6
            settings.mtu = NSNumber(value: VPNLink.mtu)
            try await setTunnelNetworkSettings(settings)
            try lock.withLock {
                guard endpoint === local else { throw VPNLink.Failure.disconnected }
                active = connection
                outgoing = stream
                if !holdOpening && Bundle.main.bundleIdentifier == "com.cameroncooke.axevpnagent.tunnel" {
                    serviceObservation = Task { await Self.observeService(connection) }
                } else if !holdOpening {
                    let token = UUID()
                    resumeID = token
                    serviceObservation = Task { await observeLink(connection, token: token, hostID: hostID) }
                }
            }
            log.notice("Connected")
            if !holdOpening { startPairingRelay(local, hostID: hostID, link: connection) }
            if !holdOpening { startDeviceDiscovery(local, link: connection) }
            if !holdOpening { readNext(local) }
            Task { await receive(connection, stream, holdOpening: holdOpening) }
        } catch {
            await shutdown(local)
            throw error
        }
    }

    private func startPairingRelay(_ local: Endpoint, hostID: String, link: Connection) {
        guard let config = protocolConfiguration as? NETunnelProviderProtocol,
              config.providerConfiguration?["pairAdvertise"] as? String == "1" else { return }
        let relay = PhonePairingRelay(notice: PairingCodeNotice.show) { [weak link] message in
            try? link?.sendDatagram(data: Data("axe-service/1 \(message)".utf8))
        }
        let accepted = lock.withLock {
            guard endpoint === local, active === link else { return false }
            pairingRelay = relay
            return true
        }
        if accepted { relay.start(endpoint: local, hostID: hostID) }
    }

    private func startDeviceDiscovery(_ local: Endpoint, link: Connection) {
        guard let config = protocolConfiguration as? NETunnelProviderProtocol,
              config.providerConfiguration?["deviceDiscovery"] as? String == "1" else { return }
        let log = self.log
        let discovery = PhoneDeviceDiscovery(record: { [weak link] record in
            guard let bytes = try? record.datagram() else { return }
            try? link?.sendDatagram(data: bytes)
        }, diagnostic: { [weak link] message in
            log.notice("\(message, privacy: .public)")
            try? link?.sendDatagram(data: Data("axe-service/1 \(message)".utf8))
        })
        let accepted = lock.withLock {
            guard endpoint === local, active === link else { return false }
            deviceDiscovery = discovery
            return true
        }
        if accepted { discovery.start() }
    }

    /// How often the Mac is told again what network this device is on. The Mac stops going by
    /// a report after four of these (PATH_NEWS in bridge.py).
    private static let pathRepeat: TimeInterval = 5

    // Only the running provider can resume. A new start must use a new TCP stack.
    // Repeat the registration because a QUIC datagram can be lost.
    private func observeLink(_ connection: Connection, token: UUID, hostID: String) async {
        // "mobile" is whether this device has mobile data to fall back on at all, which the path
        // in use does not say while it is Wi-Fi. A Mac must not ask a device without it to
        // turn Wi-Fi off: that leaves it with no network.
        let monitor = NWPathMonitor()
        let mobile = NWPathMonitor(requiredInterfaceType: .cellular)
        let seen = LinkPath()
        let say = { [weak self] (news: Bool) in
            guard let self, self.isActive(connection), let path = seen.path, let mobile = seen.mobile else { return }
            let state = "online=\(path.status == .satisfied) wifi=\(path.usesInterfaceType(.wifi)) cellular=\(path.usesInterfaceType(.cellular)) mobile=\(mobile)"
            if news { self.log.notice("Path \(state, privacy: .public)") }
            try? connection.sendDatagram(data: Data("axe-service/1 path \(state)".utf8))
        }
        monitor.pathUpdateHandler = { path in
            seen.path = path
            say(true)
        }
        mobile.pathUpdateHandler = { path in
            seen.mobile = path.status == .satisfied
            say(true)
        }
        // One queue for all three, so what was seen is read and written in turn.
        let queue = DispatchQueue(label: "AXeVPN.path")
        monitor.start(queue: queue)
        mobile.start(queue: queue)
        // A report is one datagram, and one that is lost is not sent again by the link. The Mac
        // goes by the last it heard, so without this a device that had joined a Wi-Fi network
        // could go on being asked to. Said again every few seconds, and the Mac takes a report
        // it has not heard for a while as not knowing.
        let again = DispatchSource.makeTimerSource(queue: queue)
        again.schedule(deadline: .now() + Self.pathRepeat, repeating: Self.pathRepeat)
        again.setEventHandler { say(false) }
        again.resume()
        defer {
            monitor.cancel()
            mobile.cancel()
            again.cancel()
        }
        for delay in [1, 4, 15] {
            guard !Task.isCancelled, isActive(connection) else { return }
            try? connection.sendDatagram(data: Data("axe-resume/1 \(token.uuidString)".utf8))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        // The Mac's keepalives, read so they do not pile up while the path monitor runs, and
        // among them its word that someone there waits for this device's owner.
        while !Task.isCancelled {
            guard let bytes = try? await connection.readDatagram() else { return }
            if let notice = SigningNotice(datagram: bytes) { SigningRequestNotice.heard(notice, hostID: hostID) }
        }
    }

    // A path change can affect the Apple service without ending the VPN.
    private static func observeService(_ connection: Connection) async {
        let monitor = NWPathMonitor()
        let (paths, sink) = AsyncStream<[Bool]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            sink.yield([path.usesInterfaceType(.wifi), path.usesInterfaceType(.cellular),
                        path.isExpensive, path.isConstrained])
        }
        monitor.start(queue: DispatchQueue(label: "AXeVPN.service"))
        defer {
            monitor.cancel()
            sink.finish()
        }
        var previous: [Bool]?
        for await state in paths {
            guard !Task.isCancelled else { return }
            guard previous != state else { continue }
            previous = state
            do {
                try await Task.sleep(for: .seconds(1))
                let result = await DeveloperServiceCheck.run()
                try Task.checkCancellation()
                try connection.sendDatagram(data: Data("axe-service/1 \(result)".utf8))
            } catch {
                // A diagnostic failure must never interrupt developer traffic.
                if Task.isCancelled { return }
            }
        }
    }

    // Read another batch only when the QUIC stream has accepted the previous one.
    private func readNext(_ local: Endpoint) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self else { return }
            Task {
                // One outstanding read per provider, even across stream replacement.
                // During a gap the inner TCP connections will retransmit lost packets.
                let (current, connection, stream) = self.lock.withLock {
                    (self.endpoint === local, self.active, self.outgoing)
                }
                guard current else { return }
                defer {
                    if self.lock.withLock({ self.endpoint === local }) { self.readNext(local) }
                }
                guard let connection, let stream else { return }
                do {
                    var batch = Data()
                    for (packet, family) in zip(packets, families)
                    where VPNLink.permittedFamily(packet, fromPhone: true) == family.int32Value {
                        batch.append(VPNLink.frame(packet))
                    }
                    if !batch.isEmpty { try await stream.send().writeAll(buf: batch) }
                } catch {
                    self.failed(connection, error)
                }
            }
        }
    }

    // The standalone developer experiment holds one genuine TCP opening packet.
    // It never changes cellular settings or creates a connection on the user's behalf.
    private func waitForCellularLoss(_ stream: BiStream) async throws {
        let monitor = NWPathMonitor(requiredInterfaceType: .cellular)
        let (updates, sink) = AsyncStream<Bool>.makeStream()
        monitor.pathUpdateHandler = { sink.yield($0.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "AXeVPN.cellular"))
        let deadline = Task {
            try await Task.sleep(for: .seconds(40))
            sink.finish()
        }
        defer {
            monitor.cancel()
            deadline.cancel()
            sink.finish()
        }
        var wasOnline = false
        for await online in updates {
            if online && !wasOnline {
                wasOnline = true
                try await stream.send().writeAll(buf: Data([2]))
            } else if wasOnline && !online {
                try await Task.sleep(for: .milliseconds(650))
                return
            }
        }
        throw VPNLink.Failure.disconnected
    }

    private func receive(_ connection: Connection, _ stream: BiStream, holdOpening: Bool) async {
        do {
            var waiting = holdOpening
            while isActive(connection) {
                let (packet, family) = try await VPNLink.receivePacket(stream, fromPhone: false)
                guard isActive(connection) else { return }
                if waiting {
                    let tcp = family == AF_INET ? 20 : 40
                    guard packet[tcp + 13] & 0x17 == 0x02 else { throw VPNLink.Failure.invalidPacket }
                    try await waitForCellularLoss(stream)
                    guard isActive(connection) else { return }
                }
                guard packetFlow.writePackets([packet], withProtocols: [NSNumber(value: family)]) else {
                    throw VPNLink.Failure.disconnected
                }
                if waiting {
                    waiting = false
                    try await stream.send().writeAll(buf: Data([3]))
                    if let local = lock.withLock({ endpoint }) { readNext(local) }
                }
            }
        } catch {
            failed(connection, error)
        }
    }

    private func isActive(_ connection: Connection) -> Bool {
        lock.withLock { active === connection }
    }

    private func failed(_ connection: Connection, _ error: Error) {
        lock.withLock {
            guard active === connection, let local = endpoint else { return }
            let failure = (error as? IrohError).map { String(describing: $0.kind()) } ?? String(describing: type(of: error))
            log.error("Link ended: \(failure, privacy: .public)")
            pairingRelay?.stop()
            pairingRelay = nil
            deviceDiscovery?.stop()
            deviceDiscovery = nil
            active = nil
            outgoing = nil
            serviceObservation?.cancel()
            serviceObservation = nil
            try? connection.close(errorCode: 3, reason: Data())
            guard error is IrohError, let token = resumeID,
                  let config = protocolConfiguration as? NETunnelProviderProtocol,
                  let hostID = config.providerConfiguration?["hostID"] as? String else {
                cancelTunnelWithError(error)
                Task { await shutdown(local) }
                return
            }
            reasserting = true
            recovery = Task { await reconnect(local, hostID: hostID, token: token) }
        }
    }

    /// Returns once this device has a network to try on: at once when it has one now.
    private static func online() async {
        let monitor = NWPathMonitor()
        let (updates, sink) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { sink.yield($0.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "AXeVPN.online"))
        defer {
            monitor.cancel()
            sink.finish()
        }
        for await up in updates where up { return }
    }

    private func reconnect(_ local: Endpoint, hostID: String, token: UUID) async {
        let lost = ContinuousClock.now
        // The 90 seconds are spent only while there is a network to try on. With none (Wi-Fi
        // off on a device without mobile data, a tunnel, a walk between two networks) the VPN
        // stays on, waits, and carries on when there is one: turning itself off there would
        // leave somebody to find out later and connect by hand.
        var spent = Duration.zero
        var resume = true
        var delay = 1
        while !Task.isCancelled && spent < .seconds(90) {
            await Self.online()
            guard !Task.isCancelled else { return }
            let began = ContinuousClock.now
            let left = Duration.seconds(90) - spent
            // A connection attempt that never returns is ended by closing the endpoint.
            let deadline = Task { [weak self] in
                try await Task.sleep(for: left)
                guard let self else { return }
                let expired = self.lock.withLock {
                    self.endpoint === local && self.active == nil && !Task.isCancelled
                }
                if expired { try? await local.close() }
            }
            defer { deadline.cancel() }
            do {
                let (connection, stream, _) = try await VPNLink.connect(local, to: hostID, resuming: resume ? token : nil)
                deadline.cancel()
                let accepted = lock.withLock {
                    guard endpoint === local, !Task.isCancelled else { return false }
                    active = connection
                    outgoing = stream
                    recovery = nil
                    reasserting = false
                    serviceObservation = Task { await observeLink(connection, token: token, hostID: hostID) }
                    return true
                }
                guard accepted else {
                    try? connection.close(errorCode: 0, reason: Data())
                    return
                }
                log.notice("Reconnected, resumed=\(resume, privacy: .public)")
                startPairingRelay(local, hostID: hostID, link: connection)
                startDeviceDiscovery(local, link: connection)
                Task { await receive(connection, stream, holdOpening: false) }
                return
            } catch {
                // Old hosts reject a resume. A new VPN can restore reachability,
                // but it cannot restore the previous Xcode sockets.
                if case VPNLink.Failure.refused = error { resume = false }
                if let failure = error as? IrohError, failure.isKind(kind: .stream) { resume = false }
                if lost.duration(to: .now) >= .seconds(30) { resume = false }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 8)
                spent += began.duration(to: .now)
            }
        }
        guard !Task.isCancelled, lock.withLock({ endpoint === local }) else { return }
        log.error("Recovery timed out")
        cancelTunnelWithError(VPNLink.Failure.disconnected)
        await shutdown(local)
    }

    private func shutdown(_ local: Endpoint) async {
        lock.withLock {
            if endpoint === local {
                pairingRelay?.stop()
                pairingRelay = nil
                deviceDiscovery?.stop()
                deviceDiscovery = nil
                serviceObservation?.cancel()
                serviceObservation = nil
                recovery?.cancel()
                recovery = nil
                resumeID = nil
                outgoing = nil
                endpoint = nil
                active = nil
            }
        }
        try? await local.close()
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        log.notice("Stop reason=\(reason.rawValue, privacy: .public)")
        lock.withLock {
            if resumeID != nil { try? active?.sendDatagram(data: Data("axe-stop/1".utf8)) }
        }
        if let local = lock.withLock({ endpoint }) { await shutdown(local) }
    }

    override func sleep() async {
        log.notice("Sleep")
        reportPower("sleep")
    }

    override func wake() {
        log.notice("Wake")
        reportPower("wake")
    }

    private func reportPower(_ state: String) {
        let connection = lock.withLock { resumeID == nil ? nil : active }
        try? connection?.sendDatagram(data: Data("axe-service/1 \(state)".utf8))
    }
}

/// What the path monitors of one link last saw. Read and written on their one queue.
private final class LinkPath: @unchecked Sendable {
    var path: Network.NWPath?
    var mobile: Bool?
}
