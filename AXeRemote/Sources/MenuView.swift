import AppKit
import MirrorCore
import RemoteCore
import SwiftUI

/// What opens under the menu bar icon: the two services, what has happened lately and the app's commands.
/// It is as tall as what it has to show and no taller.
struct MenuView: View {
    static let width: CGFloat = 348

    @Environment(AppModel.self) private var model
    let dismiss: () -> Void

    var body: some View {
        // The clock is only needed to count down to a restart, but a tick a second costs nothing while the panel is open.
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let shown = model.controller.presentation(at: clock.date)
            VStack(alignment: .leading, spacing: 0) {
                header(shown.summary)
                if shown.needsXcode {
                    XcodeNotice(compact: true, dismiss: dismiss)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
                VStack(spacing: 8) {
                    ServiceCard(row: shown.server, act: act)
                    ServiceCard(row: shown.bridge, act: act)
                }
                .padding(.horizontal, 12)

                if model.settings.showsOtherMacsInMenu, !model.viewer.hosts.isEmpty {
                    otherMacs(model.viewer.hosts)
                }
                if let version = model.updates.waiting {
                    update(version)
                }
                let recent = Array(model.controller.activity.items.prefix(4))
                if !recent.isEmpty {
                    activity(recent, now: clock.date)
                }
                commands
            }
            .frame(width: Self.width)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func header(_ summary: String) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIcon.image)
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text("AXe")
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 13)
        .padding(.bottom, 11)
        .accessibilityElement(children: .combine)
    }

    private func update(_ version: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text("AXe \(version) is ready to install.")
                .font(.system(size: 12))
            Spacer()
            Button("Update…") {
                dismiss()
                model.updates.check()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func activity(_ items: [ActivityItem], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Recent activity")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 1)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ActivityLog.label(for: item.at, now: now))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 38, alignment: .leading)
                    Text(item.text)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    /// The Macs this one is paired with: a click opens that Mac's simulators in a window.
    private func otherMacs(_ hosts: [PairedHost]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Other Macs")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(hosts) { host in
                    OtherMacRow(host: host, showing: model.windows?.viewer(host.id)?.session.showing?.name) { open(.viewer(host.id)) }
                    if host.id != hosts.last?.id { Divider().padding(.leading, 44) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    private var commands: some View {
        VStack(spacing: 0) {
            MenuDivider().padding(.top, 12)
            MenuCommand("Pair a Device…") { open(.pair) }
            MenuCommand("Connect to Another Mac…") { open(.connect) }
            MenuDivider()
            MenuCommand("Settings…", shortcut: "⌘,") { open(.settings(.general)) }
                .keyboardShortcut(",", modifiers: .command)
            if model.updates.isAvailable {
                MenuCommand("Check for Updates…") {
                    dismiss()
                    model.updates.check()
                }
            }
            MenuCommand("About AXe") { open(.about) }
            MenuDivider()
            MenuCommand("Quit AXe", shortcut: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.bottom, 5)
    }

    private func open(_ screen: Screen) {
        dismiss()
        model.windows?.show(screen)
    }

    private func act(_ kind: ServiceKind, _ action: CardAction) {
        switch action {
        case .set(let on): model.controller.set(kind, on: on)
        case .row(.tryNow): model.controller.tryNow(kind)
        case .row(.startAgain): model.controller.set(kind, on: true)
        case .row(.setUp): open(.bridge)
        case .row(.pair): open(.pair)
        case .log:
            dismiss()
            model.showLog(kind)
        }
    }
}

enum CardAction {
    case set(Bool)
    case row(RowAction)
    case log
}

/// One service: what it is, how it is, its switch and the one thing worth doing about it.
struct ServiceCard: View {
    let row: ServiceRow
    let act: (ServiceKind, CardAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                GlyphTile(kind: row.kind, active: row.isOn)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.kind.title)
                            .font(.system(size: 13, weight: .semibold))
                        if row.kind.isBeta { BetaBadge() }
                    }
                    HStack(spacing: 5) {
                        StatusDot(tone: row.tone, pulses: row.inUse)
                        Text(row.status)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(row.tone.text)
                            .contentTransition(.opacity)
                    }
                }
                Spacer(minLength: 8)
                Toggle(row.kind.title, isOn: Binding(get: { row.isOn }, set: { act(row.kind, .set($0)) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!row.canToggle)
            }
            HStack(alignment: .center, spacing: 10) {
                detail
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let action = row.action {
                    Button(title(action)) { act(row.kind, .row(action)) }
                        .controlSize(.small)
                        .fixedSize()
                }
            }
            // Room for two lines always, so the card does not grow and shrink as its message changes.
            .frame(minHeight: 30, alignment: .top)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5))
        .animation(.easeInOut(duration: 0.2), value: row.status)
    }

    @ViewBuilder private var detail: some View {
        if let code = row.code {
            VStack(alignment: .leading, spacing: 3) {
                Text(code)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .accessibilityLabel("Pairing code \(code)")
                Text(row.detail)
            }
        } else if row.showsLog {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                (Text(row.detail + " ") + Text("Show log").foregroundColor(.accentColor).underline())
                    .onTapGesture { act(row.kind, .log) }
                    .accessibilityAction(named: "Show log") { act(row.kind, .log) }
            }
        } else {
            Text(row.detail)
        }
    }

    private func title(_ action: RowAction) -> String {
        switch action {
        case .tryNow: "Try Now"
        case .startAgain: "Start Again"
        case .setUp: "Set Up…"
        case .pair: "Pair…"
        }
    }
}

/// One paired Mac in the menu: its name, and what of it is open here.
struct OtherMacRow: View {
    let host: PairedHost
    /// The simulator a window is showing from this Mac, if one is.
    let showing: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: host.name.localizedCaseInsensitiveContains("book") ? "macbook" : "desktopcomputer")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(showing.map { "Showing \($0)" } ?? "Open its simulators")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(hovered ? Color(nsColor: .quaternaryLabelColor).opacity(0.5) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(host.name), open its simulators")
        .accessibilityIdentifier("menu.mac.\(host.name)")
    }
}

struct MenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
    }
}

/// A row that looks and behaves like a menu item.
struct MenuCommand: View {
    let title: String
    var shortcut: String?
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, shortcut: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).foregroundStyle(hovered ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.tertiary))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(hovered ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovered ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { hovered = $0 }
    }
}
