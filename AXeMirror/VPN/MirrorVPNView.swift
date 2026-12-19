import NetworkExtension
import SwiftUI

/// Observe the system profile while the sheet is closed, including changes made in Settings.
struct VPNStatusMonitor: ViewModifier {
    let vpn: VPNManager

    func body(content: Content) -> some View {
        content
            .task { await vpn.load() }
            .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                vpn.refreshStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                vpn.refreshStatus()
            }
    }
}

struct DeveloperMacCard: View {
    let host: PairedHost
    let vpn: VPNManager
    let mirror: () -> Void
    let developerVPN: () -> Void
    let forget: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "macbook")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name).font(.headline)
                    Text("Paired \(host.paired.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("Forget This Mac", systemImage: "trash", role: .destructive, action: forget)
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More for \(host.name)")
            }
            .padding(.vertical, 12)
            Divider()
            Button(action: mirror) {
                MacAction(title: "Mirror", icon: "rectangle.on.rectangle") {
                    Text("Open").foregroundStyle(Color.accentColor)
                }
            }
            .accessibilityLabel("Mirror on \(host.name)")
            .accessibilityHint("Open simulators and builds.")
            .accessibilityIdentifier("home.connect")
            Divider().padding(.leading, 34)
            Button(action: developerVPN) {
                MacAction(title: "Developer VPN", icon: "lock.shield") {
                    HostVPNStatus(host: host, vpn: vpn)
                }
            }
            .accessibilityHint("Manage the VPN for \(host.name).")
            .accessibilityIdentifier("home.developerVPN")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
        .contextMenu {
            Button("Mirror", systemImage: "rectangle.on.rectangle", action: mirror)
            Button("Developer VPN", systemImage: "lock.shield", action: developerVPN)
            Button("Forget This Mac", systemImage: "trash", role: .destructive, action: forget)
        }
    }
}

private struct MacAction<Detail: View>: View {
    let title: LocalizedStringResource
    let icon: String
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 24)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title).fontWeight(.semibold).fixedSize()
                    Spacer()
                    detail.fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.semibold)
                    detail
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .multilineTextAlignment(.leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .padding(.vertical, 13)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// An active profile for a different Mac does not make this Mac connected.
private struct HostVPNStatus: View {
    let host: PairedHost
    let vpn: VPNManager

    var body: some View {
        Group {
            if host.vpnHostID == nil {
                Text("Pair again")
            } else if !vpn.preferencesLoaded {
                if vpn.problem != nil { Text("Unavailable") } else { Text("Checking") }
            } else if host.vpnHostID != vpn.hostID {
                Text("Off")
            } else if vpn.busy {
                Text("Preparing")
            } else {
                switch vpn.status {
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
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

/// This sheet controls the one system VPN. A Mirror stream never starts it.
struct MirrorVPNView: View {
    let host: PairedHost
    let vpn: VPNManager
    let hosts: [PairedHost]
    let pairAgain: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var active: Bool {
        vpn.status != .invalid && vpn.status != .disconnected
    }

    private var connectedMac: String {
        hosts.first { $0.vpnHostID == vpn.hostID }?.name ?? String(localized: "Unknown Mac")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Mac", value: host.name)
                    if vpn.preferencesLoaded {
                        LabeledContent("VPN status") {
                            HostVPNStatus(host: host, vpn: vpn)
                        }
                        if active && vpn.hostID != host.vpnHostID {
                            LabeledContent("Active VPN", value: connectedMac)
                        }
                    }
                    if let problem = vpn.problem, !vpn.preferencesLoaded || vpn.hostID == host.vpnHostID {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("The VPN is optional. You can use Mirror and install builds without it.")
                }

                if vpn.busy {
                    ProgressView("Preparing VPN")
                } else if active {
                    Section {
                        Button("Disconnect VPN from \(connectedMac)", role: .destructive) {
                            vpn.disconnect()
                        }
                        .accessibilityIdentifier("vpn.disconnect")
                        .disabled(vpn.status == .disconnecting)
                    } footer: {
                        if vpn.hostID != host.vpnHostID {
                            Text("Disconnect the current VPN before you connect to another Mac.")
                        } else if vpn.status == .connected {
                            Text("You can leave this app. Check Xcode on your Mac to confirm the device is available.")
                        }
                    }
                } else if host.vpnHostID == nil {
                    Section {
                        Button("Pair Again", systemImage: "qrcode.viewfinder") {
                            dismiss()
                            pairAgain()
                        }
                        .accessibilityIdentifier("vpn.pairAgain")
                    } footer: {
                        Text("This pairing has no VPN key. Update AXe on the Mac, then pair again.")
                    }
                } else if vpn.preferencesLoaded, let id = host.vpnHostID {
                    Section {
                        Text("Allow \(host.name) to reach this device for development. A Mac trusted by Xcode can install apps, read device information and debug your builds.")
                        Label("Connecting can disconnect another VPN and use mobile data.", systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            Task {
                                guard vpn.canEdit else { return }
                                vpn.hostID = id
                                await vpn.connect()
                            }
                        } label: {
                            Label("Connect VPN to \(host.name)", systemImage: "lock.shield")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .accessibilityIdentifier("vpn.connect")
                    } footer: {
                        Text("iOS asks for permission the first time. The VPN stays on when you close this screen.")
                    }
                } else if vpn.problem != nil {
                    Button("Try Again") { Task { await vpn.load() } }
                }
            }
            .navigationTitle("Developer VPN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
