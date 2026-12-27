import AppKit
import RemoteCore
import SwiftUI

/// The first thing a new person sees: what the app is, what each service does, and only then the switches.
/// Nothing is turned on until Done, but for the server when it comes to pairing: a device connects as soon as
/// it is paired, and with no server to answer it would say that it could not.
struct WelcomeView: View {
    enum Page: Int { case welcome, server, bridge, pair, bridgeSetup, done, otherMacs, getMirror }

    @Environment(AppModel.self) private var model
    let finish: () -> Void

    @State private var page: Page
    @State private var serverOn: Bool?
    @State private var bridgeOn: Bool?
    @State private var opensAtLogin = true
    @State private var keepsUpToDate = true
    @State private var paired = false
    @State private var forward = true

    init(startPage: Int = 0, finish: @escaping () -> Void) {
        self.finish = finish
        _page = State(initialValue: Page(rawValue: startPage) ?? .welcome)
    }

    // The switches start as Settings has them; on a first run, the server on and the bridge, a beta, off.
    private var server: Bool { serverOn ?? (model.settings.welcomed ? model.settings.startServerOnOpen : true) }
    private var bridge: Bool { bridgeOn ?? model.settings.startBridgeOnOpen }

    private var pages: [Page] {
        [.welcome, .server, .bridge, .getMirror, .pair] + (bridge ? [.bridgeSetup] : []) + [.otherMacs, .done]
    }

    private var hasDevice: Bool { paired || model.controller.devices?.isEmpty == false }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                content
                    .id(page)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 24 : -24)),
                                            removal: .opacity.combined(with: .offset(x: forward ? -24 : 24))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 720, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .welcome: welcome
        case .server: serverPage
        case .bridge: bridgePage
        case .getMirror: getMirrorPage
        case .pair: pairPage
        case .bridgeSetup: bridgeSetupPage
        case .done: donePage
        case .otherMacs: otherMacsPage
        }
    }

    // MARK: Pages

    private var welcome: some View {
        plain {
            Image(nsImage: AppIcon.image)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            title("Welcome to AXe")
            lead("Use this Mac's simulators, builds and Xcode from wherever you and your iPhone are.")
            HStack(spacing: 12) {
                feature(.server, "Simulators and builds on your iPhone, through AXe Mirror.")
                feature(.bridge, "Xcode stays connected to your iPhone when you leave home.")
            }
            .padding(.top, 24)
        }
    }

    private var serverPage: some View {
        pictured(ServerIllustration()) {
            title("AXe Server")
            lead("Open and control this Mac's simulators from AXe Mirror on your iPhone or iPad, and install the builds it makes.")
            if model.controller.status?.needsXcode == true {
                // What has to be put right first takes the place of the three points: there is not room for both.
                XcodeNotice()
                    .frame(width: 520)
                    .padding(.top, 16)
            } else {
                points([("globe", "Works at home\nand away"), ("lock", "Only devices you\npair can connect"), ("bolt", "Nothing to set up\non your router")])
            }
            switchRow("Turn on AXe Server", isOn: Binding(get: { server }, set: { serverOn = $0 }))
        }
    }

    private var bridgePage: some View {
        pictured(BridgeIllustration()) {
            HStack(spacing: 8) {
                title("Wireless Bridge")
                BetaBadge().padding(.top, 14)
            }
            lead("Xcode keeps its connection to your iPhone after you leave home, so you and your agents can still build, run and debug on it.")
            points([("hammer", "Install, run and debug\nover mobile data"), ("wifi", "Connects on home Wi‑Fi,\nthen follows the iPhone"), ("iphone", "Uses Developer VPN\nin AXe Mirror")])
            switchRow("Turn on Wireless Bridge", isOn: Binding(get: { bridge }, set: { bridgeOn = $0 }))
        }
    }

    private var getMirrorPage: some View {
        plain {
            title("Get AXe Mirror", top: 0)
            lead("AXe Mirror is the app for your iPhone and iPad that connects to this Mac. Scan this code with the Camera to get it from the App Store.")
            QRCode(text: Self.appStore.absoluteString, label: "AXe Mirror in the App Store, to scan with the Camera")
                .padding(.top, 16)
            Link("Open in the App Store", destination: Self.appStore)
                .font(.system(size: 13))
                .padding(.top, 14)
            Text("Already have it? Choose Continue to pair.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
        }
    }

    private static let appStore = URL(string: "https://apps.apple.com/app/id6836545597")!

    private var pairPage: some View {
        plain {
            title("Pair your iPhone", top: 0)
            lead(hasDevice && !paired ? "\(Presenter.pairedNames(model.controller.devices ?? [])) already paired. Scan this code in AXe Mirror to add another device."
                                      : "In AXe Mirror on your iPhone or iPad, scan this code or type it in.")
            PairingPanel { _ in paired = true }
                .padding(.top, 16)
        }
        .task {
            // The first status settles what is wanted from Settings, and would undo this.
            while model.controller.status == nil {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
            if model.controller.plans[.server]?.wanted != true { model.controller.set(.server, on: true) }
        }
    }

    private var bridgeSetupPage: some View {
        plain {
            title("Set up the bridge", top: 0)
            lead("Keep your iPhone unlocked and on this Wi‑Fi for a moment. AXe finds the rest.")
            BridgeChecklist()
                .frame(width: 440)
                .padding(.top, 18)
        }
    }

    private var otherMacsPage: some View {
        let macs = model.viewer.hosts
        return pictured(ViewerIllustration()) {
            title("Simulators from another Mac")
            lead("Have a second Mac? Open the simulators running on it in a window here, and click, drag and type in them as if they were local.")
            points([("desktopcomputer", "Build on the fast Mac,\nwork on this one"), ("globe", "Works at home\nand away"), ("lock", "Only Macs you\npair can connect")])
            Button("Connect to Another Mac…") { model.windows?.show(.connect) }
                .controlSize(.large)
                .padding(.top, 18)
            Text(macs.isEmpty ? "Optional. You can do this later from the menu."
                              : "\(macs.map(\.name).formatted(.list(type: .and))) \(macs.count == 1 ? "is" : "are") in the menu, under Other Macs.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
    }

    private var donePage: some View {
        pictured(MenuBarIllustration()) {
            title("AXe lives in your menu bar")
            lead("Click the icon to turn a service on or off and to see what it is doing.")
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Open AXe when I log in", isOn: $opensAtLogin)
                if model.updates.isAvailable {
                    Toggle("Keep AXe up to date automatically", isOn: $keepsUpToDate)
                }
            }
            .padding(.top, 18)
            if model.iconHiddenBySystem {
                HiddenIconNotice()
                    .frame(width: 520)
                    .padding(.top, 16)
            }
        }
    }

    // MARK: Parts

    /// A page with a picture: the picture runs the width of the window, and the rest sits under it.
    private func pictured(_ picture: some View, @ViewBuilder rest: () -> some View) -> some View {
        VStack(spacing: 0) {
            picture
                .frame(width: WelcomePicture.size.width, height: WelcomePicture.size.height)
                .clipped()
            Divider()
            VStack(spacing: 0) { rest() }
                .padding(.horizontal, 56)
                .frame(maxHeight: .infinity)
        }
    }

    /// A page without one.
    private func plain(@ViewBuilder _ rest: () -> some View) -> some View {
        VStack(spacing: 0) { rest() }
            .padding(.horizontal, 56)
            .padding(.top, 28)
    }

    private func title(_ text: String, top: CGFloat = 14) -> some View {
        Text(text)
            .font(.system(size: 26, weight: .bold))
            .padding(.top, top)
            .accessibilityAddTraits(.isHeader)
    }

    private func lead(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 500)
            .padding(.top, 10)
    }

    private func feature(_ kind: ServiceKind, _ line: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            GlyphTile(kind: kind, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(kind.title).font(.system(size: 13, weight: .semibold))
                    if kind.isBeta { BetaBadge() }
                }
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }

    private func points(_ items: [(String, String)]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(items, id: \.1) { symbol, text in
                VStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 17))
                        .foregroundStyle(Color.accentColor)
                        .frame(height: 20)
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                        .lineSpacing(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(width: 520)
        .padding(.top, 16)
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 420)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .padding(.top, 16)
    }

    // MARK: Moving between pages

    private var footer: some View {
        let index = pages.firstIndex(of: page) ?? 0
        return ZStack {
            HStack(spacing: 6) {
                ForEach(pages.indices, id: \.self) { dot in
                    Circle()
                        .fill(dot == index ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Page \(index + 1) of \(pages.count)")
            HStack(spacing: 10) {
                if index > 0 {
                    Button("Back") { move(-1) }
                }
                Spacer()
                switch page {
                case .pair where !hasDevice:
                    Button("Skip for Now") { move(1) }
                    Button("Continue") { move(1) }.keyboardShortcut(.defaultAction).disabled(true)
                case .bridgeSetup where model.controller.setup?.problem != nil || model.controller.setup == nil:
                    Button("Set Up Later") { move(1) }
                    Button("Continue") { move(1) }.keyboardShortcut(.defaultAction).disabled(true)
                case .done:
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                default:
                    Button("Continue") { move(1) }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
    }

    private func move(_ step: Int) {
        guard let index = pages.firstIndex(of: page), pages.indices.contains(index + step) else { return }
        forward = step > 0
        withAnimation(.easeInOut(duration: 0.28)) { page = pages[index + step] }
    }

    /// Now, and not before, the choices take effect.
    private func done() {
        let settings = model.settings
        settings.startServerOnOpen = server
        settings.startBridgeOnOpen = bridge
        settings.welcomed = true
        let controller = model.controller
        Task {
            // The server may still be starting for the pairing, and is not told anything until it has.
            while controller.pending[.server] != nil { try? await Task.sleep(for: .milliseconds(200)) }
            if controller.plans[.server]?.wanted != server { controller.set(.server, on: server) }
        }
        // A bridge that still needs setting up waits in the menu, where it says what it needs.
        if bridge, model.controller.setup?.problem == nil, model.controller.setup != nil, model.controller.plans[.bridge]?.wanted != true {
            model.controller.set(.bridge, on: true)
        } else if !bridge, model.controller.plans[.bridge]?.wanted == true {
            model.controller.set(.bridge, on: false)
        }
        if opensAtLogin != model.opensAtLogin { model.setOpensAtLogin(opensAtLogin) }
        if model.updates.isAvailable { model.updates.keepUpToDate(keepsUpToDate) }
        model.allowNotifications()
        finish()
    }
}

extension Presenter {
    /// "iPhone Duo is", "iPhone Duo and iPad Pro are".
    static func pairedNames(_ devices: [PairedDevice]) -> String {
        let names = devices.map(\.name)
        switch names.count {
        case 0: return "No device is"
        case 1: return "\(names[0]) is"
        case 2: return "\(names[0]) and \(names[1]) are"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more are"
        }
    }
}
