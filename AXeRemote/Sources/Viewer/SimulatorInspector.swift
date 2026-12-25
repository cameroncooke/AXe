import AppKit
import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import SimulatorsFeature
import SwiftUI

/// The inspector beside a simulator: what it is, how this Mac reaches it, and the builds its Mac
/// has. The facts are the ones the iPhone app lists on its Info sheet (`SimulatorFacts`).
struct SimulatorInspector: View {
    let host: PairedHost
    let session: StreamSession
    @Bindable var state: HubState
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $state.tab) {
                ForEach(HubState.SimulatorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .accessibilityIdentifier("hub.inspector.tabs")
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch state.tab {
                    case .info: info
                    case .connection: connection
                    case .builds: builds
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: Info

    /// The simulator the inspector is about: the one picked and not open, or the one on screen.
    @ViewBuilder
    private var info: some View {
        if let waiting = state.waiting(in: session) {
            FactCard(facts: [("Name", waiting.name), ("Device", waiting.model), ("Version", waiting.os),
                             ("State", waiting.booted ? "Running" : "Shut down")])
            idCard(waiting.udid)
            FactCard(facts: [("On", host.name)])
            HStack(spacing: 8) {
                Button { state.show(waiting, in: session) } label: {
                    Label(waiting.booted ? "Open" : "Start", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                if waiting.booted {
                    Button { session.shutDown(waiting) } label: { Label("Shut Down", systemImage: "power").frame(maxWidth: .infinity) }
                }
            }
            .controlSize(.large)
        } else if session.state == .connected, !session.choosing, let showing = session.showing {
            FactCard(facts: SimulatorFacts.simulator(session).map { ($0.name, $0.value) })
            if !showing.udid.isEmpty { idCard(showing.udid) }
            FactCard(facts: [("On", host.name)])
            if session.canLeaveByChoice {
                HStack(spacing: 8) {
                    Button { session.restartShowing() } label: { Label("Restart", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("hub.restart")
                    Button { session.leave(shutDown: true) } label: { Label("Shut Down", systemImage: "power").frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("hub.shutDown")
                }
                .controlSize(.large)
                Text("Restarting closes the apps running in it. Nothing saved in it is lost either way.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if state.capturesKeyboard {
                Text("Click the picture and this Mac’s keyboard types in the simulator. Hold Option for two fingers.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Pick a simulator in the sidebar to see what it is.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func idCard(_ udid: String) -> some View {
        Button {
            MirrorPlatform.current.copy(udid)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(copied ? "Simulator ID copied" : "Simulator ID").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption).foregroundStyle(copied ? Color.green : Color.accentColor)
                }
                Text(udid).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).foregroundStyle(.primary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy the simulator’s ID, to paste where an agent or a command needs it")
        .accessibilityLabel("Copy simulator ID \(udid)")
        .accessibilityIdentifier("hub.copyID")
    }

    // MARK: Connection

    @ViewBuilder
    private var connection: some View {
        let stats = session.stats
        FactCard(facts: SimulatorFacts.connection(session, macName: host.name).map { ($0.name, $0.value) })
        if session.state == .connected {
            FactCard(facts: [("Frames", stats.framesPerSecond > 0 ? "\(stats.framesPerSecond) a second" : "Still"),
                             ("Data", String(format: "%.1f megabits a second", stats.megabits)),
                             ("Round trip", stats.roundTripMs > 0 ? "\(stats.roundTripMs) ms" : "")])
            if let load = session.hostLoad {
                FactCard(facts: [("\(host.name) is", load.busy ? String(format: "Very busy (load %.1f a core)", load.load) : "Not busy")])
            }
        } else {
            Text(session.statusLine).font(.callout).foregroundStyle(.secondary)
        }
        Text("A still screen sends no frames, so the rate is shown only while the picture moves.")
            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Builds

    /// The Mac's apps, each with its newest build: a click goes to the app's builds.
    @ViewBuilder
    private var builds: some View {
        let apps = BuildApp.group(session.builds)
        if apps.isEmpty {
            Text("\(host.name) has published no builds.").font(.callout).foregroundStyle(.secondary)
            Text("Builds published there with axe remote build are listed here, to pass on to an iPhone or iPad.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(apps) { app in
                Button { state.place = .app(app.id) } label: {
                    HStack(spacing: 10) {
                        BuildIcon(build: app.newest, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.newest.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text("\(app.newest.versionText) · \(MirrorBuildOutline.count(of: app.builds))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hub.inspector.app.\(app.id)")
            }
        }
    }
}

/// A card of facts, one to a row: its name on the left, its value on the right. A fact with
/// nothing to say is left out, and a card with none is not drawn.
struct FactCard: View {
    let facts: [(name: String, value: String)]

    init(facts: [(String, String)]) {
        self.facts = facts.filter { !$0.1.isEmpty }.map { (name: $0.0, value: $0.1) }
    }

    var body: some View {
        if !facts.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(fact.name).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 6)
                        Text(fact.value).font(.system(size: 12)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .accessibilityElement(children: .combine)
                    if index < facts.count - 1 { Divider().padding(.leading, 10) }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }
}
