import Foundation
import Network

/// Checks only this device's loopback addresses at the Duo's last confirmed port.
/// A successful hello does not establish trust or open a development tunnel.
enum DeveloperServiceCheck {
    static func run() async -> String {
        async let path = networkPath()
        async let ipv4 = check(ipv6: false)
        async let ipv6 = check(ipv6: true)
        return await "\(path) · Local 49152 · IPv4 \(ipv4) · IPv6 \(ipv6)"
    }

    private static func networkPath() async -> String {
        let monitor = NWPathMonitor()
        let (updates, sink) = AsyncStream<NWPath>.makeStream(bufferingPolicy: .bufferingOldest(1))
        monitor.pathUpdateHandler = { sink.yield($0) }
        let queue = DispatchQueue(label: "AXe.serviceCheck.path")
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 1) { sink.finish() }
        defer { monitor.cancel(); sink.finish() }
        for await path in updates {
            guard path.status == .satisfied else { return "Offline" }
            var labels: [String] = []
            if path.usesInterfaceType(.wifi) { labels.append("Wi-Fi") }
            if path.usesInterfaceType(.cellular) { labels.append("Cellular") }
            if path.usesInterfaceType(.wiredEthernet) { labels.append("Ethernet") }
            if labels.isEmpty { labels.append("Other network") }
            labels.append(path.isExpensive ? "expensive" : "standard cost")
            if path.isConstrained { labels.append("Low Data Mode") }
            return labels.joined(separator: ", ")
        }
        return "Network unknown"
    }

    private static let marker = Data("RPPairing".utf8)
    private static let hello: Data = {
        // Same single host hello as experiments/remote-device/bridge.py. No verification follows.
        let body = Data(#"{"message": {"plain": {"_0": {"request": {"_0": {"handshake": {"_0": {"wireProtocolVersion": 26, "hostOptions": {"attemptPairVerify": true}}}}}}}}, "originatedBy": "host", "sequenceNumber": 0}"#.utf8)
        return marker + Data([UInt8(body.count >> 8), UInt8(truncatingIfNeeded: body.count)]) + body
    }()

    private enum Event {
        case ready, closed, timeout
        case failed(NWError)
        case header(Data), body(Data)
    }

    private static func check(ipv6: Bool) async -> String {
        let host: NWEndpoint.Host = ipv6 ? .ipv6(.loopback) : .ipv4(.loopback)
        let connection = NWConnection(host: host, port: 49152, using: .tcp)
        let (events, sink) = AsyncStream<Event>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: sink.yield(.ready)
            case .failed(let error), .waiting(let error): sink.yield(.failed(error))
            case .cancelled: sink.yield(.closed)
            default: break
            }
        }
        let queue = DispatchQueue(label: "AXe.serviceCheck.loopback")
        queue.asyncAfter(deadline: .now() + 4) { sink.yield(.timeout) }
        connection.start(queue: queue)
        defer { sink.finish(); connection.cancel() }

        func read(_ size: Int, header: Bool) {
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { data, _, _, error in
                if let data, data.count == size {
                    sink.yield(header ? .header(data) : .body(data))
                } else if let error {
                    sink.yield(.failed(error))
                } else {
                    sink.yield(.closed)
                }
            }
        }

        var prefix = "TCP "
        for await event in events {
            switch event {
            case .ready:
                prefix = "TCP open, "
                connection.send(content: hello, completion: .contentProcessed { error in
                    if let error { sink.yield(.failed(error)) }
                })
                read(marker.count + 2, header: true)
            case .header(let bytes):
                let size = bytes.suffix(2).reduce(0) { $0 * 256 + Int($1) }
                guard bytes.starts(with: marker), (1...8192).contains(size) else { return prefix + "invalid reply" }
                read(size, header: false)
            case .body(let body):
                guard let reply = try? JSONDecoder().decode(Reply.self, from: body) else {
                    return prefix + "invalid reply"
                }
                let info = reply.message.plain._0.response._1.handshake._0
                guard info.wireProtocolVersion == 26 else { return prefix + "unexpected version" }
                let allowed = info.deviceOptions.allowsIncomingTunnelConnections
                return prefix + "v26, incoming " + (allowed.map { $0 ? "yes" : "no" } ?? "unknown")
            case .failed(.posix(.ECONNREFUSED)): return prefix + "refused"
            case .failed(.posix(.ETIMEDOUT)), .timeout: return prefix + "timeout"
            case .failed(.posix(.ECONNRESET)), .closed: return prefix + "closed"
            case .failed: return prefix + "failed"
            }
        }
        return prefix + "cancelled"
    }

    private struct Reply: Decodable {
        let message: Message
        struct Message: Decodable { let plain: Plain }
        struct Plain: Decodable { let _0: Response }
        struct Response: Decodable { let response: Value }
        struct Value: Decodable { let _1: Handshake }
        struct Handshake: Decodable { let handshake: Result }
        struct Result: Decodable { let _0: Info }
        struct Info: Decodable {
            let wireProtocolVersion: Int
            let deviceOptions: Options
        }
        struct Options: Decodable { let allowsIncomingTunnelConnections: Bool? }
    }
}
