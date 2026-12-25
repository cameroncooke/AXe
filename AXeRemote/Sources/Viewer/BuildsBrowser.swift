import AppKit
import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import SwiftUI

/// One app's builds in the middle of the window, as a table. Builds published in groups are
/// under their group, a row that opens and closes: the builds of one branch or feature stay
/// together, and ten builds of each do not make one long mixed list. An app whose builds are in
/// one group, or in none, has no group rows: its builds are the list, and the group is in the
/// inspector.
///
/// Which builds belong together, and how many a group lists before the rest wait behind a row,
/// are the shared rules (`MirrorBuildGroup`, `MirrorBuildOutline`).
struct BuildsBrowser: View {
    let app: BuildApp
    @Bindable var state: HubState

    var body: some View {
        let groups = MirrorBuildGroup.groups(of: app.builds)
        let grouped = groups.count > 1
        let open = Self.open(groups, in: state, app: app.id)
        Table(of: BuildLine.self, selection: Binding(get: { Self.picked(app, in: state) }, set: { pick($0) })) {
            TableColumn("Version") { line in
                switch line.kind {
                case .build(let build):
                    Text(build.versionText).fontWeight(.semibold).lineLimit(1)
                case .group(let group):
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.title).fontWeight(.bold).lineLimit(1)
                        if let description = group.description {
                            Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                case .more(let waiting):
                    Text(waiting == 1 ? "Show 1 older build" : "Show \(waiting) older builds").foregroundStyle(.tint)
                }
            }
            .width(min: 150, ideal: 230)
            TableColumn("Published") { line in
                switch line.kind {
                case .build(let build): Text(BuildDates.published(build.published)).foregroundStyle(.secondary)
                case .group(let group): Text(BuildDates.latest(group.builds.first?.published)).foregroundStyle(.secondary)
                case .more: EmptyView()
                }
            }
            .width(min: 110, ideal: 160)
            TableColumn("Size") { line in
                switch line.kind {
                case .build(let build): Text(build.size.map(MirrorInstallRoom.size) ?? "").foregroundStyle(.secondary).monospacedDigit()
                case .group(let group): Text(group.countText).foregroundStyle(.secondary)
                case .more: EmptyView()
                }
            }
            .width(min: 70, ideal: 90)
            TableColumn("Expires in") { line in
                if case .build(let build) = line.kind {
                    let left = MirrorBuildOutline.timeLeft(expires: build.expires, now: Date().timeIntervalSince1970)
                    Text(left).foregroundStyle(left == "Expired" ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).monospacedDigit()
                }
            }
            .width(min: 70, ideal: 90)
        } rows: {
            if grouped {
                ForEach(groups) { group in
                    DisclosureTableRow(BuildLine(id: .group(group.id), kind: .group(group)),
                                       isExpanded: Binding(get: { open.contains(group.id) }, set: { toggle(group.id, $0, from: open) })) {
                        let rows = MirrorBuildOutline.rows(of: group, whole: state.whole.contains("\(app.id)/\(group.id)"), picked: Self.pickedBuild(app, in: state)?.id)
                        ForEach(rows.listed) { TableRow(BuildLine(id: .build($0.id), kind: .build($0))) }
                        if rows.waiting > 0 { TableRow(BuildLine(id: .more(group.id), kind: .more(rows.waiting))) }
                    }
                }
            } else {
                ForEach(app.builds) { TableRow(BuildLine(id: .build($0.id), kind: .build($0))) }
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .accessibilityIdentifier("hub.builds")
    }

    /// A row of the table: a build, a group that opens to its builds, or a group's older builds.
    struct BuildLine: Identifiable {
        enum Kind {
            case build(MirrorBuild)
            case group(MirrorBuildGroup)
            case more(Int)
        }
        let id: HubState.BuildRow
        let kind: Kind
    }

    /// The row picked: the person's choice while it is still there, the app's newest build until then.
    @MainActor static func picked(_ app: BuildApp, in state: HubState) -> HubState.BuildRow? {
        switch state.picked[app.id] {
        case .build(let id)? where app.builds.contains { $0.id == id }: return .build(id)
        case .group(let id)? where MirrorBuildGroup.groups(of: app.builds).contains { $0.id == id }: return .group(id)
        default: return app.builds.first.map { .build($0.id) }
        }
    }

    @MainActor static func pickedBuild(_ app: BuildApp, in state: HubState) -> MirrorBuild? {
        guard case .build(let id)? = picked(app, in: state) else { return nil }
        return app.builds.first { $0.id == id }
    }

    /// The groups that are open: the ones the person left open, or the one with the newest build.
    @MainActor static func open(_ groups: [MirrorBuildGroup], in state: HubState, app: String) -> Set<String> {
        state.open[app] ?? Set([MirrorBuildOutline.opensFirst(groups)].compactMap { $0 })
    }

    private func pick(_ row: HubState.BuildRow?) {
        switch row {
        case .more(let group)?: state.whole.insert("\(app.id)/\(group)")      // not a row to stay on: it opens the rest
        case let row?: state.picked[app.id] = row
        case nil: break
        }
    }

    private func toggle(_ group: String, _ on: Bool, from open: Set<String>) {
        var open = open
        if on { open.insert(group) } else { open.remove(group) }
        state.open[app.id] = open
    }
}

/// When a build was published, as a table says it: "Today, 09:12", "Yesterday, 18:40", "18 Dec, 16:20".
enum BuildDates {
    static func published(_ time: Double?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let time else { return "" }
        let date = Date(timeIntervalSince1970: time)
        let clock = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(clock)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday, \(clock)" }
        let year = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return "\(date.formatted(year ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())), \(clock)"
    }

    /// A group's newest build: "Latest today, 09:12".
    static func latest(_ time: Double?, now: Date = Date()) -> String {
        let text = published(time, now: now)
        guard let first = text.first else { return "" }
        return "Latest " + (text.hasPrefix("Today") || text.hasPrefix("Yesterday") ? first.lowercased() + text.dropFirst() : text)
    }
}

/// The inspector beside an app's builds: the build picked, with what is new in it, what it needs,
/// and the group it is in; or the group picked. A Mac cannot install a build, so in place of
/// Install it passes the build on to the iPhone or iPad that can, or shows its web page's code.
struct BuildInspector: View {
    let app: BuildApp
    let host: PairedHost
    let session: StreamSession
    @Bindable var state: HubState
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch BuildsBrowser.picked(app, in: state) {
                case .build(let id)?:
                    if let build = app.builds.first(where: { $0.id == id }) { detail(build) }
                case .group(let id)?:
                    if let group = MirrorBuildGroup.groups(of: app.builds).first(where: { $0.id == id }) { detail(group) }
                default:
                    Text("Pick a build to see what is in it.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onChange(of: state.picked[app.id]) {
            copied = false
            state.showsCode = false
            session.passedOn = nil
        }
    }

    @ViewBuilder
    private func detail(_ build: MirrorBuild) -> some View {
        HStack(spacing: 11) {
            BuildIcon(build: build, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(build.name).font(.system(size: 15, weight: .bold)).lineLimit(2)
                Text("Version \(build.versionText)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.build.title")
        actions(for: build)
        VStack(alignment: .leading, spacing: 5) {
            Text("What’s New").font(.system(size: 12, weight: .bold))
            if let notes = build.notes, !notes.isEmpty {
                Text(notes).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("hub.build.notes")
            } else {
                Text("No notes were published with this build.").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        FactCard(facts: build.facts.filter { $0.name != "Group" }.map { ($0.name, $0.value) } + [("Bundle ID", build.bundleID)])
        Button {
            MirrorPlatform.current.copy(build.id)
            copied = true
        } label: {
            HStack {
                Text(copied ? "Build ID copied" : "Build ID").font(.system(size: 12, weight: .medium))
                Spacer(minLength: 6)
                Text(build.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption).foregroundStyle(copied ? Color.green : Color.accentColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy the build’s ID, which axe remote builds lists on \(host.name)")
        if let group = MirrorBuildGroup.groups(of: app.builds).first(where: { $0.builds.contains { $0.id == build.id } }), group.name != nil {
            Text("Group").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 2).padding(.bottom, -8)
            groupCard(group)
        }
    }

    @ViewBuilder
    private func detail(_ group: MirrorBuildGroup) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 20)).foregroundStyle(.tint)
                .frame(width: 46, height: 46)
                .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(.system(size: 15, weight: .bold)).lineLimit(2)
                Text("A group of \(app.newest.name)’s builds").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        groupCard(group)
        if let newest = group.builds.first {
            FactCard(facts: [("Newest", newest.versionText), ("Published", BuildDates.published(newest.published))])
        }
        Text(group.name == nil ? "These builds were published in no group." : "Builds published with --group \(group.name ?? "") are listed together here.")
            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    private func groupCard(_ group: MirrorBuildGroup) -> some View {
        FactCard(facts: [("Name", group.title), ("For", group.description ?? ""),
                         ("Builds", "\(group.builds.count)")])
            .accessibilityIdentifier("hub.build.group")
    }

    // MARK: Getting a build onto a device

    @ViewBuilder
    private func actions(for build: MirrorBuild) -> some View {
        let page = build.page.flatMap { URL(string: $0) }
        let sending = session.passingOn == build.id
        HStack(spacing: 8) {
            Button { session.passOn(build) } label: {
                Label(sending ? "Sending…" : "Send to iPhone", systemImage: "paperplane.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(session.state != .connected || session.passingOn != nil || build.isExpired())
            .help("Offers this build in AXe Mirror on the iPhones and iPads connected to \(host.name)")
            .accessibilityIdentifier("hub.build.send")
            if page != nil {
                Button { state.showsCode = true } label: { Label("Install Code", systemImage: "qrcode").frame(maxWidth: .infinity) }
                    .help("A code to scan with an iPhone’s camera, which opens the build’s web page")
                    .accessibilityIdentifier("hub.build.code")
                    .popover(isPresented: $state.showsCode, arrowEdge: .bottom) {
                        if let page { InstallCode(build: build, page: page) }
                    }
            }
        }
        .controlSize(.large)
        if let result = session.passedOn, result.id == build.id {
            Label(result.summary(build: "\(build.name) \(build.versionText)", mac: host.name),
                  systemImage: result.devices.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(result.devices.isEmpty ? AnyShapeStyle(.orange) : AnyShapeStyle(.green))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("hub.build.sent")
        } else if build.isExpired() {
            Label("This build has expired: its signing profile is no longer valid. Publish it again on \(host.name).", systemImage: "clock.badge.exclamationmark")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(page == nil
                 ? "A Mac cannot install this itself. Send it to an iPhone or iPad that has AXe Mirror open on \(host.name)."
                 : "A Mac cannot install this itself. Send it to an iPhone or iPad that has AXe Mirror open on \(host.name), or show its code to scan.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A build's web page as a code an iPhone's camera reads, with the address under it to copy.
private struct InstallCode: View {
    let build: MirrorBuild
    let page: URL
    @State private var copied = false

    var body: some View {
        VStack(spacing: 10) {
            Text("\(build.name) \(build.versionText)").font(.headline)
            if let code = PairingPanel.qr(page.absoluteString) {
                Image(nsImage: code)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 200, height: 200)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Install code for \(build.name) \(build.versionText)")
            }
            Text("Point an iPhone or iPad’s camera at it to open the build’s page, then install from there.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Link Copied" : "Copy Link") {
                MirrorPlatform.current.copy(page.absoluteString)
                copied = true
            }
        }
        .padding(18)
        .frame(width: 260)
        .accessibilityIdentifier("hub.build.codeSheet")
    }
}
