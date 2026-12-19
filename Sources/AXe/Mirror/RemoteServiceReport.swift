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

        private enum Key: String, CodingKey { case event, viewer, viewerName, name, version, build, kind, reason, message, code, url, busy }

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

    private(set) var failure: String?
    private var state = "starting"
    private var detail: String?
    private var step: String?
    private var devices: [RemoteServices.Device] = []
    private var activity: [RemoteServices.Activity] = []
    private var online = false
    private var reachable = true
    private var tunnelUp = false
    private var transferring = false

    init(service: RemoteServices.Service, pid: Int, label: String? = nil) {
        self.service = service
        self.pid = pid
        self.label = label
    }

    var entry: Entry {
        var entry = Entry(state, detail, pid: pid)
        entry.step = step
        entry.devices = devices.isEmpty ? nil : devices
        entry.activity = activity.isEmpty ? nil : activity
        switch service {
        case .server: entry.busy = devices.contains { $0.simulator != nil } ? true : nil
        case .bridge: entry.busy = tunnelUp && transferring ? true : nil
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
        switch event.event {
        case "vpn-mac":
            set("running", nil, "Starting.")
        case "vpn-online":
            set("waiting", "developerVPN", "Turn on Developer VPN for this Mac in AXe Mirror on \(phone).")
        case "vpn-disconnected":
            if tunnelUp { note("The link to \(phone) dropped", now) }
            tunnelUp = false
            transferring = false
            devices = []
            set("waiting", "developerVPN", "Developer VPN is off on \(phone). Turn it on in AXe Mirror.")
        case "vpn-connected":
            devices = [.init(id: "", name: phone)]
            note("\(phone) turned on Developer VPN", now)
            set("connected", "checking", "Checking \(phone).")
        case "waiting-for-local-disconnect":
            set("waiting", "leaveNetwork", "Unplug \(phone) and turn its Wi-Fi off for a moment, so the bridge can take over.")
        case "waiting-for-wifi":
            set("waiting", "xcode", "Waiting for Xcode to find \(phone). Keep its Wi-Fi off.")
        case "control-waiting":
            set("waiting", "joinWiFi", "Now turn Wi-Fi back on on \(phone), on this Mac's network.")
        case "handshake":
            set("connected", "xcode", "\(phone) answered. Waiting for Xcode.")
        case "advertising", "waiting", "read-failed":
            if tunnelUp { note("Xcode lost \(phone)", now) }
            tunnelUp = false
            // The steps above ask the person to do something; this only says the bridge is waiting.
            if step == nil || step == "checking" || state == "ready" { set("connected", "xcode", "Waiting for Xcode to connect to \(phone).") }
        case "ready":
            if !tunnelUp { note("Xcode connected to \(phone)", now) }
            tunnelUp = true
            set("ready", nil, "Xcode is connected to \(phone), and stays connected when it leaves this Wi-Fi.")
        case "traffic":
            let busy = event.busy ?? false
            if busy, !transferring, tunnelUp { note("Xcode is using \(phone)", now) }
            transferring = busy
        case "vpn-revoked":
            failure = "\(phone) is no longer paired."
            set("failed", nil, failure ?? "")
        case "error":
            switch event.reason {
            case "Run bridge.py capture for this device on local Wi-Fi first.":
                failure = "\(phone) has not been seen on this Wi-Fi yet. Unlock it on this Mac's network and try again."
            case "Run AXeVPNAgent/build-host.sh first.":
                failure = "This copy of AXe has no bridge."
            case "Select a paired physical device by hardware UDID.":
                failure = "Xcode does not know \(phone). Connect it to this Mac with a cable once and trust it."
            case "RemotePairing did not answer within three minutes.":
                failure = "\(phone) did not answer Xcode in three minutes."
            case .some(let reason) where reason.hasPrefix("No verified tunnel"):
                failure = "Xcode did not connect to \(phone)."
            default:
                failure = "The bridge to \(phone) stopped."
            }
            tunnelUp = false
            set("failed", nil, failure ?? "")
        case "bridge-stopped":
            // The host itself goes on: Developer VPN turned off and on again starts another try.
            tunnelUp = false
            transferring = false
            set("waiting", "reconnect", (failure.map { $0 + " " } ?? "") + "Turn Developer VPN off and on again in AXe Mirror to retry.")
            failure = nil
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
