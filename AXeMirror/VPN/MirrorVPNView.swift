import MirrorCore
import MirrorProtocol
import MirrorUI
import NetworkExtension
import SwiftUI

/// Observe the system profile while the sheet is closed, including changes made in Settings.
struct VPNStatusMonitor: ViewModifier {
    let vpn: VPNManager

    func body(content: Content) -> some View {
        content
            .task {
                await vpn.load()
                await AppVPN.shared.resumeAfterUpdate()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                vpn.refreshStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                vpn.refreshStatus()
            }
    }
}

/// The Developer VPN as a Mac's screen shows it, beside Simulators and Apps (`HubDoor`).
@MainActor
enum DeveloperVPNDoor {
    static func make(model: MirrorModel, hostID: String, pairAgain: @escaping () -> Void) -> HubDoor {
        let vpn = AppVPN.shared.manager
        return HubDoor(title: "Developer VPN", icon: "lock.shield.fill", tint: .green) {
            AnyView(DeveloperVPNStatus(model: model, hostID: hostID, vpn: vpn))
        } content: {
            AnyView(DeveloperVPNPanel(model: model, hostID: hostID, vpn: vpn, pairAgain: pairAgain))
        }
    }
}

/// The Mac as the app knows it now: what it said on connecting may have just changed it.
private struct DeveloperVPNStatus: View {
    let model: MirrorModel
    let hostID: String
    let vpn: VPNManager

    var body: some View {
        if let host = model.hosts.first(where: { $0.id == hostID }) {
            // Connected is the first step of several: the row says the one in hand, so that
            // "Connected" is not read as "done" from outside the VPN's own screen.
            if vpn.preferencesLoaded, !vpn.busy, vpn.status == .connected, host.vpnHostID != nil,
               host.vpnHostID == vpn.hostID,
               let progress = BridgeProgress(model.bridge[host.id], vpnConnected: true, reconnecting: false,
                                             onWiFi: WiFiState.shared.on, mobileData: WiFiState.shared.mobileData,
                                             asked: BridgeAsks.shared.asked) {
                BridgeStatus(progress: progress)
            } else {
                HostVPNStatus(host: host, vpn: vpn)
            }
        }
    }
}

/// The bridge's step in a few words, for the Developer VPN's row on a Mac's screen.
private struct BridgeStatus: View {
    let progress: BridgeProgress

    var body: some View {
        switch progress.outcome {
        case .ready, .here:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                Text("Xcode connected")
            }
            .foregroundStyle(.green)
        case .failed, .unpairable:
            Text("Needs attention").foregroundStyle(.orange)
        case .steps:
            if progress.mark == .act, case .ask(let ask) = progress.current {
                switch ask {
                case .pair: Text(progress.pairingCode != nil ? "Type the code in Settings" : progress.pairFailed ? "Pairing did not finish" : "Pair with Xcode").foregroundStyle(.orange)
                case .unplug: Text("Unplug this device").foregroundStyle(.orange)
                case .wifiOff: Text("Turn Wi-Fi off").foregroundStyle(.orange)
                case .wifiOn: Text("Join a Wi-Fi network").foregroundStyle(.orange)
                }
            } else {
                Text(progress.findingOut ? "Checking with Xcode" : "Connecting Xcode").foregroundStyle(.secondary)
            }
        }
    }
}

/// On the list of Macs: the one the VPN is connected to says so where its pairing date was.
struct MacSubtitle: View {
    let host: PairedHost
    let vpn: VPNManager

    var body: some View {
        if host.vpnHostID != nil, host.vpnHostID == vpn.hostID, vpn.status == .connected {
            Label("Developer VPN on", systemImage: "lock.shield.fill").foregroundStyle(.green)
        } else {
            Text("Paired \(host.paired.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.secondary)
        }
    }
}

/// An active profile for a different Mac does not make this Mac connected.
private struct HostVPNStatus: View {
    let host: PairedHost
    let vpn: VPNManager
    /// The Mac the VPN is on for, when that is not this one and there is room to say so.
    var elsewhere: String?

    var body: some View {
        Group {
            if host.vpnHostID == nil {
                Text("Not set up")
            } else if !vpn.preferencesLoaded {
                if vpn.problem != nil { Text("Unavailable") } else { Text("Checking") }
            } else if host.vpnHostID != vpn.hostID {
                if let elsewhere { Text("On for \(elsewhere)") } else { Text("Off") }
            } else if vpn.busy {
                Text("Preparing")
            } else {
                switch vpn.status {
                case .connected:
                    // A stack, not a Label: as a form row's value a Label is given a row's room
                    // of its own, which left this row four rows tall and empty under its words.
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Connected")
                    }
                    .foregroundStyle(.green)
                case .connecting: Text("Connecting")
                case .reasserting: Text("Reconnecting")
                case .disconnecting: Text("Disconnecting")
                case .disconnected, .invalid: Text("Off")
                @unknown default: Text("Unknown")
                }
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// One row that says what is in the way and what to do: a heading with its words under it, the
/// two in line, beside an icon.
private struct Notice: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    let icon: String
    let tint: Color

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).font(.headline).foregroundStyle(tint)
        }
    }
}

/// How far connecting Xcode has got, from the tap on Connect to the end, as steps for the device
/// that has to do them: the VPN, then Xcode, which connects by itself on whatever network this
/// device is on. A step for its owner is listed only once the Mac has asked for it, which it
/// does only on evidence that it is needed. Nothing for a Mac that does not say, and for a state
/// this app does not know.
private struct BridgeProgress: Equatable {
    /// A step is done, is this device's owner's to do, is the Mac's to finish, or is still to come.
    enum Mark { case done, act, wait, later }
    /// `here`: Xcode has this device on the network it is on, and nothing is asked of it.
    /// `unpairable`: Xcode on the Mac does not know this device, and that Mac cannot pair from afar.
    enum Outcome { case steps, ready, here, failed, unpairable }
    /// What the Mac may ask for: this device paired with its Xcode, which is done in Settings
    /// here, a cable out, Wi-Fi off for a minute so that Xcode lets go of a connection it holds
    /// on this network, or any Wi-Fi network joined.
    enum Ask: String { case pair, unplug, wifiOff, wifiOn }
    enum Row: Hashable { case vpn, ask(Ask), xcode, free }

    var outcome = Outcome.steps
    /// The step in hand, and whose move it is.
    var current = Row.vpn
    var mark = Mark.later
    /// The steps asked for so far, in the order asked.
    var asked: [Ask] = []
    /// The VPN lost its Mac and is finding it again.
    var reconnecting = false
    /// This device has no network at all, which only its owner can change.
    var offline = false
    /// This device has mobile data to move to.
    var mobileData = true
    /// Xcode has let go of this device and is finding it through the bridge.
    private var finding = false
    /// The code to type in Settings for the pairing under way, made by the Mac.
    var pairingCode: String?
    /// Whether Xcode on the Mac trusts this device, as the Mac says it: "unknown" while it is
    /// finding out, "paired", "notPaired", "pairing", "pairFailed". None from a Mac that does
    /// not say.
    var xcode: String?

    /// Pairing is listed while it is asked for and once the Mac says it is done. A Mac that
    /// asked for it and then started over has not paired anything, and is not shown as if it had.
    var rows: [Row] {
        let listed = asked.filter { $0 != .pair || current == .ask(.pair) || xcode == "paired" || xcode == nil }
        return [.vpn] + listed.map(Row.ask) + [.xcode, .free]
    }

    /// The Mac does not yet know whether its Xcode has met this device.
    var findingOut: Bool { xcode == "unknown" && current == .xcode }
    var pairFailed: Bool { xcode == "pairFailed" && current == .ask(.pair) && pairingCode == nil }

    /// The step the Mac asks for now, to be remembered.
    var asking: String? {
        if case .ask(let ask) = current { ask.rawValue } else { nil }
    }

    init?(_ bridge: MirrorBridgeState?, vpnConnected: Bool, reconnecting: Bool, onWiFi: Bool, mobileData: Bool, asked: [String]) {
        guard let bridge, bridge.running, bridge.other == nil else { return nil }
        self.asked = asked.compactMap(Ask.init)
        self.mobileData = mobileData
        xcode = bridge.xcode
        guard vpnConnected else {
            self.reconnecting = reconnecting
            offline = reconnecting && !onWiFi && !mobileData
            mark = offline ? .act : .wait
            return
        }
        func ask(_ ask: Ask, _ mark: Mark) {
            if !self.asked.contains(ask) { self.asked.append(ask) }
            (current, self.mark) = (.ask(ask), mark)
        }
        switch (bridge.state, bridge.step) {
        case ("ready", _):
            outcome = .ready
            (current, mark) = (.free, .done)
        case (_, "reconnect"), ("failed", _):
            outcome = .failed
        case (_, "pairUnavailable"):
            outcome = .unpairable
        case (_, "pairXcode"):
            ask(.pair, .act)
            pairingCode = bridge.pairingCode
        case (_, "unplug"):
            ask(.unplug, .act)
        case (_, "here"), (_, "leaveNetwork") where !mobileData:
            // Wi-Fi off would leave a device without mobile data with no network, and it has no
            // need of it: on its next Wi-Fi network Xcode connects through the VPN by itself.
            outcome = .here
            (current, mark) = (.free, .done)
        case (_, "leaveNetwork"):
            ask(.wifiOff, onWiFi ? .act : .wait)
        case ("waiting", "xcode"):
            ask(.wifiOff, .wait)
            finding = true
        case (_, "joinWiFi"):
            ask(.wifiOn, onWiFi ? .wait : .act)
        case (_, "checking"), (_, "developerVPN"), (_, "moving"), (_, "xcode"):
            // The Mac has the VPN, or is about to notice it: Xcode connects by itself from here,
            // and nothing is asked until the Mac knows that something is needed.
            (current, mark) = (.xcode, .wait)
        default:
            return nil
        }
    }

    func mark(_ row: Row) -> Mark {
        if outcome == .ready || outcome == .here { return .done }
        let rows = rows
        guard let own = rows.firstIndex(of: row), let now = rows.firstIndex(of: current) else { return .later }
        // The Mac asks for one thing at a time: a step it asked for and no longer does is behind it.
        if case .ask = row, row != current { return .done }
        if own < now { return .done }
        return own == now ? mark : .later
    }

    /// What the step in hand asks for or waits for, and why.
    func text(mac: String) -> LocalizedStringKey {
        switch (current, mark) {
        case (.vpn, _) where offline:
            "This device has no network. Turn Wi-Fi back on, or join a hotspot. The VPN connects again by itself."
        case (.vpn, _) where reconnecting:
            "The connection to \(mac) dropped. It is being made again, with nothing to do here."
        case (.vpn, _):
            "Connecting to \(mac). iOS asks for permission the first time."
        case (.ask(.pair), _) where pairingCode != nil:
            "Type this code in Settings to finish. \(mac) made it for this pairing, and it works once."
        case (.ask(.pair), _) where pairFailed:
            "This device is not paired with Xcode on \(mac) yet: the last try did not finish. Open Settings › Privacy & Security › Developer Mode and tap \(mac) under Other Devices again."
        case (.xcode, _) where findingOut:
            "\(mac) is checking whether its Xcode has met this device. If it has not, the next step here is to pair them."
        case (.ask(.pair), _):
            "Xcode on \(mac) has not met this device, and pairs with it once before it can install or debug apps. Open Settings › Privacy & Security › Developer Mode, tap \(mac) under Other Devices and enter this device's passcode. The code to type next appears here and in a notification."
        case (.ask(.unplug), _):
            "Xcode on \(mac) is using the cable. Unplug this device, so that Xcode reaches it through the VPN."
        case (.ask(.wifiOff), .act):
            "Xcode on \(mac) still reaches this device on this network, and keeps to that for as long as it works. Turn Wi-Fi off for a minute so that it lets go. Unplug this device from \(mac) too if it is plugged in."
        case (.ask(.wifiOff), _) where finding:
            "Keep Wi-Fi off a little longer. Xcode on \(mac) has let go and is finding this device through the VPN."
        case (.ask(.wifiOff), _):
            "Wi-Fi is off. Xcode on \(mac) takes up to a minute to notice."
        case (.ask(.wifiOn), .act):
            "On mobile data alone this device refuses a new connection from Xcode. Join any Wi-Fi network or another phone's hotspot, not only the one \(mac) is on. You can leave it once Xcode is connected."
        case (.ask(.wifiOn), _):
            "Wi-Fi is on. Xcode is connecting through the VPN, which takes a few seconds."
        default:
            "\(mac) is connecting Xcode to this device. There is nothing to do here."
        }
    }
}

/// The steps as a list, from the tap on Connect to the end: the ones done, the one in hand with
/// what it waits for and for how long it has, and the ones to come. The list stays when all of
/// it is done, so that what was done can be read and not only that it is over.
private struct BridgeSteps: View {
    let progress: BridgeProgress
    let mac: String
    /// One wait is one count, whatever the Mac says part of the way through it.
    private var wait: String { "\(mac) \(progress.current) \(progress.mark)" }

    private var done: Bool { progress.outcome == .ready || progress.outcome == .here }

    var body: some View {
        Section {
            ForEach(progress.rows, id: \.self) { row in
                self.row(row)
            }
        } header: {
            Text(heading).animation(nil, value: progress)
        }
        .onChange(of: wait, initial: true) {
            BridgeClock.shared.follow(wait)
            BridgeAsks.shared.note(progress.asking)
        }
    }

    private var heading: LocalizedStringKey {
        done ? "Xcode is connected" : progress.current == .ask(.pair) ? "Pairing with Xcode" : "Connecting Xcode"
    }

    private func title(_ row: BridgeProgress.Row) -> LocalizedStringKey {
        switch row {
        case .vpn:
            if progress.current != .vpn { "VPN connected" } else if progress.offline { "Turn Wi-Fi back on" } else if progress.reconnecting { "Reconnecting the VPN" } else { "Connect the VPN" }
        case .ask(.pair):
            if progress.current != row { "Paired with Xcode" } else if progress.pairingCode != nil { "Type the code in Settings" } else if progress.pairFailed { "Pairing did not finish" } else { "Not paired with Xcode yet" }
        case .ask(.unplug): "Unplug this device"
        case .ask(.wifiOff): "Turn Wi-Fi off"
        case .ask(.wifiOn): "Join a Wi-Fi network"
        case .xcode: done ? "Xcode connected" : progress.findingOut ? "Checking with Xcode" : "Xcode connects"
        case .free: progress.outcome == .here ? "Nothing else to do" : "Go anywhere"
        }
    }

    /// Where all of this leads, said from the start, and what it does not cover, said at the end:
    /// a connection that is up carries on over mobile data, and a new one does not start there.
    private var leads: LocalizedStringKey {
        if progress.outcome == .here {
            return "Xcode on \(mac) reaches this device on this network. On another Wi-Fi network or a hotspot it connects through the VPN by itself. Leave the VPN on."
        }
        if done, !progress.mobileData {
            return "Xcode on \(mac) builds, runs and debugs on this device, and connects again by itself on any other Wi-Fi network or hotspot. Leave the VPN on."
        }
        return done
            ? "Xcode on \(mac) builds, runs and debugs on this device, and stays connected on mobile data and other networks. After the VPN has been off, Xcode connects again when this device is on any Wi-Fi network or hotspot."
            : "Xcode stays connected as you move to mobile data and other networks."
    }

    private func row(_ row: BridgeProgress.Row) -> some View {
        let mark = progress.mark(row)
        let inHand = !done && row == progress.current && mark != .later
        // The last row is what the rest is for: once it is reached it is the news.
        let news = inHand || (done && row == .free)
        return Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(row))
                    .font(news ? .headline : .body)
                    .foregroundStyle(mark == .later ? .secondary : .primary)
                if row == .free {
                    Text(leads).font(news ? .body : .subheadline).foregroundStyle(.secondary)
                }
                if inHand {
                    if row == .ask(.pair), let code = progress.pairingCode {
                        Text(PairingEvent.spaced(code))
                            .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("vpn.pairingCode")
                            .onAppear { PairingCodeBanner.codeOnScreen = true }
                            .onDisappear { PairingCodeBanner.codeOnScreen = false }
                    }
                    Text(progress.text(mac: mac)).foregroundStyle(.secondary)
                    if mark == .wait {
                        Text("Waiting \(Text(BridgeClock.shared.since, style: .timer))")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } icon: {
            switch mark {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .act: Image(systemName: "arrow.right.circle.fill").foregroundStyle(.orange)
            case .wait: ProgressView()
            case .later: Image(systemName: "circle").foregroundStyle(.tertiary)
            }
        }
        // What is in a step, its words, tick or code, is simply there: one line of text
        // fading into another in the same place reads as a smear. The form moves the rows.
        .animation(nil, value: progress)
        .accessibilityIdentifier("vpn.step.\(identifier(row))")
    }

    private func identifier(_ row: BridgeProgress.Row) -> String {
        switch row {
        case .vpn: "vpn"
        case .ask(let ask): ask.rawValue
        case .xcode: "xcode"
        case .free: "free"
        }
    }
}

/// Controls the one system VPN, for one Mac. A Mirror stream never starts it.
struct DeveloperVPNPanel: View {
    let model: MirrorModel
    let hostID: String
    let vpn: VPNManager
    let pairAgain: () -> Void
    private var active: Bool {
        vpn.status != .invalid && vpn.status != .disconnected
    }

    private var connectedMac: String {
        model.hosts.first { $0.vpnHostID == vpn.hostID }?.name ?? String(localized: "Unknown Mac")
    }

    var body: some View {
        if let host = model.hosts.first(where: { $0.id == hostID }) {
            form(host)
        }
    }

    /// The steps for this Mac, while its VPN is being connected and once it is.
    private func progress(_ host: PairedHost) -> BridgeProgress? {
        guard vpn.hostID == host.vpnHostID, host.vpnHostID != nil else { return nil }
        let connected = vpn.status == .connected && !vpn.busy
        guard connected || vpn.busy || vpn.status == .connecting || vpn.status == .reasserting else { return nil }
        return BridgeProgress(model.bridge[host.id], vpnConnected: connected, reconnecting: vpn.status == .reasserting,
                              onWiFi: WiFiState.shared.on, mobileData: WiFiState.shared.mobileData, asked: BridgeAsks.shared.asked)
    }

    private func form(_ host: PairedHost) -> some View {
        Form {
            Section {
                // Always there, so nothing arrives late and moves what is under it.
                LabeledContent("VPN status") {
                    HostVPNStatus(host: host, vpn: vpn, elsewhere: active && !vpn.busy ? connectedMac : nil)
                }
                // A Mac without the VPN has nothing that can go wrong with it here: the section
                // below says what to do, and a fault of the VPN itself is not its news.
                if let problem = vpn.problem, host.vpnHostID != nil,
                   !vpn.preferencesLoaded || vpn.hostID == host.vpnHostID {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
                // The tunnel waited for the Mac and gave up. Said until the next try, unless the
                // Mac has since said why, which is said below in its place.
                if vpn.noAnswer, !active, !vpn.busy, vpn.hostID == host.vpnHostID, model.bridge[host.id]?.running != false {
                    Label("\(host.name) did not answer. Check that Wireless Bridge is on in AXe on that Mac, then try again.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("vpn.noAnswer")
                }
            } footer: {
                Text("Lets Xcode on \(host.name) reach this device from anywhere. It is optional, and in beta.")
            }

            // From the tap on Connect the steps are a list, with the VPN itself as the first of
            // them: nothing arrives late, and a wait is a row like any other.
            if let progress = progress(host) {
                switch progress.outcome {
                case .steps, .ready, .here:
                    BridgeSteps(progress: progress, mac: host.name)
                case .unpairable:
                    Section {
                        Notice(title: "Xcode on \(host.name) has not met this device",
                               text: "That Mac cannot pair with it from here: AXe there says why. Connect this device to it with a cable once and trust it, then connect the VPN again.",
                               icon: "exclamationmark.circle.fill", tint: .orange)
                    }
                    .accessibilityIdentifier("vpn.unpairable")
                case .failed:
                    Section {
                        Notice(title: "The bridge did not finish",
                               text: "Disconnect the VPN and connect again to retry. AXe on \(host.name) says what went wrong.",
                               icon: "exclamationmark.circle.fill", tint: .orange)
                    }
                    .accessibilityIdentifier("vpn.step")
                }
            } else if vpn.busy {
                // A Mac that does not say how far its bridge has got has no list to head.
                Section {
                    Label {
                        Text("Preparing VPN")
                    } icon: {
                        ProgressView()
                    }
                }
            }

            if vpn.busy {
                // Said above: as the list's first step, or as a row of its own.
            } else if active, vpn.hostID == host.vpnHostID {
                Section {
                    Button("Disconnect VPN from \(host.name)", role: .destructive) {
                        vpn.disconnect()
                    }
                    .accessibilityIdentifier("vpn.disconnect")
                    .disabled(vpn.status == .disconnecting)
                } footer: {
                    if vpn.status == .connected, model.bridge[host.id] == nil {
                        // The Mac has not said how far it has got: it is not connected, or is older.
                        Text("You can leave this app. Check Xcode on your Mac to confirm the device is available.")
                    }
                }
            } else if host.vpnHostID == nil {
                Section {
                    Text(host.developerVPNNotSetUp)
                        .accessibilityIdentifier("vpn.notSetUp")
                    if host.developerVPNNeedsPairing {
                        Button("Pair Again", systemImage: "qrcode.viewfinder", action: pairAgain)
                            .accessibilityIdentifier("vpn.pairAgain")
                    }
                }
            } else if host.vpnHostID != nil, let other = model.bridge[host.id]?.other {
                // Connecting would wait and give up: the bridge answers one device.
                Section {
                    Notice(title: "Wireless Bridge on \(host.name) is set up for \(other)",
                           text: "It keeps Xcode connected to one device at a time. To use it with this one, choose it in AXe on that Mac, under Settings, then turn Wireless Bridge off and on.",
                           icon: "exclamationmark.circle.fill", tint: .orange)
                }
                .accessibilityIdentifier("vpn.bridgeOther")
            } else if host.vpnHostID != nil, model.bridge[host.id]?.running == false {
                // Nothing to connect to: said now, and not after the tunnel has waited and given up.
                Section {
                    if model.bridge[host.id]?.state == "failed" {
                        // On, and stopped by a fault: turning it on is not what it needs.
                        Notice(title: "Wireless Bridge needs attention on \(host.name)",
                               text: "It is on and has stopped. AXe in that Mac's menu bar says why. This screen follows when it runs again.",
                               icon: "exclamationmark.circle.fill", tint: .orange)
                    } else {
                        Notice(title: "Wireless Bridge is off on \(host.name)",
                               text: "Turn on Wireless Bridge from AXe in that Mac's menu bar. This screen follows when it is on.",
                               icon: "exclamationmark.circle.fill", tint: .orange)
                    }
                }
                .accessibilityIdentifier("vpn.bridgeOff")
            } else if vpn.preferencesLoaded, let id = host.vpnHostID {
                Section {
                    Text("Allow \(host.name) to reach this device for development. A Mac trusted by Xcode can install apps, read device information and debug your builds.")
                    if active {
                        Label("The VPN reaches one Mac at a time. Switching turns it off for \(connectedMac).",
                              systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Connecting can disconnect another VPN and use mobile data.", systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task {
                            // The VPN reaches one Mac at a time: on for another Mac, it is moved.
                            let peer = model.hosts.first { $0.id == hostID && $0.vpnHostID == id }
                            await vpn.switchTo(id, pairingRelay: peer?.hello?.has(.pairingRelay) == true,
                                               deviceDiscovery: peer?.hello?.has(.deviceDiscovery) == true)
                        }
                    } label: {
                        // Words alone. In a form a Label keeps a column for its icon and tints it
                        // with the accent colour: on this button that is blue on blue, an icon
                        // nobody sees with the words pushed off centre beside it.
                        Group {
                            if active {
                                Text("Switch VPN to \(host.name)")
                            } else {
                                Text("Connect VPN to \(host.name)")
                            }
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier(active ? "vpn.switch" : "vpn.connect")
                } footer: {
                    Text("iOS asks for permission the first time. The VPN stays on when you close this screen. It carries traffic between this device and \(host.name) only, and AXe collects none of it.")
                }
            } else if vpn.problem != nil {
                Button("Try Again") { Task { await vpn.load() } }
            }
        }
        // Only the list itself moves: a step added or taken away, or another one taken in hand.
        .animation(.snappy(duration: 0.3), value: progress(host)?.rows)
        .animation(.snappy(duration: 0.3), value: progress(host)?.current)
        // What was asked belongs to one connection: the next one starts with nothing asked.
        .onChange(of: active, initial: true) {
            if !active { BridgeAsks.shared.clear() }
        }
    }
}
