import AppKit
import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import SimulatorsFeature
import SwiftUI

/// The window's sidebar: which Mac this is and how it is reached, then its simulators, running
/// ones first, and the apps it has builds of. One row is picked, and the rest of the window is
/// about it.
struct HubSidebar: View {
    @Environment(AppModel.self) private var model
    let host: PairedHost
    let session: StreamSession
    @Bindable var state: HubState
    let switchTo: (PairedHost) -> Void
    let connect: () -> Void

    var body: some View {
        let wanted = state.search.trimmingCharacters(in: .whitespaces)
        let matching = self.simulators.filter { wanted.isEmpty || $0.matches(wanted) }
        let (simulators, waiting) = state.listed(matching, searching: !wanted.isEmpty)
        let apps = BuildApp.group(session.builds).filter { wanted.isEmpty || $0.newest.name.localizedCaseInsensitiveContains(wanted) }
        List(selection: Binding(get: { state.place }, set: { state.pick($0, in: session) })) {
            Section {
                ForEach(simulators) { simulator in
                    SimulatorSidebarRow(simulator: simulator, doing: doing(simulator))
                        .tag(HubState.Place.simulator(simulator.udid))
                        .accessibilityIdentifier("hub.simulator.\(simulator.udid)")
                }
                if waiting > 0 {
                    Button("Show \(waiting) More") { state.showsEverySimulator = true }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(.tint).padding(.leading, 35)
                        .selectionDisabled()
                        .accessibilityIdentifier("hub.moreSimulators")
                } else if state.showsEverySimulator, wanted.isEmpty, matching.count > HubState.listedShutDown + 2 {
                    Button("Show Fewer") { state.showsEverySimulator = false }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(.tint).padding(.leading, 35)
                        .selectionDisabled()
                }
                if simulators.isEmpty { empty(wanted.isEmpty ? simulatorsNote : "No simulator matches “\(wanted)”.") }
            } header: {
                HStack {
                    Text("Simulators")
                    Spacer(minLength: 4)
                    if session.list?.runtimes.isEmpty == false {
                        Button { state.creating = true } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("New Simulator on \(host.name)")
                            .accessibilityLabel("New Simulator")
                            .accessibilityIdentifier("hub.newSimulator")
                    }
                }
            }
            if !apps.isEmpty || !wanted.isEmpty || !session.builds.isEmpty {
                Section("Builds") {
                    ForEach(apps) { app in
                        HStack(spacing: 9) {
                            BuildIcon(build: app.newest, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.newest.name).lineLimit(1)
                                Text(MirrorBuildOutline.count(of: app.builds)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(HubState.Place.app(app.id))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("hub.app.\(app.id)")
                    }
                    if apps.isEmpty { empty("No app matches “\(wanted)”.") }
                }
            }
        }
        .listStyle(.sidebar)
        // The system's own search field for a sidebar: it narrows both lists to the simulators
        // and apps whose names hold what is typed.
        .searchable(text: $state.search, placement: .sidebar, prompt: "Search")
        .safeAreaInset(edge: .top, spacing: 0) {
            macPicker.padding(.horizontal, 10).padding(.bottom, 8)
        }
        // Popped out, the window is the simulator alone: there is no sidebar to bring back.
        .toolbar(removing: state.compact ? .sidebarToggle : nil)
        // Return, or a double click, starts a simulator that is shut down.
        .contextMenu(forSelectionType: HubState.Place.self) { places in
            if case .simulator(let udid)? = places.first, places.count == 1, let simulator = self.simulators.first(where: { $0.udid == udid }) {
                menu(for: simulator)
            }
        } primaryAction: { places in
            if case .simulator(let udid)? = places.first, let simulator = self.simulators.first(where: { $0.udid == udid }) {
                state.show(simulator, in: session)
            }
        }
    }

    /// The Mac's simulators, running ones first, as it sends them. A Mac started on one simulator
    /// sends no list: the one it shows is all there is.
    private var simulators: [MirrorSimulator] {
        if let list = session.list { return list.simulators }
        guard let showing = session.showing, !showing.udid.isEmpty else { return [] }
        return [MirrorSimulator(udid: showing.udid, name: showing.name, booted: true, model: showing.model, os: showing.os)]
    }

    private var simulatorsNote: String {
        switch session.state {
        case .connected: return session.list == nil ? "Waiting for \(host.name)’s simulators…" : "\(host.name) has no simulators."
        case .connecting, .reconnecting: return "Connecting to \(host.name)…"
        case .unreachable, .refused: return "\(host.name) is not connected."
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .selectionDisabled()
    }

    /// What the Mac is doing to a simulator, in a word, while it does it.
    private func doing(_ simulator: MirrorSimulator) -> String? {
        if let action = session.busy[simulator.udid] { return action == MirrorSimulatorAction.delete ? "Deleting…" : "Shutting down…" }
        guard let progress = session.progress, progress.udid == simulator.udid else { return nil }
        switch progress.step {
        case "restarting": return "Restarting…"
        case "booting": return "Starting…"
        default: return "Opening…"
        }
    }

    @ViewBuilder
    private func menu(for simulator: MirrorSimulator) -> some View {
        let onScreen = !session.choosing && session.showing?.udid == simulator.udid
        Button(simulator.booted ? "Open" : "Start") { state.show(simulator, in: session) }
            .disabled(onScreen)
        if session.canLeaveByChoice || session.choosing {
            Button("Restart") {
                state.place = .simulator(simulator.udid)
                if onScreen { session.restartShowing() } else { session.restart(simulator) }
            }
            Button("Shut Down") {
                if onScreen { session.leave(shutDown: true) } else { session.shutDown(simulator) }
            }
            .disabled(!simulator.booted)
        }
        Divider()
        Button("Copy Simulator ID") { MirrorPlatform.current.copy(simulator.udid) }
        if session.list != nil {
            Divider()
            Button("Delete…", role: .destructive) { state.deleting = simulator }
                .disabled(onScreen)
        }
    }

    // MARK: Which Mac

    /// The Mac's name and how it is reached. The menu behind it goes to another paired Mac, or to
    /// pairing with one.
    private var macPicker: some View {
        let others = model.viewer.hosts.filter { $0.id != host.id }
        return Menu {
            Section(host.name) {
                Button("Refresh") { Task { await session.refresh() } }
                    .disabled(session.state != .connected)
            }
            if !others.isEmpty {
                Section("Other Macs") {
                    ForEach(others) { other in Button(other.name) { switchTo(other) } }
                }
            }
            Divider()
            Button("Connect to Another Mac…", action: connect)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    HStack(spacing: 4) {
                        Circle().fill(reach.colour).frame(width: 6, height: 6)
                        Text(reach.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(host.name), \(reach.text)")
        .accessibilityIdentifier("hub.mac")
    }

    /// How the Mac is reached, in a few words, with the colour of its dot.
    private var reach: (text: String, colour: Color) {
        switch session.state {
        case .connected:
            let stats = session.stats
            return (stats.roundTripMs > 0 ? "Connected, \(stats.roundTripMs) ms" : "Connected", .green)
        case .connecting: return ("Connecting…", .orange)
        case .reconnecting: return ("Reconnecting…", .orange)
        case .unreachable, .refused: return ("Not connected", .red)
        }
    }
}

/// One simulator in the sidebar: a round glyph of its kind, blue while it runs, its name, what
/// it is doing, and its iOS version at the end.
private struct SimulatorSidebarRow: View {
    let simulator: MirrorSimulator
    let doing: String?

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: simulator.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(simulator.booted ? Color.white : Color.secondary)
                .frame(width: 26, height: 26)
                .background(simulator.booted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(simulator.name).lineLimit(1)
                Text(doing ?? (simulator.booted ? "Running" : "Shut down")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(simulator.os.split(separator: " ").last.map(String.init) ?? simulator.os)
                .font(.caption.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.vertical, 2)
        .opacity(simulator.booted || doing != nil ? 1 : 0.7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(simulator.name), \(simulator.os)")
        .accessibilityValue(doing ?? (simulator.booted ? "Running" : "Shut down"))
    }
}
