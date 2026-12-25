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

        --json prints one object: "server" and "bridge", each with a state (stopped, starting, running, ready, connected, waiting, offline, failed or external), a sentence where there is something to say, the devices connected now and the last few things that happened. A running bridge also has a "title" of a word or two ("Waiting for iPhone", "Enter the code", "Connected") and a "tone" (good, busy or warn), for a menu to show as given. --watch prints it again each time it changes, one object per line, until the command is stopped.
        """)
    @Flag(help: "Print one JSON object with server and bridge entries.") var json = false
    @Flag(help: "Keep running, and print the status again each time it changes.") var watch = false

    func run() throws {
        func show(_ status: RemoteServices.Status) {
            if json {
                print(String(decoding: (try? RemoteServices.encoder.encode(status)) ?? Data("{}".utf8), as: UTF8.self))
            } else {
                if status.xcodeSelected == false { print(XcodeSelection.message) }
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
        @Option(help: "This Mac's Wi-Fi or Ethernet interface, such as en0. Without it the bridge uses the one this Mac reaches the internet through, and follows it when that changes.") var lan: String?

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
            axe remote service start server [--no-nearby]
            axe remote service start bridge

            The bridge works out which iPhone or iPad it is for: the one paired from AXe Mirror with Developer VPN. Xcode need not know it yet, and it need never have been on this Mac's network: once its Developer VPN is connected, this Mac is listed in its Settings › Privacy & Security › Developer Mode to pair with, and axe remote status shows the code to type there. axe remote service setup bridge shows what was found and what is missing.
            """)
        @Argument(help: "Service to start.") var service: RemoteServices.Service
        @OptionGroup var bridge: BridgeOptions
        @Flag(name: .customLong("no-nearby"), help: "Start the server without telling devices on this network that this Mac can be paired with.")
        var noNearby = false
        @Flag(name: .customLong("no-restart"), help: "Leave the service stopped if it stops by itself. By default it is started again, so that it keeps running on a Mac with nobody at it. The AXe app passes this, and restarts the services itself.")
        var noRestart = false

        func run() throws {
            #if AXE_MIRROR
            guard let axe = Bundle.main.executableURL else { throw ValidationError("Cannot locate AXe.") }
            let result: RemoteServices.Entry
            switch service {
            case .server:
                guard bridge.isEmpty else { throw ValidationError("--viewer, --udid and --lan apply only to the bridge.") }
                result = try RemoteServices.start(.server, executable: axe, arguments: ["remote"] + (noNearby ? ["--no-nearby"] : []),
                                                  keepRunning: !noRestart)
            case .bridge:
                guard !noNearby else { throw ValidationError("--no-nearby applies only to the server.") }
                let setup = try RemoteBridge.setup(bridge.choice, capture: true)
                if let problem = setup.problem { throw CLIError(errorDescription: problem.message, code: .commandFailed) }
                guard let phone = setup.phone,
                      let args = RemoteBridge.arguments(for: setup, lan: bridge.lan, script: try RemoteBridge.component("server.py").path) else {
                    throw CLIError(errorDescription: "The bridge is not set up.", code: .commandFailed)
                }
                result = try RemoteServices.start(.bridge, executable: RemoteBridge.python, arguments: args, label: phone.name, target: phone.id,
                                                  keepRunning: !noRestart)
                // A bridge that was already running is left as it is, and it serves one device:
                // said, and not passed off as a start for the device asked for.
                if result.isRunning, let serving = result.forDevice, serving.id != phone.id {
                    throw CLIError(errorDescription: "Wireless Bridge is running for \(serving.name), and serves one device at a time. To use it with \(phone.name), stop it first: axe remote service stop bridge", code: .commandFailed)
                }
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
            The bridge needs an iPhone or iPad paired from an AXe Mirror that has Developer VPN. With AXe Mirror 1.3 that is all: the device is found over its VPN, and paired with Xcode from its own Settings if Xcode on this Mac does not know it. An older app needs the same device trusted by Xcode on this Mac, and seen once on this Mac's Wi-Fi. --viewer, --udid and --lan say which is meant when AXe cannot tell, and are remembered.

            --json prints the same check-list as "steps", each with its "text" and whether it is "done", a "summary" of where the device stands, and what is in the way as "problem", with a "code", a "message" and whether going through set-up can clear it ("setUp").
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
            // The same check-list AXe for Mac shows, as `resolve` made it.
            for step in setup.steps {
                print((step.done ? "ok       " : "missing  ") + step.text + (step.detail.map { ": " + $0 } ?? ""))
            }
            if setup.overVPN == true, setup.xcodeDevice == nil {
                let name = setup.phone?.name ?? "the iPhone"
                print("\nTo pair it with Xcode: start the bridge, connect Developer VPN to this Mac in AXe Mirror on \(name), then tap this Mac in Settings › Privacy & Security › Developer Mode there. axe remote status shows the code to type.")
            }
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
    func run() throws {
        #if AXE_MIRROR
        try RemoteServices.worker(service, relaunch: service == .bridge ? RemoteBridge.relaunch : nil)
        #else
        try RemoteServices.worker(service)
        #endif
    }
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

        /// This choice with a later one over it. Another device chosen: which one it is in
        /// Xcode is worked out again, and not kept from the device before it.
        func taking(_ given: Choice) -> Choice {
            let another = given.viewer != nil && given.viewer != viewer
            return Choice(viewer: given.viewer ?? viewer, udid: given.udid ?? (another ? nil : udid), lan: given.lan ?? lan)
        }
    }

    struct Phone: Codable, Equatable, Sendable {
        var id: String
        var name: String
        /// Its Developer VPN's ID: nil when it was paired from an AXe Mirror without one.
        var bridgeID: String?
        /// What its app said it is, which is how the reason it has no Developer VPN is known.
        var hello: MirrorHello?
    }

    /// Why this iPhone cannot be the bridge's, and what to do about it. Its app gives what the
    /// bridge needs each time it connects to this Mac, so nothing here asks for it to be paired
    /// again: an app that has the Developer VPN need only connect once.
    static func noDeveloperVPN(_ phone: Phone) -> String {
        // It has said nothing of itself: an older app, or one that has not connected since this
        // AXe asked. Its app may be the newest by now, so it is not called old.
        if phone.hello == nil {
            return "\(phone.name) has not connected to this Mac from an AXe Mirror that has the Developer VPN. Update AXe Mirror on it if there is an update, then connect to this Mac in it once."
        }
        guard let gap = MirrorGap.find(.developerVPN, in: phone.hello, of: phone.name, expected: .mirror) else {
            return "\(phone.name) has not set up its Developer VPN with this Mac. Connect to this Mac in AXe Mirror on it once."
        }
        return gap.text + (gap.needsUpdate ? " Update AXe Mirror, then connect to this Mac in it once." : "")
    }

    struct XcodeDevice: Codable, Equatable, Sendable {
        var name: String
        var udid: String
        /// The model as Apple names it, "iPhone19,4", which a paired iPhone's app gives too.
        var model: String?
    }

    struct Problem: Codable, Equatable, Sendable {
        var code: String
        var message: String
        /// Whether going through the set-up can clear it. Not for a copy of AXe without the
        /// bridge, or an Xcode too old for it.
        var setUp = true
        /// Looking for the device on this Mac's Wi-Fi clears it, which `--capture` does and so
        /// does turning the bridge on: nothing to warn of beforehand.
        var clearedByLooking = false
    }

    /// One line of the check-list a person is shown.
    struct Step: Codable, Equatable, Sendable {
        var text: String
        var done: Bool
        /// Which one, where that helps: the device's name, or what Xcode calls it.
        var detail: String?

        init(_ text: String, done: Bool, detail: String? = nil) {
            self.text = text
            self.done = done
            self.detail = detail
        }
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
        /// The bridge finds the device from the record its app sends over the Developer VPN, so
        /// it need never have been on this Mac's network, and Xcode need not know it yet: it is
        /// then paired from its own Settings. Present only when true.
        var overVPN: Bool?
        /// This copy of AXe has the helper that makes this Mac pairable from a device's Settings.
        var canPair = false
        /// Where the chosen device stands, in a line.
        var summary = ""
        /// What the bridge needs, each line done or not: the check-list `axe remote service setup`
        /// prints and AXe for Mac shows. Made here so that they say the same.
        var steps: [Step] = []

        mutating func describe() {
            summary = !available ? "This copy of axe does not include the bridge"
                : phone == nil ? "Pair an iPhone with AXe Mirror first"
                : xcodeDevice != nil ? "Found in Xcode's devices"
                : overVPN == true ? "New to Xcode on this Mac" : "Not found in Xcode's devices"
            let trusted = Step("Trusted by Xcode on this Mac", done: xcodeDevice != nil, detail: xcodeDevice.map { "\($0.name) (\($0.udid))" })
            steps = [Step("Paired with AXe Mirror", done: phone != nil, detail: phone?.name),
                     Step("Developer VPN is set up in AXe Mirror", done: phone?.bridgeID != nil)]
            if overVPN == true {
                // Nothing more is needed here: the rest happens when its Developer VPN connects.
                steps += [xcodeDevice != nil ? trusted : Step("Pairs with Xcode from its own Settings when the VPN connects", done: true),
                          Step("Found through its Developer VPN, on any network", done: true)]
            } else {
                steps += [trusted, Step("Seen on this Wi-Fi", done: seen)]
            }
        }
    }

    /// Works out the setup from what is known, with its check-list. No file is read and no tool is run here.
    static func resolve(choice: Choice, paired: [Phone], xcodeDevices: [XcodeDevice], available: Bool, interface: String?,
                        canPair: Bool = false, xcode: String? = nil, seen: (String) -> Bool) -> Setup {
        var setup = decide(choice: choice, paired: paired, xcodeDevices: xcodeDevices, available: available, interface: interface,
                           canPair: canPair, xcode: xcode, seen: seen)
        setup.describe()
        return setup
    }

    private static func decide(choice: Choice, paired: [Phone], xcodeDevices: [XcodeDevice], available: Bool, interface: String?,
                               canPair: Bool, xcode: String?, seen: (String) -> Bool) -> Setup {
        var setup = Setup(available: available, paired: paired, phone: nil, xcodeDevices: xcodeDevices, xcodeDevice: nil, seen: false,
                          interface: choice.lan ?? interface, problem: nil, canPair: canPair)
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
                // By name; then by model, which the iPhone's app says and its name ("iPhone") does
                // not; then the only one there is.
                let named = xcodeDevices.filter { $0.name.caseInsensitiveCompare(phone.name) == .orderedSame }
                let model = phone.hello?.device
                let sameModel = model == nil ? [] : xcodeDevices.filter { $0.model == model }
                // An only one that is plainly another model is another device: this one is new to Xcode.
                let only = xcodeDevices.count == 1 ? xcodeDevices[0] : nil
                let another = only.map { $0.model != nil && model != nil && $0.model != model } ?? false
                setup.xcodeDevice = named.count == 1 ? named[0] : sameModel.count == 1 ? sameModel[0] : another ? nil : only
            }
        }
        setup.seen = setup.xcodeDevice.map { seen($0.udid) } ?? false
        let name = setup.phone?.name ?? "the iPhone"
        func problem(_ code: String, _ message: String, setUp: Bool = true, clearedByLooking: Bool = false) -> Setup {
            setup.problem = Problem(code: code, message: message, setUp: setUp, clearedByLooking: clearedByLooking)
            return setup
        }
        guard available else {
            return problem("noBridge", "This copy of AXe was built without the bridge. It comes with AXe from Homebrew and with AXe for Mac.", setUp: false)
        }
        // Nothing else matters on a Mac whose Xcode cannot do this at all.
        if let xcode, XcodeSelection.isTooOldForBridge(xcode) {
            return problem("oldXcode", "The Wireless Bridge needs Xcode \(XcodeSelection.wirelessPairing) or later, and Xcode \(xcode) is selected on this Mac. "
                           + "Select a newer Xcode with xcode-select in Terminal.", setUp: false)
        }
        guard !paired.isEmpty else { return problem("notPaired", "Pair an iPhone with AXe Mirror to use the bridge.") }
        guard let phone = setup.phone else {
            // Choosing between iPhones that cannot do it would only lead to the next message.
            return capable.isEmpty && choice.viewer == nil
                ? problem("noDeveloperVPN", paired.count == 1 ? Self.noDeveloperVPN(paired[0])
                          : "None of the paired iPhones has set up the Developer VPN. Update AXe Mirror on one if there is an update, then connect to this Mac in it once.")
                : problem("choosePhone", "Choose which paired iPhone the bridge is for.")
        }
        guard phone.bridgeID != nil else {
            return problem("noDeveloperVPN", Self.noDeveloperVPN(phone))
        }
        // A device Xcode knows and has seen on this network is served as before, from what was
        // saved then. Any other is found over its VPN, when its app can say where it is: a new
        // device, one Xcode has never met, or one this Mac has never shared a network with.
        if phone.hello?.has(.deviceDiscovery) == true, setup.xcodeDevice == nil || !setup.seen {
            // Without the helper a device Xcode does not know cannot be paired from here.
            guard setup.xcodeDevice != nil || canPair else {
                return problem("notInXcode", "Xcode does not know an iPhone on this Mac. Connect \(name) with a cable once and trust it.")
            }
            setup.overVPN = true
            return setup
        }
        guard setup.xcodeDevice != nil else {
            return xcodeDevices.isEmpty
                ? problem("notInXcode", "Xcode does not know an iPhone on this Mac. Connect \(name) with a cable once and trust it.")
                : problem("chooseXcodeDevice", "Choose which of Xcode's devices is \(name).")
        }
        guard setup.interface != nil else { return problem("noNetwork", "This Mac is not on Wi-Fi or Ethernet.") }
        guard setup.seen else { return problem("notSeen", "Unlock \(name) on this Mac's Wi-Fi once, so the bridge learns where to find it.", clearedByLooking: true) }
        return setup
    }

    /// What the bridge is run with for a setup with nothing in the way; nil for any other.
    static func arguments(for setup: Setup, lan: String?, script: String) -> [String]? {
        guard setup.problem == nil, let phone = setup.phone, let bridgeID = phone.bridgeID else { return nil }
        var arguments = ["-B", script, bridgeID, "--viewer", phone.id]
        // Without a device the bridge finds it from the record its app sends over the VPN, and
        // has it paired with Xcode there if Xcode does not know it.
        if setup.overVPN != true {
            guard let device = setup.xcodeDevice, setup.interface != nil else { return nil }
            // An interface is passed on only when one was asked for: left to itself the bridge
            // follows this Mac from Ethernet to Wi-Fi and back.
            arguments += ["--udid", device.udid] + (lan.map { ["--lan", $0] } ?? [])
        }
        return arguments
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

    /// The helper that has Apple's pairing service accept a first-time pairing from a device.
    /// A bridge without it still serves a device that Xcode already trusts.
    static var canPair: Bool { available && (try? component("axe-pair-listen")) != nil }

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
            choice = choice.taking(given)
            try FileManager.default.createDirectory(at: choiceURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(choice).write(to: choiceURL, options: .atomic)
        }
        let paired = try MirrorViewers().all().map { viewer in
            Phone(id: viewer.id, name: viewer.name,
                  bridgeID: viewer.vpnDeviceID.flatMap { (try? EndpointId.fromString(s: $0).description) == $0 ? $0 : nil },
                  hello: viewer.hello)
        }
        // An Xcode too old for the bridge is not asked for its devices: that is all there is to say.
        let xcode = XcodeSelection.version
        let known = XcodeSelection.isTooOldForBridge(xcode) ? []
            : MirrorKnownDevices.list().map { XcodeDevice(name: $0.name, udid: $0.udid, model: $0.model) }
        func resolved() -> Setup {
            resolve(choice: choice, paired: paired, xcodeDevices: known, available: available, interface: defaultInterface(),
                    canPair: canPair, xcode: xcode) {
                FileManager.default.fileExists(atPath: record($0).path)
            }
        }
        let setup = resolved()
        guard wanted, setup.problem?.code == "notSeen", let udid = setup.xcodeDevice?.udid, try capture(udid) else { return setup }
        return resolved()
    }

    /// What a bridge that stopped by itself is started again with, given what it ran with. It
    /// is worked out afresh, because what it was started for may no longer hold: Xcode has
    /// forgotten the device, and it has to be found over its VPN and paired from its Settings;
    /// or Xcode has met it since. nil keeps what it ran with: the setup cannot be read, has
    /// something in the way, or is now for another device, which a bridge is not moved to
    /// by itself.
    static func relaunch(_ arguments: [String], target: String?) -> [String]? {
        guard let setup = try? setup(Choice(), capture: false), setup.phone?.id == target,
              let script = try? component("server.py").path else { return nil }
        let asked = arguments.firstIndex(of: "--lan").map { $0 + 1 }
        return self.arguments(for: setup, lan: asked.flatMap { arguments.indices.contains($0) ? arguments[$0] : nil }, script: script)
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
