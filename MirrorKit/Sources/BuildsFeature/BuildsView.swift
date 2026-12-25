import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SwiftUI

/// The app builds the Mac offers to install on this device.
///
/// Install fetches the build from the Mac over the connection this device is on and hands it to
/// iOS from the device itself (`StreamSession.install`). That needs the Mac's certificate installed
/// and trusted, once: until it is, Install opens the setup for it, and the setup offers the build
/// again when it is done.
///
/// When the Mac has builds of one app, the list is that app's builds, newest first. When it has
/// builds of several, the list has one row for each app, however many builds of it there are:
/// tapping an app shows its builds (`AppBuilds`), or its one build, and holding it down offers to
/// install its newest. Tapping a build opens everything about it (`BuildDetail`); holding one down
/// offers Install. Nothing is said about the connection while it works; when the Mac cannot be
/// reached, that is said at the top. That iOS has been handed a build is said in passing
/// (`InstallToast`) and not kept on screen.
///
/// A build on its way from the Mac shows how much of it has come, of how much, and how fast, with
/// Cancel beside it, and held down its row offers Cancel Download. Before a large download, or one that would leave the
/// device nearly full, the app asks first (`InstallQuestionAlert`); a build there is no room for is
/// refused with what it needs. A fetch that fails keeps what had arrived, and Try Again carries
/// on from there.
///
/// On a Mac's menu the apps are listed on the menu itself (`HubApps`), so `BuildsList` is a
/// screen only over a simulator's picture. Either way a row opens `BuildsPlace`, which on a wide
/// screen is an app's builds with the chosen one beside them.

/// The builds over the picture, for a Mac that shows one simulator and has no menu to go back to.
public struct BuildsSheet: View {
    public let session: StreamSession
    public let macName: String
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            BuildsList(session: session, macName: macName)
                .toolbar {
                    ToolbarItem(placement: .barTrailing) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("builds.done")
                    }
                }
        }
        .installNotes(session)
        .preferredColorScheme(.dark)
    }

    public init(session: StreamSession, macName: String) {
        self.session = session
        self.macName = macName
    }
}

/// The builds as a screen of their own, over a simulator's picture (`BuildsSheet`): the apps, or
/// the builds of the only app. A row opens what it names (`BuildsPlace`).
public struct BuildsList: View {
    public let session: StreamSession
    public let macName: String
    /// The one-time setup, pushed when Install is tapped before it has been done.
    @State private var showsSetup = false
    @State private var appeared = false
    /// The build a row opened, and the app whose builds one opened, by its bundle ID.
    @State private var shown: MirrorBuild?
    @State private var shownApp: String?
    /// The group whose row for the rest of its builds was tapped.
    @State private var shownGroup: MirrorBuildGroupPlace?
    /// The order of an app's groups, chosen from the menu over them and remembered.
    @AppStorage(MirrorBuildGroup.orderKey) private var groupOrder = MirrorBuildGroup.Order.latest

    public var body: some View {
        list(BuildApp.group(session.builds))
            .refreshable { await session.refresh() }
            .screenColumn()
            .background(Color.black)
            .navigationTitle("Builds")
            .inlineTitle()
            .navigationDestination(item: $shown) { BuildsPlace(session: session, macName: macName, app: nil, build: $0.id) }
            .navigationDestination(item: $shownApp) { BuildsPlace(session: session, macName: macName, app: $0, build: nil) }
            .navigationDestination(item: $shownGroup) { BuildsPlace(session: session, macName: macName, app: $0.app, build: nil, only: $0) }
            .navigationDestination(isPresented: $showsSetup) { LocalInstallSetup(session: session, macName: macName) }
            .onAppear {
                // Only as the screen opens, for an Install tapped on the notice that led here: coming
                // back from the setup must not push it again.
                guard !appeared else { return }
                appeared = true
                showsSetup = session.pendingInstall != nil
            }
    }

    /// The apps as a list, or the builds of the only app. A row opens the app's builds or the
    /// build. Install is with the build, and behind holding a row down.
    private func list(_ apps: [BuildApp]) -> some View {
        List {
            BuildStatus(session: session, macName: macName, build: nil, inList: true)
            if case .notTrusted = session.localInstall, !session.builds.isEmpty {
                Section {
                    Button { showsSetup = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield").font(.title3).foregroundStyle(.tint).frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Set Up Installs").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("Once for \(macName), about a minute.").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("builds.local.setup")
                }
            }
            if session.builds.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Artwork(scene: .noBuilds, width: 200)
                        Text("No builds yet").font(.title3.weight(.semibold))
                        Text("Builds published on \(macName) with axe remote build show up here, ready to install.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else if apps.count == 1 {
                // One app: nothing to choose between, so its builds are the list, under the
                // names of the groups they were published in when they were.
                let groups = MirrorBuildGroup.groups(of: apps[0].builds, order: groupOrder)
                let flat = MirrorBuildGroup.isFlat(groups)
                ForEach(groups) { group in
                    Section {
                        ForEach(flat ? group.builds : group.listed()) { build in
                            BuildRow(build: build, session: session, picked: nil, install: { install(build) }) { shown = build }
                        }
                        if !flat, group.hasMore {
                            BuildGroupMore(group: group) { shownGroup = MirrorBuildGroupPlace(app: apps[0].id, name: group.name) }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 12) {
                            if group.id == groups.first?.id { AppHeader(app: apps[0]) }
                            if !flat, group.id == groups.first?.id { BuildGroupOrderMenu(order: $groupOrder) }
                            if !flat { BuildGroupHeader(group: group) }
                        }
                    } footer: {
                        if group.id == groups.last?.id {
                            Text(route)
                                .accessibilityIdentifier("builds.route")
                        }
                    }
                }
            } else {
                Section {
                    ForEach(apps) { app in
                        AppRow(app: app, session: session, installLatest: { install(app.newest) }) {
                            if app.builds.count == 1 {
                                shown = app.builds[0]       // nothing to choose between
                            } else {
                                shownApp = app.id
                            }
                        }
                    }
                } footer: {
                    Text(route)
                        .accessibilityIdentifier("builds.route")
                }
            }
        }
        .groupedList()
        .scrollContentBackground(.hidden)
        .background(Color.black)
    }

    private func install(_ build: MirrorBuild) {
        session.install(build)
        if session.pendingInstall != nil { showsSetup = true }
    }

    /// How the builds reach this device: said quietly, under the list.
    private var route: String {
        switch session.stats.route {
        case "Direct": return "Sent straight from \(macName) to this device."
        case "": return "Sent from \(macName) over the connection you are on."
        default: return "Sent from \(macName) through a relay, so a large build takes a little longer."
        }
    }

    public init(session: StreamSession, macName: String) {
        self.session = session
        self.macName = macName
    }
}

/// What has gone wrong, when something has: the Mac is out of reach, or an install failed. With
/// `build`, only what concerns that build, and with `app`, a bundle ID, only what concerns a build
/// of that app (`MirrorViewerRules.problemShows`). On a list the card names the build it is
/// about; on the build's own screen it has no need to. Nothing when all is well.
private struct BuildStatus: View {
    let session: StreamSession
    let macName: String
    let build: MirrorBuild?
    var app: String?
    /// In a list each card is a section of it; elsewhere each is a card of its own.
    let inList: Bool
    /// False where the screen says for itself that the Mac is out of reach.
    var offline = true

    @ViewBuilder
    private func place(@ViewBuilder _ content: () -> some View) -> some View {
        if inList {
            Section { content() }
        } else {
            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    var body: some View {
        if offline, session.state != .connected {
            place {
                card(icon: "wifi.slash", tint: .orange, title: "Not connected to \(macName)",
                     message: "Builds install again once the connection is back.")
                    .accessibilityIdentifier("builds.offline")
            }
        }
        if let problem = session.installProblem, MirrorViewerRules.problemShows(for: problem.build, build: build?.id, app: app) {
            place {
                VStack(alignment: .leading, spacing: 10) {
                    card(icon: "exclamationmark.triangle.fill", tint: .orange, title: problem.title, message: problem.message,
                         about: build == nil ? "\(problem.build.name) \(problem.build.versionText)" : nil)
                    HStack(spacing: 8) {
                        Button("Try Again") { session.install(problem.build) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("builds.problem.retry")
                        Button("Dismiss") { session.dismissInstallProblem() }.buttonStyle(.bordered)
                            .accessibilityIdentifier("builds.problem.dismiss")
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
                // Its own element with the buttons inside it: an identifier on a plain stack is given to them all.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("builds.problem")
            }
        }
    }

    /// `about` is the build the card concerns, said over its title where the screen is not that build's own.
    private func card(icon: String, tint: Color, title: String, message: String, about: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                if let about {
                    Text(about).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("builds.problem.build")
                }
                Text(title).font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Said in passing when iOS has been handed a build: a line at the foot of the screen that goes
/// by itself. iOS asks the person whether to install and tells this app nothing of the answer, so
/// a note that stayed would go on saying "installing" after they had said no.
private struct InstallToast: View {
    let session: StreamSession

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let build = session.installStarted {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.app.fill").font(.title3).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(build.name) \(build.versionText)").font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        Text(StreamSession.isThisApp(build) ? "Confirm when iOS asks. AXe Mirror closes while it updates." : "Confirm when iOS asks.")
                            .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.18)))
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("builds.started")
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: session.installStarted?.id)
    }
}

/// What the app asks before it fetches a build that is a large download, or that would leave the
/// device nearly full once installed (`StreamSession.installQuestion`): the sizes, with Install
/// and Cancel.
private struct InstallQuestionAlert: ViewModifier {
    let session: StreamSession
    /// The question last asked: the alert goes on showing it while it leaves the screen.
    @State private var shown: StreamSession.InstallQuestion?

    func body(content: Content) -> some View {
        let asked = Binding(get: { session.installQuestion != nil }, set: { if !$0 { session.installQuestion = nil } })
        content
            .onChange(of: session.installQuestion, initial: true) { _, question in
                if let question { shown = question }
            }
            .alert(shown?.title ?? "", isPresented: asked, presenting: shown) { question in
                Button("Install") { session.install(question.build, agreed: true) }
                    .accessibilityIdentifier("builds.question.install")
                Button("Cancel", role: .cancel) {}
            } message: { question in
                Text(question.message)
            }
    }
}

extension View {
    /// What installing says over this view: in passing, at its foot, that iOS has been handed a
    /// build, and beforehand the question that a large or tight install is asked.
    public func installNotes(_ session: StreamSession) -> some View {
        overlay { InstallToast(session: session) }
            .modifier(InstallQuestionAlert(session: session))
    }
}

/// The Mac's apps on its menu, under the Apps door: what `BuildsList` lists, without a screen of
/// its own to go to first. With builds of one app they are that app's builds; with builds of
/// several, a row for each app. A row opens what it names, and held down it installs.
public struct HubApps: View {
    public let session: StreamSession
    public let macName: String
    @Binding public var path: [HubPlace]
    /// The order of an app's groups, chosen from the menu over them and remembered.
    @AppStorage(MirrorBuildGroup.orderKey) private var groupOrder = MirrorBuildGroup.Order.latest

    public var body: some View {
        let apps = BuildApp.group(session.builds)
        VStack(spacing: 10) {
            // The menu says for itself when the Mac is out of reach.
            BuildStatus(session: session, macName: macName, build: nil, inList: false, offline: false)
            VStack(spacing: 0) {
                if case .notTrusted = session.localInstall, !apps.isEmpty {
                    Button { path.append(.setup) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield").font(.title3).foregroundStyle(.tint).frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Set Up Installs").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("Once, about a minute.").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("builds.local.setup")
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    line
                }
                if apps.isEmpty {
                    Text("No builds yet. Builds published on \(macName) with axe remote build show up here.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .accessibilityIdentifier("builds.none")
                } else if apps.count == 1 {
                    // One app: nothing to choose between, so its builds are listed.
                    AppHeader(app: apps[0])
                        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 2)
                    let groups = MirrorBuildGroup.groups(of: apps[0].builds, order: groupOrder)
                    let flat = MirrorBuildGroup.isFlat(groups)
                    if !flat {
                        BuildGroupOrderMenu(order: $groupOrder)
                            .padding(.horizontal, 16).padding(.top, 12)
                    }
                    ForEach(groups) { group in
                        if !flat {
                            BuildGroupHeader(group: group)
                                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
                        }
                        ForEach(flat ? group.builds : group.listed()) { build in
                            if build.id != group.builds.first?.id { line }
                            BuildRow(build: build, session: session, picked: nil, install: { install(build) }) { path.append(.build(build.id)) }
                                .padding(.horizontal, 16).padding(.vertical, 6)
                        }
                        if !flat, group.hasMore {
                            line
                            BuildGroupMore(group: group) { path.append(.group(MirrorBuildGroupPlace(app: apps[0].id, name: group.name))) }
                                .padding(.horizontal, 16).padding(.vertical, 12)
                        }
                    }
                } else {
                    ForEach(apps) { app in
                        if app.id != apps.first?.id { line }
                        AppRow(app: app, session: session, installLatest: { install(app.newest) }) {
                            // An app with one build has nothing to choose between.
                            path.append(app.builds.count == 1 ? .build(app.builds[0].id) : .app(app.id))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 6)
                    }
                }
            }
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private var line: some View {
        Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16)
    }

    private func install(_ build: MirrorBuild) {
        session.install(build)
        if session.pendingInstall != nil { path.append(.setup) }
    }

    public init(session: StreamSession, macName: String, path: Binding<[HubPlace]>) {
        self.session = session
        self.macName = macName
        self._path = path
    }
}

/// What a row of apps or builds opens: an app's builds, or one build.
///
/// Where the screen has the width, it is the app's builds down one side, each with the start of
/// its notes, and everything about the chosen one beside them: the build that was asked for, or
/// the newest. Where it has not, it is the build alone, or the app's builds as a list that opens
/// each (`AppBuilds`).
public struct BuildsPlace: View {
    public let session: StreamSession
    public let macName: String
    /// The app, by its bundle ID, when it is an app's builds that were asked for.
    public let app: String?
    /// The build, by its ID, when it is one build.
    public let build: String?
    /// One of the app's groups, when it is all of that group's builds that were asked for: the
    /// app's own list shows each group's newest few (`MirrorBuildGroup.listed`).
    public var only: MirrorBuildGroupPlace?
    /// Beside the list: the build chosen from it.
    @State private var chosen: String?
    @State private var showsSetup = false
    /// The group whose row for the rest of its builds was tapped.
    @State private var shownGroup: MirrorBuildGroupPlace?
    /// The order of an app's groups, chosen from the menu over them and remembered.
    @AppStorage(MirrorBuildGroup.orderKey) private var groupOrder = MirrorBuildGroup.Order.latest

    public var body: some View {
        let asked = build.flatMap { id in session.builds.first { $0.id == id } }
        let bundleID = app ?? asked?.bundleID
        let builds = only?.builds(in: session.builds) ?? session.builds.filter { $0.bundleID == bundleID }
        let current = builds.first { $0.id == chosen } ?? asked ?? builds.first
        Group {
            if let current {
                SideBySide {
                    // A card of rows and not a list, so that its top is where the build's is:
                    // the two stand side by side, the same distance from everything around them.
                    ScrollView {
                        VStack(spacing: 0) {
                            let groups = MirrorBuildGroup.groups(of: builds, order: groupOrder)
                            // One group on a screen of its own is all of its builds, under its name.
                            let flat = MirrorBuildGroup.isFlat(groups) && only == nil
                            let whole = flat || only != nil
                            if !whole {
                                BuildGroupOrderMenu(order: $groupOrder)
                                    .padding(.horizontal, 16).padding(.top, 14)
                            }
                            ForEach(groups) { group in
                                if !flat {
                                    BuildGroupHeader(group: group)
                                        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)
                                }
                                ForEach(whole ? group.builds : group.listed(with: current.id)) { build in
                                    if build.id != group.builds.first?.id { Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16) }
                                    BuildRow(build: build, session: session, picked: build.id == current.id, install: {
                                        // What comes of it is said with the build, so the build is shown.
                                        chosen = build.id
                                        install(build)
                                    }) {
                                        withAnimation(.easeOut(duration: 0.2)) { chosen = build.id }
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .background(build.id == current.id ? Color.accentColor.opacity(0.26) : Color.clear)
                                }
                                if !whole, group.hasMore {
                                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16)
                                    BuildGroupMore(group: group) { shownGroup = MirrorBuildGroupPlace(app: bundleID ?? "", name: group.name) }
                                        .padding(.horizontal, 16).padding(.vertical, 12)
                                }
                            }
                        }
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .padding(.leading, Self.edge)
                        .padding(.trailing, Self.gap / 2)
                        .padding(.vertical, Self.edge)
                    }
                } main: {
                    BuildPane(build: current, session: session, macName: macName) { install(current) }
                } narrow: {
                    if let asked {
                        BuildDetail(build: asked, session: session, macName: macName)
                    } else {
                        AppBuilds(bundleID: bundleID ?? "", only: only, session: session, macName: macName)
                    }
                }
            } else {
                Text("\(macName) no longer has that build.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Pulled down, an app's builds are asked for again.
        .refreshable { await session.refresh() }
        .background(Color.black)
        // No title of its own: side by side, the build says which app it is, and the narrow
        // screens bring their own.
        .inlineTitle()
        .navigationDestination(isPresented: $showsSetup) { LocalInstallSetup(session: session, macName: macName) }
        .navigationDestination(item: $shownGroup) { BuildsPlace(session: session, macName: macName, app: $0.app, build: nil, only: $0) }
    }

    /// Side by side: the room between the pair and the screen's edges, and between the two.
    fileprivate static let edge: CGFloat = 16
    fileprivate static let gap: CGFloat = 16

    private func install(_ build: MirrorBuild) {
        session.install(build)
        if session.pendingInstall != nil { showsSetup = true }
    }

    public init(session: StreamSession, macName: String, app: String?, build: String?, only: MirrorBuildGroupPlace? = nil) {
        self.session = session
        self.macName = macName
        self.app = app
        self.build = build
        self.only = only
    }
}

/// An app the Mac has builds of, with them newest first.
public struct BuildApp: Identifiable, Equatable {
    /// The app's bundle ID.
    public let id: String
    public let builds: [MirrorBuild]
    public var newest: MirrorBuild { builds[0] }

    /// The builds by app, each app's newest first, and the apps in the order of their newest build.
    /// `builds` comes newest first from the Mac.
    public static func group(_ builds: [MirrorBuild]) -> [BuildApp] {
        var order: [String] = []
        var byApp: [String: [MirrorBuild]] = [:]
        for build in builds {
            if byApp[build.bundleID] == nil { order.append(build.bundleID) }
            byApp[build.bundleID, default: []].append(build)
        }
        return order.map { BuildApp(id: $0, builds: byApp[$0] ?? []) }
    }

    public init(id: String, builds: [MirrorBuild]) {
        self.id = id
        self.builds = builds
    }
}

/// The only app's name over its builds, when the list is one app's builds.
private struct AppHeader: View {
    let app: BuildApp

    var body: some View {
        HStack(spacing: 8) {
            BuildIcon(build: app.newest, size: 24)
            Text(app.newest.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Spacer(minLength: 4)
            Text(MirrorBuildOutline.number(of: app.builds)).font(.footnote).foregroundStyle(.secondary)
        }
        .textCase(nil)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("builds.app.header")
    }
}

/// A group's name over its builds, with what the group is about: the builds of one feature or
/// branch, apart from the app's other builds. The builds published in no group come under a name
/// of their own. Only an app with a group among its builds has these.
private struct BuildGroupHeader: View {
    let group: MirrorBuildGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if group.name != nil {
                    Image(systemName: "square.stack.3d.up.fill").font(.footnote).foregroundStyle(.tint)
                }
                Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(group.countText).font(.footnote).foregroundStyle(.secondary)
            }
            if let description = group.description {
                Text(description).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("builds.group.\(group.name ?? "")")
    }
}

/// An app's place in the list: its name, its newest build and how many there are. It opens the
/// app's builds, and says so with a chevron. Held down, it offers to install the app's newest
/// build without opening anything.
private struct AppRow: View {
    let app: BuildApp
    let session: StreamSession
    let installLatest: () -> Void
    let open: () -> Void

    var body: some View {
        let newest = app.newest
        let update: MirrorBuild? = app.builds.first(where: StreamSession.updatesThisApp)
        let facts: String = BuildFacts.line(for: newest, size: false)
        let coming: Double? = Self.share(of: session.fetching, in: app)
        Button(action: open) {
            HStack(alignment: .center, spacing: 12) {
                BuildIcon(build: newest, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(newest.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        if let update { BuildBadge(build: update) }
                    }
                    Text(facts).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let coming {
                    // One of its builds is on its way from the Mac.
                    ProgressView(value: coming).progressViewStyle(.circular)
                }
                if app.builds.count > 1 {
                    Text("\(app.builds.count)")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.1), in: Capsule())
                        .accessibilityLabel("\(app.builds.count) builds")
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .contextMenu {
            if coming != nil {
                Button(action: session.cancelFetch) { Label("Cancel Download", systemImage: "xmark.circle") }
            } else {
                Button(action: installLatest) {
                    Text("Install Latest Build")
                    Text(newest.group.map { "\(newest.versionText) · \($0)" } ?? newest.versionText)
                    Image(systemName: "arrow.down.app")
                }
                .disabled(session.fetching != nil || session.state != .connected)
            }
        }
        .accessibilityLabel(app.builds.count == 1 ? "\(newest.name) \(newest.versionText)" : "\(newest.name), \(app.builds.count) builds")
        .accessibilityHint(app.builds.count == 1 ? "Shows this build, with Install" : "Shows this app's builds")
        .accessibilityIdentifier("builds.app.\(app.id)")
    }

    /// How much of one of the app's builds has come from the Mac, when one is coming.
    private static func share(of fetching: (id: String, received: Int, size: Int)?, in app: BuildApp) -> Double? {
        guard let fetching, app.builds.contains(where: { $0.id == fetching.id }) else { return nil }
        return fetching.size > 0 ? min(1, Double(fetching.received) / Double(fetching.size)) : 0
    }
}

/// One app's builds, newest first: behind the app's row on a narrow screen. With `only`, all the
/// builds of one of its groups: behind the row under the group's newest few.
public struct AppBuilds: View {
    public let bundleID: String
    public var only: MirrorBuildGroupPlace?
    public let session: StreamSession
    public let macName: String
    @State private var shown: MirrorBuild?
    @State private var showsSetup = false
    @State private var shownGroup: MirrorBuildGroupPlace?
    /// The order of an app's groups, chosen from the menu over them and remembered.
    @AppStorage(MirrorBuildGroup.orderKey) private var groupOrder = MirrorBuildGroup.Order.latest

    public var body: some View {
        let builds = only?.builds(in: session.builds) ?? session.builds.filter { $0.bundleID == bundleID }
        List {
            BuildStatus(session: session, macName: macName, build: nil, app: bundleID, inList: true)
            if builds.isEmpty {
                Section { Text(only == nil ? "\(macName) no longer has builds of this app." : "\(macName) no longer has these builds.").foregroundStyle(.secondary) }
            } else {
                let groups = MirrorBuildGroup.groups(of: builds, order: groupOrder)
                // One group on a screen of its own is all of its builds, under its name.
                let flat = MirrorBuildGroup.isFlat(groups) && only == nil
                let whole = flat || only != nil
                ForEach(groups) { group in
                    Section {
                        ForEach(whole ? group.builds : group.listed()) { build in
                            BuildRow(build: build, session: session, picked: nil, install: {
                                session.install(build)
                                if session.pendingInstall != nil { showsSetup = true }
                            }) { shown = build }
                        }
                        if !whole, group.hasMore {
                            BuildGroupMore(group: group) { shownGroup = MirrorBuildGroupPlace(app: bundleID, name: group.name) }
                        }
                    } header: {
                        if !flat {
                            VStack(alignment: .leading, spacing: 12) {
                                if !whole, group.id == groups.first?.id { BuildGroupOrderMenu(order: $groupOrder) }
                                BuildGroupHeader(group: group)
                            }
                        }
                    }
                }
            }
        }
        .groupedList()
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .screenColumn()
        .background(Color.black)
        .navigationTitle(builds.first?.name ?? "Builds")
        .inlineTitle()
        .navigationDestination(item: $shown) { BuildDetail(build: $0, session: session, macName: macName) }
        .navigationDestination(item: $shownGroup) { AppBuilds(bundleID: $0.app, only: $0, session: session, macName: macName) }
        .navigationDestination(isPresented: $showsSetup) { LocalInstallSetup(session: session, macName: macName) }
    }

    public init(bundleID: String, only: MirrorBuildGroupPlace? = nil, session: StreamSession, macName: String) {
        self.bundleID = bundleID
        self.only = only
        self.session = session
        self.macName = macName
    }
}

/// Over an app's groups: how they are ordered, as a menu that changes it. By their newest build,
/// which is how they come, or by name, which keeps each group in its place as builds arrive.
private struct BuildGroupOrderMenu: View {
    @Binding var order: MirrorBuildGroup.Order

    var body: some View {
        HStack(spacing: 8) {
            Text("Groups").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Menu {
                Picker("Order", selection: $order) {
                    Label("Latest Build First", systemImage: "clock").tag(MirrorBuildGroup.Order.latest)
                    Label("By Name", systemImage: "textformat").tag(MirrorBuildGroup.Order.name)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(order == .latest ? "Latest first" : "By name")
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .font(.footnote).foregroundStyle(.tint)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Order of groups")
            .accessibilityValue(order == .latest ? "Latest build first" : "By name")
            .accessibilityIdentifier("builds.groups.order")
        }
        .textCase(nil)
    }
}

/// The row under a group's newest few builds, when it has more: it opens all of the group's
/// builds on a screen of their own, and says how many there are.
private struct BuildGroupMore: View {
    let group: MirrorBuildGroup
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Text("All \(group.builds.count) builds").font(.subheadline).foregroundStyle(.tint)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every build of \(group.name ?? "the app's other builds")")
        .accessibilityIdentifier("builds.group.more.\(group.name ?? "")")
    }
}

/// A build's place in its app's list: its version, age and size, and the start of its notes. The
/// whole row opens the build, where Install is: one thing to tap, and the chevron says what it does.
/// Held down, it offers Install. Beside the build on a wide screen it chooses the build shown
/// there. The one shown is marked, and says nothing of its notes: they are beside it in full.
private struct BuildRow: View {
    let build: MirrorBuild
    let session: StreamSession
    /// Nil on a narrow screen; on a wide one, whether this is the build shown.
    let picked: Bool?
    let install: () -> Void
    let show: () -> Void

    var body: some View {
        let narrow = picked == nil
        let facts: String = BuildFacts.line(for: build, version: false)
        let notes: String? = picked == true ? nil : build.notes
        let coming: Double? = Self.share(of: session.fetching, for: build)
        let busy: Bool = session.fetching != nil || session.state != .connected
        Button(action: show) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(build.versionText).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        BuildBadge(build: build)
                    }
                    Text(facts).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    if let notes {
                        Text(notes).font(.footnote).foregroundStyle(.tertiary).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let coming {
                    // On its way from the Mac.
                    ProgressView(value: coming)
                        .progressViewStyle(.circular)
                        .accessibilityIdentifier("builds.fetching")
                }
                if narrow {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .contextMenu {
            if coming != nil {
                Button(action: session.cancelFetch) { Label("Cancel Download", systemImage: "xmark.circle") }
            } else {
                Button(action: install) { Label("Install", systemImage: "arrow.down.app") }
                    .disabled(busy)
            }
        }
        .accessibilityLabel("\(build.name) \(build.versionText)")
        .accessibilityHint("Shows this build, with Install")
        .accessibilityAddTraits(picked == true ? .isSelected : [])
        .accessibilityIdentifier("builds.row.\(build.id)")
    }

    /// How much of this build has come from the Mac, when it is the one coming.
    private static func share(of fetching: (id: String, received: Int, size: Int)?, for build: MirrorBuild) -> Double? {
        guard let fetching, fetching.id == build.id else { return nil }
        return fetching.size > 0 ? min(1, Double(fetching.received) / Double(fetching.size)) : 0
    }
}

/// Everything about one build, beside the list on a wide screen: what it is and Install in one
/// line across the top, its notes at a width that reads well, and its facts as a grid of small
/// tiles. The same content as `BuildDetail`, laid out for the room.
private struct BuildPane: View {
    let build: MirrorBuild
    let session: StreamSession
    let macName: String
    let install: () -> Void
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 16) {
                    BuildIcon(build: build, size: 76)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(build.name).font(.title2.weight(.bold)).lineLimit(2).minimumScaleFactor(0.8)
                        // Whether it is the build installed is said on its row, beside this.
                        Text("Version \(build.versionText)").font(.subheadline).foregroundStyle(.secondary)
                        if let group = build.group { BuildGroupName(name: group) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    InstallControl(build: build, session: session, style: .pane, install: install)
                }
                BuildStatus(session: session, macName: macName, build: build, inList: false)
                VStack(alignment: .leading, spacing: 8) {
                    Text("What’s New").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    if let notes = build.notes {
                        Text(notes).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("builds.detail.notes")
                    } else {
                        Text("No notes were published with this build.").foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Details").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(build.facts, id: \.name) { tile($0.name, $0.value) }
                        tile("Bundle ID", build.bundleID)
                        Button {
                            MirrorPlatform.current.copy(build.id)
                            copied = true
                        } label: {
                            tile(copied ? "Build ID copied" : "Build ID · tap to copy", build.id, monospaced: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            // A card no wider than reads well, in the middle of the room it has. The scroll view
            // itself reaches the screen's edge, where its scroll bar belongs.
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(.leading, BuildsPlace.gap / 2)
            .padding(.trailing, BuildsPlace.edge)
            .padding(.vertical, BuildsPlace.edge)
        }
        .onChange(of: build.id) { copied = false }
        .accessibilityIdentifier("builds.detail")
    }

    private func tile(_ name: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(monospaced ? .footnote.monospaced() : .subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Install, or how far the build has come from the Mac, with Cancel.
private struct InstallControl: View {
    /// Across the top of a build's own screen, or at its own width in the pane.
    enum Style { case banner, pane }

    let build: MirrorBuild
    let session: StreamSession
    let style: Style
    let install: () -> Void

    var body: some View {
        if let fetching = session.fetching, fetching.id == build.id {
            let share = fetching.size > 0 ? min(1, Double(fetching.received) / Double(fetching.size)) : 0
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: share)
                HStack(spacing: 10) {
                    // How much has come, of how much, and under it how far that is and how fast.
                    VStack(alignment: .leading, spacing: 1) {
                        Text(MirrorViewerRules.fetchAmount(received: fetching.received, size: fetching.size))
                            .font(.footnote.weight(.medium))
                        Text(MirrorViewerRules.fetchPace(received: fetching.received, size: fetching.size, rate: session.fetchRate, connected: session.state == .connected))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("builds.fetching.progress")
                    Spacer(minLength: 0)
                    Button("Cancel", action: session.cancelFetch)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .accessibilityLabel("Cancel the download of \(build.name) \(build.versionText)")
                        .accessibilityIdentifier("builds.fetching.cancel")
                }
            }
            .frame(width: style == .pane ? 240 : nil)
            // Its own element with the button inside it: an identifier on a plain stack is given to them all.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("builds.fetching")
        } else {
            Button(action: install) {
                Text("Install")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, style == .pane ? 18 : 0)
                    .frame(maxWidth: style == .banner ? .infinity : nil)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(style == .banner ? .roundedRectangle(radius: 14) : .capsule)
            .controlSize(.large)
            // Its own width whatever is beside it: a long name must not squeeze the word in two.
            .fixedSize(horizontal: style != .banner, vertical: false)
            .disabled(session.fetching != nil || session.state != .connected)
            .accessibilityLabel("Install \(build.name) \(build.versionText)")
            .accessibilityIdentifier("builds.detail.install")
        }
    }
}

/// Everything about one build: what it is, its notes in full, and the facts that tell one build
/// from another, with Install at the top.
public struct BuildDetail: View {
    public let build: MirrorBuild
    public let session: StreamSession
    public let macName: String
    @State private var showsSetup = false
    @State private var copied = false

    public var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    BuildIcon(build: build, size: 84)
                    VStack(spacing: 4) {
                        Text(build.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                        HStack(spacing: 6) {
                            Text("Version \(build.versionText)").font(.subheadline).foregroundStyle(.secondary)
                            BuildBadge(build: build)
                        }
                        if let group = build.group { BuildGroupName(name: group) }
                    }
                    InstallControl(build: build, session: session, style: .banner) {
                        session.install(build)
                        if session.pendingInstall != nil { showsSetup = true }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
            BuildStatus(session: session, macName: macName, build: build, inList: true)
            Section("What’s New") {
                if let notes = build.notes {
                    Text(notes).font(.body).textSelection(.enabled)
                        .accessibilityIdentifier("builds.detail.notes")
                } else {
                    Text("No notes were published with this build.").foregroundStyle(.secondary)
                }
            }
            Section("Details") {
                fact("Version", build.version)
                if !build.build.isEmpty { fact("Build", build.build) }
                ForEach(build.facts, id: \.name) { fact($0.name, $0.value) }
                fact("From", macName)
            }
            Section {
                fact("Bundle ID", build.bundleID)
                Button {
                    MirrorPlatform.current.copy(build.id)
                    copied = true
                } label: {
                    LabeledContent(copied ? "Build ID copied" : "Build ID") {
                        Text(build.id).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle)
                    }
                }
                .foregroundStyle(.primary)
            } footer: {
                Text("The build ID is what axe remote builds lists on the Mac. Tap it to copy.")
            }
        }
        .groupedList()
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .screenColumn()
        .background(Color.black)
        .navigationTitle(build.name)
        .inlineTitle()
        .navigationDestination(isPresented: $showsSetup) { LocalInstallSetup(session: session, macName: macName) }
        .accessibilityIdentifier("builds.detail")
    }

    private func fact(_ name: String, _ value: String) -> some View {
        LabeledContent(name) { Text(value).multilineTextAlignment(.trailing).textSelection(.enabled) }
    }

    public init(build: MirrorBuild, session: StreamSession, macName: String) {
        self.build = build
        self.session = session
        self.macName = macName
    }
}

/// The group a build is in, under its version on the build's own screen: which line of work this
/// build is from, for a build reached without going through its group's list.
private struct BuildGroupName: View {
    let name: String

    var body: some View {
        // Not a Label: centred under the version, a label stands its icon well apart from its name.
        HStack(spacing: 5) {
            Image(systemName: "square.stack.3d.up.fill")
            Text(name).lineLimit(1)
        }
        .font(.footnote.weight(.medium)).foregroundStyle(.tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Group \(name)")
            .accessibilityIdentifier("builds.detail.group")
    }
}

public extension MirrorBuild {
    /// What there is to say about a build besides its name, its version and its notes, in the
    /// order every screen lists it. A Mac that does not say one of them leaves it out.
    var facts: [(name: String, value: String)] {
        var facts: [(name: String, value: String)] = []
        if let published { facts.append(("Published", Date(timeIntervalSince1970: published).formatted(date: .abbreviated, time: .shortened))) }
        if let group, !group.isEmpty { facts.append(("Group", group)) }
        if let size { facts.append(("Download size", MirrorInstallRoom.size(size))) }
        if let installedSize { facts.append(("Installed size", MirrorInstallRoom.size(installedSize))) }
        if let minimumOS { facts.append(("Requires", "iOS \(minimumOS) or later")) }
        if let expires { facts.append(("Installable until", Date(timeIntervalSince1970: expires).formatted(date: .abbreviated, time: .omitted))) }
        if let devices { facts.append(("Signed for", devices == 1 ? "1 device" : "\(devices) devices")) }
        return facts
    }
}

/// The facts a row has room for: "1.2 (7) · 5 minutes ago · 8.7 MB".
private enum BuildFacts {
    static func line(for build: MirrorBuild, version: Bool = true, size: Bool = true) -> String {
        var parts = version ? [build.versionText] : []
        if let published = build.published {
            parts.append(Date(timeIntervalSince1970: published).formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
        if size, let bytes = build.size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        return parts.joined(separator: " · ")
    }
}

/// For a build of this app: whether it is the one running, or newer.
private struct BuildBadge: View {
    let build: MirrorBuild

    var body: some View {
        if StreamSession.isThisApp(build) {
            if StreamSession.updatesThisApp(build) {
                badge("UPDATE", .green)
            } else if Int(build.build) == StreamSession.ownBuild {
                badge("INSTALLED", .gray)
            }
        }
    }

    private func badge(_ text: String, _ colour: Color) -> some View {
        Text(text).font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(colour.opacity(0.25), in: Capsule()).foregroundStyle(colour)
    }
}

/// A tile standing for the app: its first letter on a colour of its own, the same for every build
/// of the same app. The Mac does not send the app's icon.
public struct BuildIcon: View {
    public let build: MirrorBuild
    public let size: CGFloat

    public init(build: MirrorBuild, size: CGFloat) {
        self.build = build
        self.size = size
    }

    private static let colours: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan]

    public var body: some View {
        let colour = Self.colours[build.bundleID.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 9973 } % Self.colours.count]
        Text(String(build.name.first ?? "?").uppercased())
            .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(colour.gradient, in: RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One line over the picture or the list: a build is ready, with Install and a way to see them all.
public struct BuildNotice: View {
    public let build: MirrorBuild
    public let session: StreamSession
    public let showAll: () -> Void

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.app.fill").foregroundStyle(.tint)
            Button(action: showAll) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(StreamSession.updatesThisApp(build) ? "Update ready" : "Build ready").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    Text("\(build.name) \(build.versionText)").font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("builds.notice.open")
            Spacer(minLength: 4)
            Button("Install") {
                session.install(build)
                showAll()       // what happens next is said there, or the setup opens there
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("builds.notice.install")
            Button { session.announcedBuild = nil } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7)).frame(width: 28, height: 28)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.18)))
        .frame(maxWidth: 420)
        .padding(.horizontal, 12)
        // Its own element with the buttons inside it: an identifier on a plain stack is given to them all.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("builds.notice")
    }

    public init(build: MirrorBuild, session: StreamSession, showAll: @escaping () -> Void) {
        self.build = build
        self.session = session
        self.showAll = showAll
    }
}

/// The one-time setup that lets iOS install builds from this device: installing the certificate
/// the Mac made and switching it on. iOS gives no way to do either for the person, so this says
/// exactly where to tap, and checks by itself each time they come back.
public struct LocalInstallSetup: View {
    public let session: StreamSession
    public let macName: String
    @Environment(\.dismiss) private var dismiss
    /// The steps as a video, which floats over Safari and Settings while the person follows them.
    @State private var tutorial = MirrorPlatformViews.current.makeTutorial?()
    private var hasVideo: Bool { tutorial?.available == true }

    private var ready: Bool {
        if case .ready = session.localInstall { return true }
        return false
    }

    public var body: some View {
        GeometryReader { proxy in
            if ScreenBalance(proxy).wide {
                wide(proxy)
            } else {
                narrow
                    .screenColumn()
                    .background(Color.groupedBackground)
            }
        }
        .background(Color.black)
        .navigationTitle("Set Up Installs")
        .inlineTitle()
        .onAppear {
            session.checkLocalInstall()
            if !ready { tutorial?.play() }
        }
        .onDisappear {
            tutorial?.stop()
            session.pendingInstall = nil
        }
        .onChange(of: ready) { _, now in
            if now { tutorial?.stop() }
        }
    }

    private var video: some View {
        (tutorial?.view ?? AnyView(EmptyView()))
            // An element of its own, whatever the player's view offers.
            .accessibilityElement()
            .accessibilityLabel("A video of the steps")
            .accessibilityIdentifier("local.setup.video")
    }

    private func open() {
        tutorial?.play()     // playing in view, so iOS floats it when this app is left
        session.installAuthority()
    }

    /// Installs the build that was asked for, now that it can be, or just goes back.
    private func finish() {
        let wanted = session.pendingInstall
        dismiss()
        if let wanted { session.install(wanted) }
    }

    private var finishTitle: String { session.pendingInstall.map { "Install \($0.name) \($0.versionText)" } ?? "Done" }

    private var explanation: String {
        "A one-time setup, so builds from \(macName) can be installed on this device."
    }

    private static let steps: [(title: String, detail: String)] = [
        ("Download it", "In Safari, tap Allow, then Close."),
        ("Install it", "Settings › Profile Downloaded › Install."),
        ("Switch it on", "Settings › General › About › Certificate Trust Settings."),
    ]

    /// A wide screen: the video stands at one side, as tall as the screen allows, and what to do
    /// is beside it at a width that reads well. Nothing runs the width of the screen.
    private func wide(_ proxy: GeometryProxy) -> some View {
        let balance = ScreenBalance(proxy)
        let column = VStack(alignment: .leading, spacing: 16) {
            if ready {
                Label("Ready", systemImage: "checkmark.seal.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                    .accessibilityIdentifier("local.setup.ready")
                Text("Installs are set up").font(.title.weight(.bold))
                Button(action: finish) { Text(finishTitle).font(.body.weight(.semibold)).padding(.horizontal, 10) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .accessibilityIdentifier("local.setup.done")
            } else {
                HStack(spacing: 14) {
                    Label("Not set up yet", systemImage: "hourglass").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                    Button("Check Again") { session.checkLocalInstall() }
                        .font(.subheadline)
                        .accessibilityIdentifier("local.setup.check")
                }
                if let hint = session.setupHint {
                    Label(hint, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("local.setup.hint")
                }
                Text("Set up installs, once").font(.title.weight(.bold))
                Text(explanation)
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action: open) { Text("Open the Certificate in Safari").font(.body.weight(.semibold)).padding(.horizontal, 10) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .accessibilityIdentifier("local.setup.open")
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(index + 1)").font(.footnote.weight(.bold)).foregroundStyle(.white)
                                .frame(width: 24, height: 24).background(Color.accentColor, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title).font(.subheadline.weight(.semibold))
                                Text(index == 2 ? step.detail + " Switch on “\(session.installAuthorityName)”." : step.detail)
                                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.top, 4)
                Label("Works only for installs on this device", systemImage: "lock.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 370, alignment: .leading)
        return HStack(alignment: .center, spacing: 40) {
            if ready {
                Artwork(scene: .ready, width: 280)
            } else if hasVideo {
                video
                    // As tall as the screen allows, and no wider than leaves the steps their room.
                    .frame(maxWidth: max(180, proxy.size.width - 370 - 40 - 48), maxHeight: min(proxy.size.height - 36, 600))
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            // Centred beside the video when it fits, as it does unless the type is very large.
            ViewThatFits(in: .vertical) {
                column
                ScrollView { column }
            }
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.leading, balance.leading)
        .padding(.trailing, balance.trailing)
    }

    private var narrow: some View {
        List {
            // First, so it is in view the moment the person comes back from Settings.
            Section {
                if ready {
                    Label("Ready to install", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        .accessibilityIdentifier("local.setup.ready")
                    Button(finishTitle, action: finish)
                        .font(.body.weight(.semibold))
                        .accessibilityIdentifier("local.setup.done")
                } else {
                    HStack {
                        Label("Not set up yet", systemImage: "hourglass").foregroundStyle(.orange)
                        Spacer()
                        Button("Check Again") { session.checkLocalInstall() }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("local.setup.check")
                    }
                    if let hint = session.setupHint {
                        Label(hint, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.orange)
                            .accessibilityIdentifier("local.setup.hint")
                    }
                }
            }
            if !ready {
                // The video and the button that starts it all, both in view without scrolling.
                Section {
                    if hasVideo {
                        video
                            .frame(maxHeight: 360)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    }
                    Button(action: open) {
                        Text("Open the Certificate in Safari").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    .accessibilityIdentifier("local.setup.open")
                } footer: {
                    Text(hasVideo ? "The video follows you into Safari and Settings." : "")
                }
            }
            Section {
                Text(explanation).font(.subheadline)
            }
            Section("1 · Download it") {
                Text(Self.steps[0].detail).font(.subheadline)
            }
            Section("2 · Install it") {
                Text(Self.steps[1].detail).font(.subheadline)
            }
            Section("3 · Switch it on") {
                Text("Settings › General › About › Certificate Trust Settings. Switch on “\(session.installAuthorityName)”.").font(.subheadline)
            }
            // Said once, in a few words. Explaining how it is safe makes people wonder whether it is.
            Section {
                Label("Works only for installs on this device", systemImage: "lock.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
    }

    public init(session: StreamSession, macName: String) {
        self.session = session
        self.macName = macName
    }
}
