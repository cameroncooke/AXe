import NetworkExtension
import SwiftUI

@main
struct AgentApp: App {
    @State private var vpn = VPNManager()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Form {
                    TunnelStatus(status: vpn.status, busy: vpn.busy)
                    if let problem = vpn.problem {
                        Section {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
#if !targetEnvironment(simulator)
                            if !vpn.preferencesLoaded {
                                Button("Try Again") { Task { await vpn.load() } }
                            }
#endif
                        }
                    }
                    if !vpn.deviceID.isEmpty {
                        DeviceIdentity(deviceID: vpn.deviceID)
                        HostIdentity(vpn: vpn)
                        TunnelControls(vpn: vpn)
                        DeveloperServiceSection()
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle("AXe VPN Agent")
                .task { await vpn.load() }
                .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                    vpn.refreshStatus()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    vpn.refreshStatus()
                }
            }
        }
    }
}

private struct DeveloperServiceSection: View {
    @State private var checking = false
    @State private var result = ""

    var body: some View {
        Section {
            Button("Check Apple service") {
                checking = true
                Task {
                    result = await DeveloperServiceCheck.run()
                    checking = false
                }
            }
            .disabled(checking)
            if checking { ProgressView() }
            if !result.isEmpty { Text(result).font(.footnote.monospaced()) }
        } header: {
            Text("Xcode connection")
        } footer: {
            Text("Check the local pairing service on port 49152. The VPN also reports this result to your paired Mac when the network changes.")
        }
    }
}

private struct TunnelStatus: View {
    let status: NEVPNStatus
    let busy: Bool

    private var title: LocalizedStringResource {
        if busy { return "Preparing VPN" }
        switch status {
        case .connected: return "VPN connected"
        case .connecting: return "Connecting"
        case .disconnecting: return "Disconnecting"
        case .reasserting: return "Reconnecting"
        case .invalid: return "Set up your VPN"
        case .disconnected: return "VPN disconnected"
        @unknown default: return "VPN status unknown"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: status == .connected ? "lock.shield.fill" : "network")
                .font(.largeTitle)
                .foregroundStyle(status == .connected ? Color.green : .accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if status == .connected {
                    Text("You can leave this app. Check the device in Xcode on your Mac.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if status == .invalid || status == .disconnected {
                    Text("Exchange public IDs with your paired Mac.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if busy || [.connecting, .disconnecting, .reasserting].contains(status) {
                ProgressView()
            }
        }
        .padding(.vertical, 8)
    }
}

private struct DeviceIdentity: View {
    let deviceID: String
    @State private var copied = false

    var body: some View {
        Section {
            Text(verbatim: deviceID)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = deviceID
                copied = true
            } label: {
                if copied {
                    Label("Copied", systemImage: "checkmark")
                } else {
                    Label("Copy Device ID", systemImage: "doc.on.doc")
                }
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } header: {
            Label("This device", systemImage: "iphone")
        } footer: {
            Text("Add this ID to AXe Server on your Mac.")
        }
    }
}

private struct HostIdentity: View {
    @Bindable var vpn: VPNManager

    var body: some View {
        Section {
            TextField("Paste the Mac ID", text: $vpn.hostID, axis: .vertical)
                .font(.system(.callout, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(!vpn.canEdit)
        } header: {
            Label("Mac ID", systemImage: "macbook")
        } footer: {
            if !vpn.hostID.isEmpty, let issue = vpn.validationProblem {
                Text(issue).foregroundStyle(.red)
            } else {
                Text("Verify this ID against the one shown by AXe Server. Only use a Mac you trust.")
            }
        }
    }
}

private struct TunnelControls: View {
    let vpn: VPNManager

    var body: some View {
        Section {
            if vpn.status == .disconnected || vpn.status == .invalid {
                Button {
                    Task { await vpn.connect() }
                } label: {
                    Label("Connect", systemImage: "power")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vpn.preferencesLoaded || vpn.busy || vpn.validationProblem != nil)
            } else {
                Button(role: .destructive) {
                    vpn.disconnect()
                } label: {
                    Label("Disconnect", systemImage: "power")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(vpn.busy || vpn.status == .disconnecting)
            }
        } footer: {
            Text("Starting this VPN can disconnect another VPN. iOS asks for permission the first time.")
        }
        .controlSize(.large)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}
