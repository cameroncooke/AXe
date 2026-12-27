import Foundation

/// Turns the events a background host prints into what `axe remote status` says about it: one
/// state, a sentence, who is connected and the last few things that happened.
///
/// Only what is listed here reaches the status file. A host's events can carry more (addresses,
/// ports, identifiers), and none of that is written to disk.
struct RemoteServiceReport {
    typealias Entry = RemoteServices.Entry

    /// One line of a host's output. The Mirror host writes every value as text; the bridge writes
    /// numbers and booleans too (a port, a protocol version, an exit code), so a field is read
    /// whatever it was written as: one unexpected number must not lose the event.
    private struct Event: Decodable {
        let event: String
        let viewer: String?
        let viewerName: String?
        let name: String?
        let version: String?
        let build: String?
        let kind: String?
        let reason: String?
        let message: String?
        let code: String?
        let url: String?
        let busy: Bool?
        let state: String?
        let path: String?
        /// A pairing code is digits, and a code such as "012345" is not the number 12345.
        let digits: String?

        private enum Key: String, CodingKey { case event, viewer, viewerName, name, version, build, kind, reason, message, code, url, busy, state, path }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            func text(_ key: Key) -> String? {
                if let text = try? fields.decode(String.self, forKey: key) { return text }
                if let number = try? fields.decode(Int.self, forKey: key) { return String(number) }
                if let flag = try? fields.decode(Bool.self, forKey: key) { return String(flag) }
                return nil
            }
            event = try fields.decode(String.self, forKey: .event)
            viewer = text(.viewer)
            viewerName = text(.viewerName)
            name = text(.name)
            version = text(.version)
            build = text(.build)
            kind = text(.kind)
            reason = text(.reason)
            message = text(.message)
            code = text(.code)
            url = text(.url)
            busy = text(.busy).map { $0 == "true" }
            state = text(.state)
            path = text(.path)
            digits = try? fields.decode(String.self, forKey: .code)
        }
    }

    /// How many lines of activity are kept.
    static let activityLimit = 12
    /// The same thing happening again within this many seconds is said once.
    static let repeatWindow: TimeInterval = 60

    let service: RemoteServices.Service
    let pid: Int
    /// The bridge's device, by the name it was paired under.
    let label: String?
    /// The bridge's device as it is paired.
    let target: String?

    private(set) var failure: String?
    private var state = "starting"
    private var detail: String?
    private var step: String?
    private var devices: [RemoteServices.Device] = []
    private var activity: [RemoteServices.Activity] = []
    private var pairRequest: RemoteServices.PairRequest?
    private var xcodePairing: RemoteServices.XcodePairing?
    /// Whether Xcode trusts the device: see `Entry.xcodeState`. None for a bridge started for a
    /// device Xcode knows, which has nothing to find out until it is told otherwise.
    private var xcodeState: String?
    private var online = false
    private var reachable = true
    private var tunnelUp = false
    private var transferring = false
    private var reconnecting = false
    /// Xcode's connection was moved onto the VPN with nothing for the person to do.
    private var moved = false
    /// The person was asked to do something since the VPN connected.
    private var asked = false

    init(service: RemoteServices.Service, pid: Int, label: String? = nil, target: String? = nil) {
        self.service = service
        self.pid = pid
        self.label = label
        self.target = target
    }

    var entry: Entry {
        var entry = Entry(state, detail, pid: pid)
        entry.step = step
        entry.devices = devices.isEmpty ? nil : devices
        entry.activity = activity.isEmpty ? nil : activity
        entry.pairRequest = pairRequest
        switch service {
        case .server: entry.busy = devices.contains { $0.simulator != nil } ? true : nil
        case .bridge:
            entry.busy = tunnelUp && transferring ? true : nil
            if entry.busy == true, state == "ready" { entry.detail = "Xcode is using \(label ?? "the iPhone")." }
            entry.xcodePairing = xcodePairing
            entry.xcodeState = xcodeState
            if let target, let label { entry.forDevice = .init(id: target, name: label) }
        }
        return entry
    }

    /// What to say once the host's process has gone, when nobody asked it to stop.
    func exited(_ code: Int32) -> Entry {
        if let failure { return Entry("failed", failure) }
        if state == "starting" {
            let advice = service == .bridge ? "Check that the iPhone is paired in Xcode and has been seen on this Wi-Fi." : "Check the host key and the builds folder."
            return Entry("failed", "It could not start (\(code)). \(advice)")
        }
        return Entry("failed", "It stopped unexpectedly (\(code)).")
    }

    mutating func consume(_ line: Data, at now: Date = Date()) {
        guard let event = try? JSONDecoder().decode(Event.self, from: line) else { return }
        switch service {
        case .server: server(event, now)
        case .bridge: bridge(event, now)
        }
    }

    // MARK: The server (the Mirror host)

    private mutating func server(_ event: Event, _ now: Date) {
        let id = event.viewer ?? ""
        let who = event.viewerName ?? devices.first { $0.id == id }?.name ?? "A device"
        switch event.event {
        case "endpoint":
            (state, detail) = ("running", "Connecting.")
            return
        case "ready":
            online = true
            reachable = true
        case "homeRelay":
            let isReachable = event.url?.isEmpty == false
            if online, reachable != isReachable { note(isReachable ? "This Mac is back online" : "This Mac went offline", now) }
            reachable = isReachable
        case "warning":
            guard event.code == "relayUnreachable" else { return }
            reachable = false
        case "viewerConnected":
            if !devices.contains(where: { $0.id == id }) { devices.append(.init(id: id, name: who)) }
            note("\(who) connected", now)
        case "viewerDisconnected":
            guard devices.contains(where: { $0.id == id }) else { return }
            devices.removeAll { $0.id == id }
            note("\(who) disconnected", now)
        case "unpaired":
            devices.removeAll { $0.id == id }
            note("\(who) was unpaired", now)
        case "simulatorSelected":
            guard let simulator = event.name else { return }
            change(id) { $0.simulator = simulator }
            note("\(who) opened \(simulator)", now)
        case "simulatorReleased":
            change(id) { $0.simulator = nil }
        case "path":
            change(id) { $0.path = event.kind }
        case "bridgeWanted":
            note("\(who) asked for the Wireless Bridge, which is off", now)
        case "installRequested":
            guard let app = event.name else { return }
            let version = [event.version, event.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
            note("\(who) is installing \(app)\(version.isEmpty ? "" : " " + version)", now)
        case "simulatorCreated": if let name = event.name { note("\(who) created \(name)", now) }
        case "simulatorDeleted": if let name = event.name { note("\(who) deleted \(name)", now) }
        case "simulatorShutDown": if let name = event.name { note("\(who) shut down \(name)", now) }
        case "simulatorRestarting": if let name = event.name { note("\(who) restarted \(name)", now) }
        case "refused":
            note("A device that is not paired was turned away", now)
        case "pairRequest":
            // A device on this network asked for a pairing code. Whoever watches the status shows one.
            guard let name = event.name else { return }
            pairRequest = .init(name: name, at: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)))
            note("\(name) asked to pair", now)
        case "error":
            failure = event.message
            return
        default:
            return
        }
        guard online else {
            if !reachable { (state, detail) = ("offline", "No relay is answering. Check this Mac's internet connection.") }
            return
        }
        if !reachable {
            (state, detail) = ("offline", "This Mac is offline. It reconnects by itself.")
        } else {
            (state, detail) = (devices.isEmpty ? "ready" : "connected", nil)
        }
    }

    private mutating func change(_ id: String, _ body: (inout RemoteServices.Device) -> Void) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        body(&devices[index])
    }

    // MARK: The bridge (the device VPN and Xcode's link through it)

    private mutating func bridge(_ event: Event, _ now: Date) {
        let phone = label ?? "the iPhone"
        func set(_ newState: String, _ newStep: String?, _ text: String) {
            (state, step, detail) = (newState, newStep, text)
        }
        // During recovery the bridge still has its sockets. A read from the old
        // connection cannot establish the state of the replacement.
        if reconnecting, ["ready", "traffic", "read-failed", "waiting", "connecting", "needs-wifi", "direct",
                          "not-answering", "waiting-for-local-disconnect", "waiting-for-wifi", "moving"].contains(event.event) {
            return
        }
        switch event.event {
        case "vpn-mac":
            set("running", nil, "Starting.")
        case "vpn-online":
            set("waiting", "developerVPN", "Turn on Developer VPN for this Mac in AXe Mirror on \(phone).")
        case "vpn-disconnected":
            reconnecting = false
            if tunnelUp { note("The link to \(phone) dropped", now) }
            tunnelUp = false
            transferring = false
            xcodePairing = nil
            if xcodeState != "paired" { xcodeState = nil }
            devices = []
            set("waiting", "developerVPN", "Developer VPN is off on \(phone). Turn it on in AXe Mirror.")
        case "vpn-connected":
            reconnecting = false
            devices = [.init(id: "", name: phone)]
            note("\(phone) turned on Developer VPN", now)
            moved = false
            asked = false
            set("connected", "checking", "Checking \(phone).")
        case "vpn-reconnecting":
            reconnecting = true
            tunnelUp = false
            transferring = false
            set("waiting", "checking", "Reconnecting Developer VPN to \(phone).")
        case "vpn-resumed":
            reconnecting = false
            set("connected", "checking", "Developer VPN reconnected. Checking Xcode on \(phone).")
        case "vpn-device-record":
            // Only a bridge that finds its device over the VPN is sent this, and it does not
            // know yet whether Xcode has met that device.
            if xcodeState == nil { xcodeState = "unknown" }
        case "pairing":
            pairing(event, phone, now)
        case "moving":
            // The bridge already stands between Xcode and the device on this network.
            moved = true
            set("connected", "moving", "Moving Xcode's connection to \(phone) onto the VPN.")
        case "connecting":
            // Nothing is asked of the person: the bridge is trying on the network the device is on.
            moved = false
            if xcodeState == "unknown" {
                // Not said to be connecting: for a device Xcode may never have met, the next
                // thing may be a pairing, and "connecting" would read as if that were behind it.
                set("connected", "checking", Self.findingOut(phone))
            } else {
                set("connected", "xcode", "Connecting Xcode to \(phone).")
            }
        case "needs-wifi":
            // Measured: the device refuses a new connection from Xcode while it is on mobile data alone.
            asked = true
            set("waiting", "joinWiFi", "\(phone) is on mobile data, where Xcode cannot start a new connection. Join any Wi-Fi network on it, or another phone's hotspot. Xcode connects by itself once it has.")
        case "direct":
            // Xcode has the device on this network, and the device has no mobile data to move to:
            // nothing to ask, and nothing more to do until it is on another network.
            set("connected", "here", "Xcode reaches \(phone) on this network. On another Wi-Fi network or a hotspot it connects through Developer VPN by itself.")
        case "not-answering":
            set("connected", "xcode", event.path == "unknown"
                ? "\(phone) is not answering Xcode yet. Still trying. If it is on mobile data alone, join a Wi-Fi network or another phone's hotspot."
                : "\(phone) is not answering Xcode yet. Still trying.")
        case "waiting-for-local-disconnect":
            // Xcode still has the device another way, and holds on to that for as long as it works.
            moved = false
            asked = true
            if event.path == "usb" {
                set("waiting", "unplug", "Unplug \(phone) from this Mac, so Xcode reaches it through the bridge.")
            } else {
                set("waiting", "leaveNetwork", "Xcode still reaches \(phone) on this network. Turn its Wi-Fi off for a minute, and unplug it if it is plugged in, so the bridge can take over.")
            }
        case "waiting-for-wifi":
            set("waiting", "xcode", "Xcode is letting go of \(phone). Keep its Wi-Fi off a little longer.")
        case "waiting", "read-failed":
            if tunnelUp { note("Xcode lost \(phone)", now) }
            tunnelUp = false
            // The steps above ask the person to do something; this only says the bridge is waiting.
            if step == nil || step == "checking" || state == "ready" {
                if xcodeState == "unknown" {
                    set("connected", "checking", Self.findingOut(phone))
                } else {
                    set("connected", "xcode", "Waiting for Xcode to connect to \(phone).")
                }
            }
        case "ready":
            if !tunnelUp { note("Xcode connected to \(phone)", now) }
            tunnelUp = true
            xcodeState = "paired"
            // "moved" tells the device that it had no steps to take, so that it lists none:
            // Xcode was moved onto the VPN, or connected through it, with nothing asked.
            set("ready", moved || !asked ? "moved" : nil, "Xcode is connected to \(phone) through Developer VPN.")
        case "traffic":
            let busy = event.busy ?? false
            if busy, !transferring, tunnelUp { note("Xcode is using \(phone)", now) }
            transferring = busy
        case "vpn-revoked":
            failure = "\(phone) is no longer paired."
            set("failed", nil, failure ?? "")
        case "not-paired":
            // The bridge was started for a device Xcode knew, and Xcode has forgotten it.
            // Started again, it finds the device over its VPN and has it paired there.
            failure = "Xcode on this Mac no longer knows \(phone), which has to be paired with it again."
            xcodeState = "notPaired"
            tunnelUp = false
            set("failed", nil, failure ?? "")
        case "rediscovering":
            // What was saved about the device no longer leads to it, though Xcode may list it as
            // paired. Started again, the bridge finds it over its VPN, and pairs it if it has to.
            failure = "\(phone) has changed since Xcode last connected to it. Looking for it again."
            xcodeState = nil
            tunnelUp = false
            set("failed", nil, failure ?? "")
        case "error":
            failure = "The bridge to \(phone) stopped."
            tunnelUp = false
            set("failed", nil, failure ?? "")
        case "front" where event.state == "no-network":
            tunnelUp = false
            set("waiting", "network", "This Mac is not on Wi-Fi or Ethernet. The bridge carries on when it is.")
        case "front" where event.state == "advertising" && (state == "failed" || step == "network"):
            // The bridge stopped, or had no network, and has started again.
            failure = nil
            if devices.isEmpty {
                set("waiting", "developerVPN", "Turn on Developer VPN for this Mac in AXe Mirror on \(phone).")
            } else {
                set("connected", "checking", "Checking \(phone).")
            }
        default:
            break
        }
    }

    private static func findingOut(_ phone: String) -> String {
        "Checking whether Xcode on this Mac knows \(phone)."
    }

    /// First-time pairing with Xcode, for a device this Mac has never met: it is done from the
    /// device's own Settings, where this Mac is listed while its Developer VPN is connected.
    private mutating func pairing(_ event: Event, _ phone: String, _ now: Date) {
        func set(_ newState: String, _ newStep: String?, _ text: String) {
            (state, step, detail) = (newState, newStep, text)
        }
        let settings = "Settings › Privacy & Security › Developer Mode"
        switch event.state {
        case "offered":
            // A code that was never used is gone with the listing that made it.
            let hadCode = xcodePairing != nil
            xcodePairing = nil
            tunnelUp = false
            // Said again after a try that failed, with what went wrong left in place.
            if xcodeState != "pairFailed" || step != "pairXcode" { xcodeState = "notPaired" }
            if step != "pairXcode" || hadCode {
                set("waiting", "pairXcode", "Xcode on this Mac does not know \(phone) yet. On \(phone), open \(settings) and tap this Mac under Other Devices.")
            }
        case "code":
            guard let code = event.digits.flatMap(PairingEvent.code) else { return }
            xcodePairing = .init(code: code, device: phone)
            xcodeState = "pairing"
            note("\(phone) asked to pair with Xcode", now)
            set("waiting", "pairXcode", "Pairing code: \(PairingEvent.spaced(code)). Type it on \(phone).")
        case "paired":
            xcodePairing = nil
            xcodeState = "paired"
            note("\(phone) was paired with Xcode", now)
            set("connected", "checking", "\(phone) is paired with Xcode. Connecting.")
        case "failed":
            xcodePairing = nil
            xcodeState = "pairFailed"
            set("waiting", "pairXcode", "The pairing did not finish. On \(phone), tap this Mac again in \(settings).")
        case "unavailable":
            xcodePairing = nil
            xcodeState = "notPaired"
            set("waiting", "pairUnavailable", "Xcode on this Mac does not know \(phone), and this Mac cannot pair with it from here. \(event.reason ?? "") Or connect \(phone) to this Mac with a cable once and trust it.")
        case "withdrawn":
            xcodePairing = nil
            xcodeState = "notPaired"
            // The device stopped asking: its VPN went off, which is said in its place, or
            // nobody paired for an hour.
            if step == "pairXcode", !devices.isEmpty {
                set("waiting", "reconnect", "\(phone) was not paired with Xcode. Turn Developer VPN off and on again in AXe Mirror to try again.")
            }
        case "settled":
            xcodePairing = nil
            xcodeState = "paired"
            if step == "pairXcode" || step == "pairUnavailable" { set("connected", "checking", "Checking \(phone).") }
        default:
            break
        }
    }

    private mutating func note(_ text: String, _ now: Date) {
        if let last = activity.last(where: { $0.text == text }), now.timeIntervalSince(last.at) < Self.repeatWindow { return }
        // Whole seconds: the status file is rewritten when the entry changes, and that is what it holds.
        activity.append(.init(at: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), text: text))
        if activity.count > Self.activityLimit { activity.removeFirst(activity.count - Self.activityLimit) }
    }
}
