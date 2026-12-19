import Foundation
import Network
import IrohLib
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lock = NSLock()
    private var endpoint: Endpoint?
    private var active: Connection?
    private var serviceObservation: Task<Void, Never>?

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
                if !holdOpening && Bundle.main.bundleIdentifier == "com.cameroncooke.axevpnagent.tunnel" {
                    serviceObservation = Task { await Self.observeService(connection) }
                }
            }
            Task { await receive(connection, stream, holdOpening: holdOpening) }
        } catch {
            await shutdown(local)
            throw error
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
    private func readNext(_ connection: Connection, _ stream: BiStream) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self, self.isActive(connection) else { return }
            Task {
                do {
                    var batch = Data()
                    for (packet, family) in zip(packets, families)
                    where VPNLink.permittedFamily(packet, fromPhone: true) == family.int32Value {
                        batch.append(VPNLink.frame(packet))
                    }
                    if !batch.isEmpty { try await stream.send().writeAll(buf: batch) }
                    if self.isActive(connection) { self.readNext(connection, stream) }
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
            if !waiting { readNext(connection, stream) }
            while isActive(connection) {
                let (packet, family) = try await VPNLink.receivePacket(stream, fromPhone: false)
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
                    readNext(connection, stream)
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
        let local = lock.withLock { () -> Endpoint? in
            guard active === connection else { return nil }
            active = nil
            return endpoint
        }
        guard let local else { return }
        cancelTunnelWithError(error)
        Task { await shutdown(local) }
    }

    private func shutdown(_ local: Endpoint) async {
        lock.withLock {
            if endpoint === local {
                serviceObservation?.cancel()
                serviceObservation = nil
                endpoint = nil
                active = nil
            }
        }
        try? await local.close()
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        if let local = lock.withLock({ endpoint }) { await shutdown(local) }
    }
}
