import ArgumentParser
import Darwin
import Foundation
#if AXE_MIRROR
import IrohLib
#endif

extension RemoteServices.Service: ExpressibleByArgument, CaseIterable {
    static var allCases: [Self] { [.server, .bridge] }
}

private func printService(_ service: RemoteServices.Service, _ entry: RemoteServices.Entry) {
    print(([service.rawValue, entry.state] + [entry.detail].compactMap { $0 }).joined(separator: "\t"))
    for device in entry.devices ?? [] {
        print("  " + ([device.name, device.simulator, device.path].compactMap { $0 }).joined(separator: "\t"))
    }
}

struct RemoteStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status", abstract: "Show what the server and the bridge are doing.",
        discussion: """
        The server shares this Mac's simulators and builds with AXe Mirror. The bridge keeps Xcode connected to a paired iPhone that has left this Mac's network.

        --json prints one object: "server" and "bridge", each with a state (stopped, starting, running, ready, connected, waiting, offline, failed or external), a sentence where there is something to say, the devices connected now and the last few things that happened. --watch prints it again each time it changes, one object per line, until the command is stopped.
        """)
    @Flag(help: "Print one JSON object with server and bridge entries.") var json = false
    @Flag(help: "Keep running, and print the status again each time it changes.") var watch = false

    func run() throws {
        func show(_ status: RemoteServices.Status) {
            if json {
                print(String(decoding: (try? RemoteServices.encoder.encode(status)) ?? Data("{}".utf8), as: UTF8.self))
            } else {
                printService(.server, status.server)
                printService(.bridge, status.bridge)
            }
            // A pipe is not flushed line by line, and whoever watches is reading one.
            fflush(stdout)
        }
        if watch { try RemoteServices.watch(show) } else { show(try RemoteServices.status()) }
    }
}

struct RemoteServiceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "service", abstract: "Run the server and the bridge in the background.",
        subcommands: [Start.self, Stop.self, Setup.self])

    /// Which paired iPhone the bridge is for, for the commands that take it.
    struct BridgeOptions: ParsableArguments {
        @Option(help: "The paired iPhone, by name or ID from axe remote devices. Needed only when more than one could be meant.") var viewer: String?
        @Option(help: "The same iPhone as Xcode knows it: its hardware UDID. Needed only when AXe cannot tell which it is.") var udid: String?
        @Option(help: "This Mac's Wi-Fi or Ethernet interface, such as en0. Defaults to the one it reaches the internet through.") var lan: String?

        var choice: RemoteBridge.Choice { .init(viewer: viewer, udid: udid, lan: lan) }
        var isEmpty: Bool { viewer == nil && udid == nil && lan == nil }

        func validate() throws {
            if let udid { try RemoteBridge.validateUDID(udid) }
            if let lan, lan.range(of: #"^en[0-9]+$"#, options: .regularExpression) == nil || if_nametoindex(lan) == 0 {
                throw ValidationError("--lan takes the name of a Wi-Fi or Ethernet interface on this Mac, such as en0.")
            }
        }
    }

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "start", abstract: "Start the server or the bridge in the background.",
            discussion: """
            axe remote service start server
            axe remote service start bridge

            The bridge works out which iPhone it is for: the one paired with Developer VPN, as Xcode knows it. axe remote service setup bridge shows what it found and what is missing. Watch either service with axe remote status.
            """)
        @Argument(help: "Service to start.") var service: RemoteServices.Service
        @OptionGroup var bridge: BridgeOptions

        func run() throws {
            #if AXE_MIRROR
            guard let axe = Bundle.main.executableURL else { throw ValidationError("Cannot locate AXe.") }
            let result: RemoteServices.Entry
            switch service {
            case .server:
                guard bridge.isEmpty else { throw ValidationError("--viewer, --udid and --lan apply only to the bridge.") }
                result = try RemoteServices.start(.server, executable: axe, arguments: ["remote"])
            case .bridge:
                let setup = try RemoteBridge.setup(bridge.choice, capture: true)
                if let problem = setup.problem { throw CLIError(errorDescription: problem.message, code: .commandFailed) }
                guard let phone = setup.phone, let bridgeID = phone.bridgeID, let device = setup.xcodeDevice, let lan = setup.interface else {
                    throw CLIError(errorDescription: "The bridge is not set up.", code: .commandFailed)
                }
                let args = ["-B", try RemoteBridge.component("server.py").path, bridgeID, "--udid", device.udid, "--lan", lan, "--viewer", phone.id]
                result = try RemoteServices.start(.bridge, executable: RemoteBridge.python, arguments: args, label: phone.name)
            }
            try RemoteServiceCommand.report(service, result)
            #else
            throw ValidationError("The remote services need an Apple silicon Mac.")
            #endif
        }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "stop", abstract: "Stop a background service started by AXe.")
        @Argument(help: "Service to stop.") var service: RemoteServices.Service

        func run() throws {
            try RemoteServiceCommand.report(service, RemoteServices.stop(service))
        }
    }

    struct Setup: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "setup", abstract: "Show what the bridge needs and what is missing.",
            discussion: """
            The bridge needs an iPhone paired from an AXe Mirror that has Developer VPN, the same iPhone trusted by Xcode on this Mac, and to have seen it once on this Mac's Wi-Fi. --viewer, --udid and --lan say which is meant when AXe cannot tell, and are remembered.
            """)
        @Argument(help: "Only the bridge has anything to set up.") var service: RemoteServices.Service = .bridge
        @OptionGroup var bridge: BridgeOptions
        @Flag(help: "Look for the iPhone on this Mac's Wi-Fi now, if it has not been seen there before. Takes up to a minute.") var capture = false
        @Flag(help: "Print the result as one JSON object.") var json = false

        func run() throws {
            #if AXE_MIRROR
            guard service == .bridge else { throw ValidationError("The server needs no setup: pair a device with axe remote pair.") }
            let setup = try RemoteBridge.setup(bridge.choice, capture: capture)
            if json {
                print(String(decoding: try RemoteServices.encoder.encode(setup), as: UTF8.self))
                return
            }
            func line(_ done: Bool, _ text: String) { print((done ? "ok       " : "missing  ") + text) }
            line(setup.phone?.bridgeID != nil, setup.phone.map { "\($0.name) is paired from AXe Mirror with Developer VPN" } ?? "An iPhone paired from AXe Mirror with Developer VPN")
            line(setup.xcodeDevice != nil, setup.xcodeDevice.map { "Xcode trusts it as \($0.name) (\($0.udid))" } ?? "The same iPhone, trusted by Xcode on this Mac")
            line(setup.seen, "Seen on this Mac's Wi-Fi")
            line(setup.interface != nil, setup.interface.map { "This Mac's network interface is \($0)" } ?? "A Wi-Fi or Ethernet connection on this Mac")
            if let problem = setup.problem { print("\n" + problem.message) }
            #else
            throw ValidationError("The remote services need an Apple silicon Mac.")
            #endif
        }
    }

    static func report(_ service: RemoteServices.Service, _ result: RemoteServices.Entry) throws {
        if result.state == "external" {
            throw CLIError(errorDescription: "The \(service.rawValue) is running outside service control. Stop it where it was started.", code: .busy)
        }
        if result.state == "failed" {
            throw CLIError(errorDescription: result.detail ?? "The \(service.rawValue) failed.", code: .commandFailed)
        }
        printService(service, result)
    }
}

struct RemoteCaptureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "capture", abstract: "Save where Xcode finds a paired iPhone on this Mac's Wi-Fi, for the bridge.",
        discussion: "The bridge does this itself when it is set up or started. Run it by hand after the iPhone has been restored or renamed, with the iPhone unlocked on this Mac's Wi-Fi.")
    @Option(help: "The iPhone's hardware UDID, as shown by axe remote service setup bridge.") var udid: String

    func run() throws {
        try RemoteBridge.validateUDID(udid)
        guard try RemoteBridge.capture(udid) else {
            throw CLIError(errorDescription: "The iPhone was not found. Unlock it on this Mac's Wi-Fi and check that Xcode trusts it.", code: .commandFailed)
        }
        print("Saved.")
    }
}

struct RemoteWorkerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "worker", shouldDisplay: false)
    @Argument var service: RemoteServices.Service
    func run() throws { try RemoteServices.worker(service) }
}

/// What the bridge needs before it can start, and which iPhone it is for.
///
/// One iPhone has three names here. AXe Mirror paired it and gave it a viewer ID; the same pairing
/// gave its Developer VPN a second ID; and Xcode knows it by a hardware UDID. Nothing ties the
/// first two to the third but the device's name, so that is what is matched, and a person is asked
/// only when it does not settle it.
enum RemoteBridge {
    static let python = URL(fileURLWithPath: "/usr/bin/python3")

    /// What a person chose, kept so that it is asked once.
    struct Choice: Codable, Equatable, Sendable {
        var viewer: String?
        var udid: String?
        var lan: String?
    }

    struct Phone: Codable, Equatable, Sendable {
        var id: String
        var name: String
        /// Its Developer VPN's ID: nil when it was paired from an AXe Mirror without one.
        var bridgeID: String?
    }

    struct XcodeDevice: Codable, Equatable, Sendable {
        var name: String
        var udid: String
    }

    struct Problem: Codable, Equatable, Sendable {
        var code: String
        var message: String
    }

    struct Setup: Codable, Equatable, Sendable {
        /// This copy of AXe has the bridge's programs beside it.
        var available: Bool
        var paired: [Phone]
        var phone: Phone?
        var xcodeDevices: [XcodeDevice]
        var xcodeDevice: XcodeDevice?
        /// The iPhone has been found on this Mac's Wi-Fi, and where is saved.
        var seen: Bool
        var interface: String?
        /// The first thing in the way; nil when the bridge can start.
        var problem: Problem?
    }

    /// Works out the setup from what is known. No file is read and no tool is run here.
    static func resolve(choice: Choice, paired: [Phone], xcodeDevices: [XcodeDevice], available: Bool, interface: String?,
                        seen: (String) -> Bool) -> Setup {
        var setup = Setup(available: available, paired: paired, phone: nil, xcodeDevices: xcodeDevices, xcodeDevice: nil, seen: false,
                          interface: choice.lan ?? interface, problem: nil)
        let capable = paired.filter { $0.bridgeID != nil }
        if let wanted = choice.viewer {
            let lowered = wanted.lowercased()
            let matches = paired.filter { $0.id == lowered || $0.name.caseInsensitiveCompare(wanted) == .orderedSame || (wanted.count >= 6 && $0.id.hasPrefix(lowered)) }
            setup.phone = matches.count == 1 ? matches[0] : nil
        } else if capable.count == 1 {
            setup.phone = capable[0]
        } else if capable.isEmpty, paired.count == 1 {
            setup.phone = paired[0]
        }
        if let phone = setup.phone {
            if let udid = choice.udid {
                setup.xcodeDevice = xcodeDevices.first { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }
            } else {
                let named = xcodeDevices.filter { $0.name.caseInsensitiveCompare(phone.name) == .orderedSame }
                setup.xcodeDevice = named.count == 1 ? named[0] : xcodeDevices.count == 1 ? xcodeDevices[0] : nil
            }
        }
        setup.seen = setup.xcodeDevice.map { seen($0.udid) } ?? false
        let name = setup.phone?.name ?? "the iPhone"
        func problem(_ code: String, _ message: String) -> Setup {
            setup.problem = Problem(code: code, message: message)
            return setup
        }
        guard available else { return problem("noBridge", "This copy of AXe does not include the bridge.") }
        guard !paired.isEmpty else { return problem("notPaired", "Pair an iPhone with AXe Mirror first.") }
        guard let phone = setup.phone else { return problem("choosePhone", "Choose which paired iPhone the bridge is for.") }
        guard phone.bridgeID != nil else {
            return problem("noDeveloperVPN", "\(name) was paired from an AXe Mirror without Developer VPN. Update AXe Mirror, then pair it again.")
        }
        guard setup.xcodeDevice != nil else {
            return xcodeDevices.isEmpty
                ? problem("notInXcode", "Xcode does not know an iPhone on this Mac. Connect \(name) with a cable once and trust it.")
                : problem("chooseXcodeDevice", "Choose which of Xcode's devices is \(name).")
        }
        guard setup.interface != nil else { return problem("noNetwork", "This Mac is not on Wi-Fi or Ethernet.") }
        guard setup.seen else { return problem("notSeen", "Unlock \(name) on this Mac's Wi-Fi once, so the bridge learns where to find it.") }
        return setup
    }

    static var choiceURL: URL { RemoteHome.root.appending(path: "bridge/choice.json") }

    static func record(_ udid: String) -> URL { RemoteHome.root.appending(path: "remote-device/\(udid).json") }

    static func component(_ name: String) throws -> URL {
        guard let item = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().appending(path: "AXeVPN/\(name)"),
              FileManager.default.isReadableFile(atPath: item.path),
              name.hasSuffix(".py") || FileManager.default.isExecutableFile(atPath: item.path) else {
            throw ValidationError("This copy of AXe does not include the bridge (\(name) is missing).")
        }
        return item
    }

    static var available: Bool {
        ["server.py", "bridge.py", "discovery.py", "axe-vpn-host", "axe-vpn-stack"].allSatisfy { (try? component($0)) != nil }
    }

    static func validateUDID(_ udid: String) throws {
        guard udid.range(of: #"^([0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40})$"#, options: .regularExpression) != nil else {
            throw ValidationError("Use the iPhone's hardware UDID, as shown by axe remote service setup bridge.")
        }
    }

    /// The interface this Mac reaches the internet through, when that is Wi-Fi or Ethernet.
    static func defaultInterface() -> String? {
        guard let text = try? output("/sbin/route", ["-n", "get", "default"], within: 5),
              let match = text.range(of: #"interface: (en[0-9]+)"#, options: .regularExpression) else { return nil }
        return String(text[match].dropFirst("interface: ".count))
    }

    /// Saves where Xcode finds the iPhone on this Mac's Wi-Fi. False when it was not found.
    static func capture(_ udid: String) throws -> Bool {
        let script = try component("bridge.py")
        return (try? output(python.path, ["-B", script.path, "capture", udid], within: 70)) != nil
    }

    private struct Failed: Error {}

    /// Runs a tool and returns what it printed; throws when it fails or takes too long.
    private static func output(_ tool: String, _ arguments: [String], within seconds: Double) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        var data = Data()
        let reader = DispatchQueue(label: "axe.remote.bridge.output")
        reader.async { data = pipe.fileHandleForReading.readDataToEndOfFile() }
        guard done.wait(timeout: .now() + seconds) == .success else {
            process.terminate()
            throw Failed()
        }
        reader.sync {}
        guard process.terminationStatus == 0 else { throw Failed() }
        return String(decoding: data, as: UTF8.self)
    }

    #if AXE_MIRROR
    /// Reads what is paired, what Xcode knows and what was chosen before, saves anything chosen
    /// now, and with `capture` looks for an iPhone that has not been seen on this Mac's Wi-Fi.
    static func setup(_ given: Choice, capture wanted: Bool) throws -> Setup {
        var choice = (try? JSONDecoder().decode(Choice.self, from: Data(contentsOf: choiceURL))) ?? Choice()
        if given != Choice() {
            choice = Choice(viewer: given.viewer ?? choice.viewer, udid: given.udid ?? choice.udid, lan: given.lan ?? choice.lan)
            try FileManager.default.createDirectory(at: choiceURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(choice).write(to: choiceURL, options: .atomic)
        }
        let paired = try MirrorViewers().all().map { viewer in
            Phone(id: viewer.id, name: viewer.name,
                  bridgeID: viewer.vpnDeviceID.flatMap { (try? EndpointId.fromString(s: $0).description) == $0 ? $0 : nil })
        }
        let known = MirrorKnownDevices.list().map { XcodeDevice(name: $0.name, udid: $0.udid) }
        func resolved() -> Setup {
            resolve(choice: choice, paired: paired, xcodeDevices: known, available: available, interface: defaultInterface()) {
                FileManager.default.fileExists(atPath: record($0).path)
            }
        }
        let setup = resolved()
        guard wanted, setup.problem?.code == "notSeen", let udid = setup.xcodeDevice?.udid, try capture(udid) else { return setup }
        return resolved()
    }

    /// The public half of this Mac's Developer VPN key, which a pairing hands to the iPhone.
    static func publicID() -> String? {
        let key = RemoteHome.root.appending(path: "VPN/host.key")
        do {
            return try SecretKey.fromBytes(bytes: MirrorIdentity.secret(at: key)).public().description
        } catch {
            mirrorNote("Developer VPN identity unavailable. Pairing for AXe Mirror only.")
            return nil
        }
    }
    #endif
}
