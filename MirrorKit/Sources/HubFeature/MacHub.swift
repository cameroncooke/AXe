import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SimulatorsFeature
import SwiftUI

/// The first screen on a Mac that lets its viewer choose: what the Mac offers, Simulators and
/// Apps, and whatever the platform adds (`HubDoor`: the iPhone app's Developer VPN), under the
/// Mac's name and how this device reaches it. Everything a Mac is for is on this one screen.
///
/// Where the screen has the width (an unfolded iPhone Duo or an iPad held sideways), they are
/// down one side and what the chosen one holds is beside them. Nothing unfolds and nothing moves.
/// An app opens on a screen of its own (`BuildsPlace`).
///
/// Where it has not, Simulators and the platform's section are doors to screens of their own, and
/// Apps is a heading: tapping it brings the Mac's apps out under it and folds them away again.
/// They are folded away to begin with.
public struct MacHub: View {
    public let session: StreamSession
    public let macName: String
    @Binding public var path: [HubPlace]
    /// What the platform adds beside Simulators and Apps.
    public var extra: HubDoor?
    /// Further sections, under it: Signing. Each is a row and a screen like the others, and
    /// unlike the platform's own it is only here, on the Mac's menu, while the Mac is reached.
    public var more: [HubDoor] = []
    /// On a wide screen: which of those is the one shown beside the menu, if one is.
    @State private var moreChosen: Int?
    /// Leaves this Mac.
    public let close: () -> Void
    /// On a wide screen: the platform's section is the one shown beside the menu. Kept by the
    /// screen this is on, which has to know that section is open when the Mac drops away.
    @Binding private var extraChosen: Bool
    /// Whether the apps are shown: under their heading on a narrow screen, or as what is beside
    /// the menu on a wide one, where Simulators is shown otherwise. Kept from one visit to the next.
    @AppStorage(MacHub.appsOpenKey) private var appsOpen = false
    public static let appsOpenKey = "hub.apps.open"

    public var body: some View {
        NavigationStack(path: $path) {
            Group {
                // A device that cannot install the Mac's apps has one thing to choose from, so it
                // is shown at once: there is no menu of one.
                if MirrorPlatform.current.installsBuilds { menu } else { SimulatorChooser(session: session, macName: macName, beside: true) }
            }
            // Pulled down, the menu asks the Mac for its simulators and its builds again.
            .refreshable { await session.refresh() }
            .background(Color.black)
            .inlineTitle()
            .closeItem(close)
            .navigationDestination(for: HubPlace.self) { place in
                switch place {
                case .simulators: SimulatorChooser(session: session, macName: macName)
                case .allSimulators: AllSimulators(session: session, macName: macName)
                case .app(let bundleID): BuildsPlace(session: session, macName: macName, app: bundleID, build: nil)
                case .build(let id): BuildsPlace(session: session, macName: macName, app: nil, build: id)
                case .group(let place): BuildsPlace(session: session, macName: macName, app: place.app, build: nil, only: place)
                case .setup: LocalInstallSetup(session: session, macName: macName)
                case .door:
                    if let extra { screen(of: extra) }
                case .more(let index):
                    if more.indices.contains(index) { screen(of: more[index]) }
                }
            }
        }
        .installNotes(session)
        // On the stack and not on the menu inside it: a screen pushed over the menu ends the
        // menu's own tasks, and the Developer VPN's screen is one of those.
        .task { if extra != nil { await followBridge() } }
        // What the Mac could not do is said at the top of the Simulators screen: a failure after
        // choosing from the long list of all of them comes back there, where it can be read.
        .onChange(of: session.choiceProblem != nil) { _, failed in
            if failed, path.last == .allSimulators { path.removeLast() }
        }
        // Likewise a simulator opened from that list: leaving it comes back to the Simulators
        // screen, where it now heads the running ones.
        .onChange(of: session.progress != nil) { _, starting in
            if starting, path.last == .allSimulators { path.removeLast() }
        }
        // Over the whole stack, so the place the person came from is still there if the Mac fails.
        .overlay {
            if let progress = session.progress {
                SimulatorProgress(session: session, progress: progress)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }
        }
    }

    /// A section on a screen of its own. No wider than reads well: a device turned on its side
    /// with this open has far more width than its few lines want.
    private func screen(of door: HubDoor) -> some View {
        door.content()
            .screenColumn(maxWidth: 560)
            .background(Color.black)
            .navigationTitle(door.title)
            .inlineTitle()
    }

    /// Simulators and Apps, and what the chosen one holds.
    private var menu: some View {
            SideBySide {
                ScrollView {
                    VStack(spacing: 14) {
                        header
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                        door(apps: false, chooses: true)
                        door(apps: true, chooses: true)
                        if let extra { door(extra, chooses: true) }
                        ForEach(more.indices, id: \.self) { door(more[$0], chooses: true, more: $0) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            } main: {
                if let moreChosen, more.indices.contains(moreChosen) {
                    more[moreChosen].content()
                        .screenColumn(maxWidth: 560)
                } else if extraChosen, let extra {
                    extra.content()
                        .screenColumn(maxWidth: 560)
                } else if appsOpen {
                    ScrollView {
                        HubApps(session: session, macName: macName, path: $path)
                            // No wider than reads well, in the middle of the room it has.
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                    }
                } else {
                    SimulatorChooser(session: session, macName: macName, beside: true)
                }
            } narrow: {
                ScrollView {
                    VStack(spacing: 14) {
                        header
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                        door(apps: false, chooses: false)
                        door(apps: true, chooses: false)
                        if appsOpen { HubApps(session: session, macName: macName, path: $path) }
                        if let extra { door(extra, chooses: false) }
                        ForEach(more.indices, id: \.self) { door(more[$0], chooses: false, more: $0) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                }
                .screenColumn(list: false)
            }
    }

    /// While this Mac's screen is open the Mac is asked how far its Wireless Bridge has got: the
    /// platform's row here and its own screen both say it. Every few seconds, and every second
    /// while the bridge is part of the way through its steps, when a late answer reads as stuck.
    private func followBridge() async {
        while !Task.isCancelled {
            session.askBridge()
            let bridge = session.bridge
            let stepping = bridge?.running == true && bridge?.state != "ready" && bridge?.step != "developerVPN"
            try? await Task.sleep(for: .seconds(stepping ? 1 : 3))
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "macbook")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 92, height: 92)
                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            Text(macName)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                // A long name takes a second line; it is never cut short to save one.
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("hub.name")
            ConnectionChip(route: session.stats.route, connected: session.state == .connected)
        }
        .frame(maxWidth: .infinity)
    }

    /// Simulators or Apps, as a row. With `chooses`, beside what it holds on a wide screen, it
    /// chooses which of the two is shown there and is marked when it is the one. Without,
    /// Simulators is a door to a screen of its own and Apps a heading over the list under it.
    @ViewBuilder
    private func door(apps: Bool, chooses: Bool) -> some View {
        let simulators = !apps
        let icon = simulators ? "iphone" : "shippingbox.fill"
        let tint: Color = simulators ? .blue : .orange
        let title = simulators ? "Simulators" : "Apps"
        let detail = simulators ? simulatorsLine : buildsLine
        let badge = simulators ? runningBadge : buildsBadge
        let chosen = chooses && !extraChosen && moreChosen == nil && apps == appsOpen
        Button {
            if chooses {
                appsOpen = apps
                extraChosen = false
                moreChosen = nil
            } else if simulators {
                path.append(.simulators)
            } else {
                withAnimation(.easeOut(duration: 0.2)) { appsOpen.toggle() }
            }
        } label: {
            HStack(spacing: chooses ? 12 : 16) {
                tile(icon, tint, size: chooses ? 44 : 58)
                VStack(alignment: .leading, spacing: 3) {
                    if chooses {
                        // A narrower row, beside what it holds: the name on a line of its own, and
                        // one fact under it. The rest is on the other side of the screen.
                        Text(title).font(.headline).foregroundStyle(.white).lineLimit(1)
                        if let badge { chip(badge, tint) } else { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    } else {
                        HStack(spacing: 8) {
                            Text(title).font(.title3.weight(.semibold)).foregroundStyle(.white)
                            if let badge { chip(badge, tint) }
                        }
                        Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    }
                }
                // All the width there is: a Spacer beside it would take half and wrap the line early.
                .frame(maxWidth: .infinity, alignment: .leading)
                if !chooses {
                    // A door goes somewhere; a heading says which way its list will go.
                    Image(systemName: simulators ? "chevron.right" : "chevron.down")
                        .font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(apps && appsOpen ? 180 : 0))
                }
            }
            .padding(chooses ? 12 : 16)
            .background(chosen ? Color.accentColor.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: chooses ? 20 : 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: chooses ? 20 : 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityValue(chooses ? "" : apps ? (appsOpen ? "Shown" : "Hidden") : "")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(simulators ? "hub.simulators" : "hub.builds")
    }

    /// The platform's section or one of the further ones (`more` is its place among them), as a
    /// row like the other two: a door to a screen of its own, or, with `chooses`, what is shown
    /// beside the menu.
    private func door(_ extra: HubDoor, chooses: Bool, more index: Int? = nil) -> some View {
        let chosen = chooses && (index == nil ? extraChosen && moreChosen == nil : moreChosen == index)
        return Button {
            if chooses {
                moreChosen = index
                if index == nil { extraChosen = true }
            } else {
                path.append(index.map { .more($0) } ?? .door)
            }
        } label: {
            HStack(spacing: chooses ? 12 : 16) {
                tile(extra.icon, extra.tint, size: chooses ? 44 : 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(extra.title).font(chooses ? .headline : .title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    extra.status().font(chooses ? .footnote : .subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !chooses {
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                }
            }
            .padding(chooses ? 12 : 16)
            .background(chosen ? Color.accentColor.opacity(0.3) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: chooses ? 20 : 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: chooses ? 20 : 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(index == nil ? "hub.door" : "hub.\(extra.title.lowercased())")
    }

    private func tile(_ icon: String, _ tint: Color, size: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            // A picture beside the row's name: a symbol with a tick in it is otherwise read as "selected".
            .accessibilityHidden(true)
    }

    private func chip(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tint.opacity(0.28), in: Capsule())
            .foregroundStyle(tint)
    }

    private var simulatorsLine: String {
        guard let list = session.list else {
            return session.choiceProblem == nil ? "Open one and use it from here" : "The Mac could not list them"
        }
        let running = list.simulators.filter(\.booted).count
        if list.simulators.isEmpty { return "None yet. Make one here" }
        return running == 0 ? "Nothing running · \(list.simulators.count) to start" : "Open one and use it from here"
    }

    private var runningBadge: String? {
        let running = session.list?.simulators.filter(\.booted).count ?? 0
        return running > 0 ? "\(running) RUNNING" : nil
    }

    private var buildsLine: String {
        guard let newest = session.builds.first else { return "Nothing published yet" }
        var line = "\(newest.name) \(newest.versionText)"
        if let published = newest.published {
            line += " · " + Date(timeIntervalSince1970: published).formatted(.relative(presentation: .named))
        }
        return line
    }

    private var buildsBadge: String? {
        if session.builds.contains(where: StreamSession.updatesThisApp) { return "UPDATE" }
        guard !session.builds.isEmpty else { return nil }
        return session.builds.count == 1 ? "1 BUILD" : "\(session.builds.count) BUILDS"
    }

    public init(session: StreamSession, macName: String, path: Binding<[HubPlace]>, extra: HubDoor? = nil, more: [HubDoor] = [],
                extraChosen: Binding<Bool> = .constant(false), close: @escaping () -> Void) {
        self.more = more
        self.session = session
        self.macName = macName
        self._path = path
        self.extra = extra
        self._extraChosen = extraChosen
        self.close = close
    }
}

/// How this device reaches the Mac: straight to it, or through a relay. It is there from the
/// start, saying only "Connected" for the moment it takes to learn which, so that nothing on the
/// screen moves down when it is known.
public struct ConnectionChip: View {
    public let route: String
    /// False while the Mac is being reached again, with its menu kept on screen.
    public let connected: Bool

    public var body: some View {
        let direct = route == "Direct"
        HStack(spacing: 6) {
            Circle().fill(!connected || route.isEmpty ? Color.gray : direct ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(!connected ? "Reconnecting" : route.isEmpty ? "Connected" : direct ? "Connected directly" : "Connected through a relay")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Color.white.opacity(0.08), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.connection")
    }

    public init(route: String, connected: Bool = true) {
        self.route = route
        self.connected = connected
    }
}
