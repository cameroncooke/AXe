// axe-vpn-device-standin: plays the device's side of the Developer VPN from a Mac, for
// check-pairing.sh. It connects to a VPN host as a device would and runs the same first-time
// pairing code the device runs, so that everything around Apple's own pairing can be checked
// with no device in hand: asking, the listing, the connection through to the Mac's pairing
// service, the code's path back, trying again, and being told nothing is needed.
//
//   axe-vpn-device-standin id KEY_FILE                 make a key if there is none; print its public ID
//   axe-vpn-device-standin run KEY_FILE HOST_ID [--tap] [--record] [--no-pairing]
//
// --tap connects to the listing once, as Settings does when the Mac is tapped there, holds the
// connection for three seconds and closes it. --record sends a made-up device record, as a
// device sends its real one. --no-pairing asks for no pairing, so the Mac offers none: for
// checking what else the Mac says, such as that someone there waits for a signing key. It
// prints a line for each thing that happens.
import CryptoKit
import Foundation
import IrohLib
import Network
import dnssd

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func secret(at path: String, create: Bool) -> Data {
    if create, !FileManager.default.fileExists(atPath: path) {
        let old = umask(0o077)
        defer { umask(old) }
        guard FileManager.default.createFile(atPath: path, contents: Curve25519.Signing.PrivateKey().rawRepresentation) else {
            fail("Could not write \(path).")
        }
    }
    guard let key = FileManager.default.contents(atPath: path), key.count == 32 else { fail("No key at \(path).") }
    return key
}

/// The port of the one listing of a Mac on this machine's loopback, which is where the device's
/// own pairing service would find it.
final class Listing {
    private let queue = DispatchQueue(label: "standin.listing")
    private var browser: DNSServiceRef?
    private var resolver: DNSServiceRef?
    private var found: ((UInt16) -> Void)?

    func port(_ found: @escaping (UInt16) -> Void) {
        queue.sync {
            self.found = found
            DNSServiceBrowse(&browser, 0, if_nametoindex("lo0"), PairingDescriptor.serviceType, "local.", { _, flags, interface, error, name, type, domain, context in
                guard error == kDNSServiceErr_NoError, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0,
                      let name, let type, let domain, let context else { return }
                let owner = Unmanaged<Listing>.fromOpaque(context).takeUnretainedValue()
                guard owner.resolver == nil else { return }
                DNSServiceResolve(&owner.resolver, 0, interface, name, type, domain, { _, _, _, error, _, _, port, _, _, context in
                    guard error == kDNSServiceErr_NoError, let context else { return }
                    let owner = Unmanaged<Listing>.fromOpaque(context).takeUnretainedValue()
                    owner.found?(UInt16(bigEndian: port))
                    owner.found = nil
                }, context)
                if let resolver = owner.resolver { DNSServiceSetDispatchQueue(resolver, owner.queue) }
            }, Unmanaged.passUnretained(self).toOpaque())
            if let browser { DNSServiceSetDispatchQueue(browser, queue) }
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, ["id", "run"].contains(arguments[1]) else {
    fail("Usage: axe-vpn-device-standin id KEY_FILE | run KEY_FILE HOST_ID [--tap] [--record]")
}
let key = secret(at: arguments[2], create: arguments[1] == "id")
if arguments[1] == "id" {
    print(try VPNLink.publicID(secret: key))
    exit(0)
}
guard arguments.count >= 4 else { fail("run needs the host's ID.") }
let hostID = arguments[3]
let options = Set(arguments.dropFirst(4))
let listing = Listing()
var tapped = false
var session: Connection?

Task {
    do {
        let endpoint = try await VPNLink.bind(secret: key, server: false)
        // The stream is the VPN: letting go of it ends the session on the Mac.
        let (connection, stream, _) = try await VPNLink.connect(endpoint, to: hostID)
        defer { withExtendedLifetime(stream) {} }
        session = connection
        // As a device does, so that the Mac takes its word when the VPN is turned off.
        try connection.sendDatagram(data: Data("axe-resume/1 \(UUID().uuidString)".utf8))
        print("vpn connected")
        if options.contains("--record") {
            // The shape of a real one, with nothing real in it.
            let name = UUID().uuidString
            var txt = Data()
            for field in ["identifier=\(name)", "authTag=c3RhbmRpbg==", "ver=24", "minVer=8", "flags=0"] {
                txt.append(UInt8(field.utf8.count))
                txt.append(Data(field.utf8))
            }
            try connection.sendDatagram(data: DeviceDiscoveryRecord(name: name, port: 49152, txt: txt).datagram())
            print("record sent")
        }
        // What the Mac says about a signing key someone there is waiting for, as the device's
        // VPN extension hears it among the Mac's keepalives.
        Task {
            while let bytes = try? await connection.readDatagram() {
                switch SigningNotice(datagram: bytes) {
                case .asking(let id, let mac): print("signing asking \(id) \(mac ?? "")")
                case .over(let id): print("signing over \(id)")
                case nil: break
                }
            }
        }
        let relay = PhonePairingRelay(notice: { notice in
            switch notice {
            case .code(let code, let mac): print("code \(code) \(mac ?? "")")
            case .cleared: print("code cleared")
            }
        }, report: { line in
            print(line)
            guard line == "pair-relay listed", options.contains("--tap"), !tapped else { return }
            tapped = true
            listing.port { port in
                let tcp = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
                tcp.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        print("tap connected")
                        tcp.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, _ in
                            print("tap received \(data?.count ?? 0) bytes\(complete ? ", closed by the Mac" : "")")
                        }
                        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                            tcp.cancel()
                            print("tap closed")
                        }
                    case .failed(let error): print("tap failed \(error)")
                    default: break
                    }
                }
                tcp.start(queue: .global())
            }
        })
        if !options.contains("--no-pairing") { relay.start(endpoint: endpoint, hostID: hostID) }
        _ = await connection.closed()
        print("vpn closed")
        relay.stop()
        exit(0)
    } catch {
        fail("stand-in: \(error)")
    }
}
// Stopped as a device's VPN is turned off: the Mac is told, so it need not wait to find out.
signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminate.setEventHandler {
    try? session?.sendDatagram(data: Data("axe-stop/1".utf8))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
}
terminate.resume()
dispatchMain()
