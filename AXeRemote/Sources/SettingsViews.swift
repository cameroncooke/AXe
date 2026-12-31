import AppKit
import MirrorCore
import RemoteCore
import SwiftUI

struct SettingsPane: View {
    let tab: SettingsTab

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings()
            case .devices: DeviceSettings()
            case .macs: OtherMacsSettings()
            case .signing: SigningSettings()
            case .updates: UpdateSettings()
            case .advanced: AdvancedSettings()
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A note under a control: smaller, quieter, and it wraps.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Shown when macOS keeps the icon out of the menu bar: what happened, and the way to the switch that fixes it.
struct HiddenIconNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color("ToneWarn"))
            VStack(alignment: .leading, spacing: 3) {
                Text("macOS is hiding AXe's icon")
                    .font(.system(size: 13, weight: .semibold))
                Text("The menu lives behind that icon. In System Settings, open Menu Bar and turn on AXe under Allow in the Menu Bar.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open Menu Bar Settings…") { model.openMenuBarSettings() }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color("ToneWarn").opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color("ToneWarn").opacity(0.35), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(spacing: 18) {
            if model.iconHiddenBySystem { HiddenIconNotice() }
            Form {
                LabeledContent("Startup:") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Open AXe at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                        if let notice = model.loginNotice { Footnote(notice) }
                    }
                }
                LabeledContent("When AXe opens:") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Turn on AXe Server", isOn: $settings.startServerOnOpen)
                        Toggle("Turn on Wireless Bridge", isOn: $settings.startBridgeOnOpen)
                    }
                }
                LabeledContent("Menu bar:") {
                    Toggle("Show activity in the menu bar icon", isOn: $settings.showsActivityInIcon)
                }
                LabeledContent("Notifications:") {
                    Toggle("Tell me when a service needs attention", isOn: $settings.notifies)
                        .onChange(of: settings.notifies) { _, on in if on { model.allowNotifications() } }
                }
                Picker("When I quit:", selection: $settings.stopOnQuit) {
                    Text("Stop both services").tag(true)
                    Text("Leave them running").tag(false)
                }
                .pickerStyle(.radioGroup)
            }
        }
    }
}

struct DeviceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let devices = model.controller.devices ?? []
        let phones = (model.controller.setup?.paired ?? []).filter { $0.bridgeID != nil }
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 0) {
                if devices.isEmpty {
                    Text(model.controller.devices == nil ? "Looking for paired devices" : "No device is paired yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    Divider()
                }
                ForEach(devices) { device in
                    HStack(spacing: 12) {
                        Image(systemName: device.isMac ? "laptopcomputer" : device.name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone")
                            .font(.system(size: 22))
                            .frame(width: 28)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(device.name).font(.system(size: 13, weight: .semibold))
                                // What its app said it is. One that has not said is an older app, or has not connected since.
                                if let app = device.appTitle {
                                    Text(app).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            Text("Paired \(device.paired.formatted(.dateTime.day().month(.wide))) · \(device.hasDeveloperVPN ? "AXe Server and Wireless Bridge" : "AXe Server")")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { Task { await model.controller.unpair(device) } }
                            .controlSize(.small)
                            .accessibilityLabel("Remove \(device.name)")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    Divider()
                }
                HStack {
                    Button("Pair a Device…") { model.windows?.show(.pair) }
                        .controlSize(.small)
                    Spacer()
                    if let notice = model.controller.notice { Footnote(notice) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))

            if !phones.isEmpty {
                Form {
                    Picker("Wireless Bridge uses:", selection: Binding(get: { model.controller.setup?.phone?.id ?? "" }, set: { id in
                        Task { await model.controller.refreshSetup(BridgeChoice(viewer: id)) }
                    })) {
                        ForEach(phones) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 340)
                    // A device found over its VPN says which it is itself.
                    if let setup = model.controller.setup, setup.xcodeDevices.count > 1, setup.overVPN != true {
                        Picker("In Xcode it is:", selection: Binding(get: { setup.xcodeDevice?.udid ?? "" }, set: { udid in
                            Task { await model.controller.refreshSetup(BridgeChoice(udid: udid)) }
                        })) {
                            if setup.xcodeDevice == nil { Text("Choose a device").tag("") }
                            ForEach(setup.xcodeDevices) { Text($0.name).tag($0.udid) }
                        }
                        .frame(maxWidth: 340)
                    }
                    if let other = model.controller.bridgeServesAnother {
                        LabeledContent("") {
                            Footnote("Wireless Bridge is running for \(other.serving). Turn it off and on in the menu to use it with \(other.chosen).")
                        }
                    } else {
                        LabeledContent("") { Footnote("The bridge keeps Xcode connected to one device at a time.") }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Show this Mac to devices on this network that are looking for one to pair with", isOn: Bindable(model.settings).showsToNearby)
                Footnote("They see this Mac's name and can ask it for a code. Nothing is paired until the code is typed. A change takes effect the next time AXe Server starts.")
                    .padding(.leading, 20)
            }
        }
        .task { await model.controller.refreshDevicesAndSetup() }
    }
}

/// The Macs this one is paired with, to open their simulators here.
struct OtherMacsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let hosts = model.viewer.hosts
        VStack(alignment: .leading, spacing: 16) {
            Footnote("Macs whose simulators you can open from this one. Each needs AXe Server turned on.")
            VStack(spacing: 0) {
                if hosts.isEmpty {
                    Text("No other Mac is paired yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    Divider()
                }
                ForEach(hosts) { host in
                    HStack(spacing: 12) {
                        Image(systemName: host.name.localizedCaseInsensitiveContains("book") ? "macbook" : "desktopcomputer")
                            .font(.system(size: 20))
                            .frame(width: 28)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(host.name).font(.system(size: 13, weight: .semibold))
                            Text("Paired \(host.paired.formatted(.dateTime.day().month(.wide)))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") { model.windows?.show(.viewer(host.id)) }
                            .controlSize(.small)
                            .accessibilityLabel("Open \(host.name)'s simulators")
                        Button("Remove") {
                            model.windows?.close(.viewer(host.id))
                            model.viewer.remove(host)
                            HubState.forget(mac: host.id, in: TestHooks.defaults)
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Remove \(host.name)")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    Divider()
                }
                HStack {
                    Button("Connect to Another Mac…") { model.windows?.show(.connect) }
                        .controlSize(.small)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show other Macs in the menu", isOn: $settings.showsOtherMacsInMenu)
                Toggle("Keep a popped-out simulator in front of other windows", isOn: $settings.keepsSimulatorsInFront)
                    .onChange(of: settings.keepsSimulatorsInFront) { _, on in model.windows?.keepViewersInFront(on) }
            }
        }
    }
}

struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    private var version: String { "AXe \(AppVersion.text)" }

    var body: some View {
        let updates = model.updates
        Form {
            LabeledContent("Version:") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(version)
                    if let axe = model.controller.axeVersion {
                        Footnote(model.usesOwnAxe && model.hasOwnAxe ? "Includes the axe command line tool, \(axe)." : "Using the axe command line tool \(axe) at \(model.axe.path).")
                    }
                }
            }
            if updates.isAvailable {
                LabeledContent("Updates:") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Check for updates automatically", isOn: Binding(get: { updates.checksAutomatically }, set: { updates.checksAutomatically = $0 }))
                        Toggle("Download and install updates automatically", isOn: Binding(get: { updates.installsAutomatically }, set: { updates.installsAutomatically = $0 }))
                    }
                }
                LabeledContent("") {
                    HStack(spacing: 10) {
                        Button("Check Now") { updates.check() }
                        if let last = updates.lastCheck {
                            Footnote("Last checked \(last.formatted(.relative(presentation: .named))).")
                        }
                    }
                }
            } else {
                LabeledContent("Updates:") {
                    Footnote("This is a development build, which does not update itself.")
                }
            }
        }
    }
}

struct AdvancedSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let own = model.usesOwnAxe
        Form {
            Picker("Command line tool:", selection: Binding(get: { own }, set: { useOwn in
                if useOwn { model.useAxe(at: nil) } else { choose() }
            })) {
                Text(model.hasOwnAxe ? "Use the axe that comes with the app" : "Use the axe installed on this Mac").tag(true)
                Text("Use another copy:").tag(false)
            }
            .pickerStyle(.radioGroup)
            LabeledContent("") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(own ? "" : model.settings.axePath ?? "")
                            .font(.system(size: 12).monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: 240, height: 22, alignment: .leading)
                            .padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.4)))
                            .accessibilityLabel("Path to axe")
                        Button("Choose…", action: choose)
                    }
                    if let problem = model.controller.problem?.errorDescription { Footnote(problem) }
                }
            }
            LabeledContent("Terminal:") {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Install axe Command…") { model.installCommand() }
                    Footnote(model.commandNotice ?? "Adds axe to your path, so you and your agents can use the same copy in Terminal.")
                }
            }
            LabeledContent("Troubleshooting:") {
                HStack(spacing: 8) {
                    Button("Show Logs") { model.showLogs() }
                    Button("Show Welcome Again") { model.windows?.show(.welcome) }
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose a copy of axe"
        panel.prompt = "Use"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url { model.useAxe(at: url.path) }
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: AppIcon.image)
                .resizable()
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
            Text("AXe")
                .font(.system(size: 20, weight: .bold))
                .padding(.top, 6)
            VStack(spacing: 2) {
                Text("Version \(AppVersion.text)")
                Text("axe \(model.controller.axeVersion ?? "not found")")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .padding(.top, 8)
            Text("Open source under the GPL 3.0 licence.")
                .font(.system(size: 12))
                .padding(.top, 14)
            HStack(spacing: 16) {
                Link("Website", destination: URL(string: "https://axe-cli.com")!)
                Link("GitHub", destination: URL(string: "https://github.com/cameroncooke/AXe")!)
                Link("Acknowledgements", destination: URL(string: "https://github.com/cameroncooke/AXe/blob/main/THIRD_PARTY_LICENSES")!)
            }
            .font(.system(size: 12))
            .padding(.top, 8)
            if model.updates.isAvailable {
                Button("Check for Updates…") { model.updates.check() }
                    .padding(.top, 16)
            }
        }
        .padding(.top, 40)
        .padding(.bottom, 26)
        .frame(width: 320)
    }
}

enum AppVersion {
    /// "1.0" for a release. A build number is the version of the axe inside and one more number,
    /// which is 1 for a release; any other build is shown with its number.
    static var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty || build.hasSuffix(".1") ? version : "\(version) (\(build))"
    }
}
