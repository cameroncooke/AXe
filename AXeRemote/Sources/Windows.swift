import AppKit
import MirrorCore
import MirrorSession
import RemoteCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general, devices, macs, signing, updates, advanced

    var title: String { self == .macs ? "Other Macs" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "switch.2"
        case .devices: "ipad.and.iphone"
        case .macs: "macbook.and.iphone"
        case .signing: "signature"
        case .updates: "arrow.down.to.line"
        case .advanced: "slider.horizontal.3"
        }
    }
}

/// Everything the app can put on screen.
enum Screen: Equatable {
    case menu
    case welcome
    case welcomePage(Int)
    case settings(SettingsTab)
    case about
    case pair
    case bridge
    /// Connecting to another Mac, to open its simulators here.
    case connect
    /// A paired Mac's simulators, by the Mac's ID.
    case viewer(String)

    /// From `AXE_REMOTE_SHOW`: menu, welcome, welcome:3, settings:devices, settings:macs, settings:signing, about, pair, bridge, connect.
    init?(argument: String) {
        let parts = argument.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "menu": self = .menu
        case "welcome": self = parts.count > 1 ? .welcomePage(Int(parts[1]) ?? 0) : .welcome
        case "settings": self = .settings(parts.count > 1 ? SettingsTab(rawValue: parts[1]) ?? .general : .general)
        case "about": self = .about
        case "pair": self = .pair
        case "bridge": self = .bridge
        case "connect": self = .connect
        default: return nil
        }
    }

    fileprivate var key: String {
        switch self {
        case .menu: "menu"
        case .welcome, .welcomePage: "welcome"
        case .settings: "settings"
        case .about: "about"
        case .pair: "pair"
        case .bridge: "bridge"
        case .connect: "connect"
        case .viewer(let id): "viewer:\(id)"
        }
    }
}

/// The app's windows: one of each, made when first asked for and let go when closed.
@MainActor
final class Windows: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var open: [String: NSWindow] = [:]
    /// The session behind each window that shows another Mac, by the window's key.
    private(set) var sessions: [String: StreamSession] = [:]
    /// What each of those windows has picked and opened, by the window's key.
    private(set) var hubs: [String: HubState] = [:]

    init(model: AppModel) {
        self.model = model
    }

    func show(_ screen: Screen, statusItem: StatusItemController? = nil) {
        if screen == .menu {
            // The icon has no place in the menu bar until the run loop has turned once.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                statusItem?.open()
                await self.announce { file in statusItem?.snapshot(to: file) }
            }
            return
        }
        let window = open[screen.key] ?? make(screen)
        open[screen.key] = window
        if case .settings(let tab) = screen, let tabs = window.contentViewController as? SettingsTabs {
            tabs.select(tab)
        }
        followDock()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        (window.contentViewController as? SettingsTabs)?.fit(animated: false)
        if TestHooks.show != nil {
            Task { @MainActor in await self.announce { file in Snapshot.write(window, to: file) } }
        }
    }

    /// Which windows are open, by name.
    var openScreens: [String] { open.keys.sorted() }

    /// A window that shows another Mac is worked in for a while and gets lost behind others, so
    /// while one is open the app is in the Dock and the app switcher, as any app with a window
    /// is. With none open it is a menu bar app again, with no Dock icon.
    private func followDock() {
        let wanted: NSApplication.ActivationPolicy = viewerWindows.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
    }

    private var viewerWindows: [NSWindow] {
        open.filter { $0.key.hasPrefix("viewer:") }.map(\.value)
    }

    /// The Dock icon was clicked: bring the windows that show other Macs forward, out of the Dock
    /// if they were put away there. False when there is none.
    func bringViewersForward() -> Bool {
        let windows = viewerWindows
        for window in windows {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        return !windows.isEmpty
    }

    func close(_ screen: Screen) {
        open[screen.key]?.close()
    }

    /// For the screenshot tool: take the picture once the screen has settled, then say so.
    private func announce(_ picture: (URL) -> Void) async {
        guard TestHooks.show != nil else { return }
        try? await Task.sleep(for: .seconds(TestHooks.settle))
        if let file = TestHooks.snapshot { picture(file) }
        print("shown")
        fflush(stdout)
    }

    private func make(_ screen: Screen) -> NSWindow {
        let window: NSWindow
        switch screen {
        case .menu:
            fatalError("The menu is the status item's panel, not a window.")
        case .welcome, .welcomePage:
            var page = 0
            if case .welcomePage(let wanted) = screen { page = wanted }
            window = hosted(WelcomeView(startPage: page) { [weak self] in self?.close(.welcome) }, title: "Welcome to AXe")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.isMovableByWindowBackground = true
        case .settings:
            let tabs = SettingsTabs(model: model)
            window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.title = "General"
        case .about:
            window = hosted(AboutView(), title: "About AXe")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.isMovableByWindowBackground = true
        case .pair:
            window = hosted(PairWindowView { [weak self] in self?.close(.pair) }, title: "Pair a Device")
            window.identifier = NSUserInterfaceItemIdentifier(screen.key)
        case .bridge:
            window = hosted(BridgeWindowView { [weak self] in self?.close(.bridge) }, title: "Set Up Wireless Bridge")
        case .connect:
            window = hosted(ConnectView { [weak self] host in
                self?.close(.connect)
                if let host { self?.show(.viewer(host.id)) }
            }, title: "Connect to Another Mac")
        case .viewer(let id):
            window = viewer(for: id, key: screen.key)
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(screen.key)
        window.center()
        return window
    }

    private func hosted(_ view: some View, title: String) -> NSWindow {
        let host = NSHostingController(rootView: view.environment(model))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = title
        return window
    }

    /// A window for a paired Mac, laid out as Device Hub is (`HubWindow`): its simulators and builds
    /// in a sidebar, the one picked in the middle, an inspector beside it. The session, the picture
    /// and the pairing behind it are the ones AXe Mirror uses on an iPhone (MirrorKit).
    private func viewer(for id: String, key: String) -> NSWindow {
        let session = StreamSession()
        let state = HubState(mac: id, defaults: TestHooks.defaults)
        sessions[key] = session
        hubs[key] = state
        let size = NSSize(width: 1180, height: 740)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = model.viewer.hosts.first { $0.id == id }
        let root = HubWindow(host: host, session: session, state: state,
                             switchTo: { [weak self] other in
                                 self?.show(.viewer(other.id))
                                 self?.close(.viewer(id))
                             },
                             connect: { [weak self] in self?.show(.connect) })
        let controller = NSHostingController(rootView: root.environment(model))
        controller.sizingOptions = []
        // The toolbar and the title are SwiftUI's, in this window's own title bar.
        controller.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = controller
        window.toolbarStyle = .unified
        window.setContentSize(size)
        window.contentMinSize = HubState.fullMinimum
        window.title = host?.name ?? "Another Mac"
        window.tabbingMode = .disallowed
        state.window = window
        state.compactControls = { [weak state, weak session] in
            guard let state, let session else { return AnyView(EmptyView()) }
            return AnyView(CompactControls(session: session, state: state))
        }
        state.keepsInFront = { [weak self] in self?.model.settings.keepsSimulatorsInFront ?? false }
        return window
    }

    /// Settings changed whether a simulator popped out into a window of its own stays in front.
    func keepViewersInFront(_ on: Bool) {
        for state in hubs.values { state.keepInFront(on) }
    }

    /// A device on this network asked this Mac for a pairing code: put one on screen for it, with
    /// its name. The window does not take the keyboard from what the person is doing.
    func showPairing(for request: PairRequest) {
        model.asking = request
        if let window = open[Screen.pair.key] {
            window.orderFrontRegardless()
        } else {
            show(.pair)
        }
    }

    /// The window that shows this Mac, if it is open, with its session and what it has picked.
    func viewer(_ id: String) -> (window: NSWindow, session: StreamSession, state: HubState)? {
        let key = Screen.viewer(id).key
        guard let window = open[key], let session = sessions[key], let state = hubs[key] else { return nil }
        return (window, session, state)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let key = window.identifier?.rawValue else { return }
        // A window closed is a Mac left: the simulator goes on running there.
        sessions.removeValue(forKey: key)?.stop()
        hubs[key] = nil
        if key == Screen.pair.key { model.asking = nil }
        // Let the views go, so a pairing code is withdrawn and nothing keeps polling behind a closed window.
        window.contentViewController = nil
        open[key] = nil
        followDock()
    }
}

/// The Settings window: the toolbar of tabs every Mac app's settings have, each tab its own height.
final class SettingsTabs: NSTabViewController {
    private var sizes: [SettingsTab: CGSize] = [:]

    init(model: AppModel) {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            // A tab says how tall it is, and again when what it shows changes: the window follows.
            let pane = SettingsPane(tab: tab).environment(model).onSize { [weak self] size in
                self?.sizes[tab] = size
                self?.fit(animated: true)
            }
            let host = NSHostingController(rootView: pane)
            host.sizingOptions = []
            host.title = tab.title
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            addTabViewItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not made from a nib.") }

    func select(_ tab: SettingsTab) {
        selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fit(animated: true)
    }

    /// Makes the window as tall as the tab it shows, growing or shrinking from the title bar down.
    func fit(animated: Bool) {
        guard let window = view.window, SettingsTab.allCases.indices.contains(selectedTabViewItemIndex) else { return }
        let tab = SettingsTab.allCases[selectedTabViewItemIndex]
        window.title = tab.title
        guard let content = sizes[tab], content.height > 0 else { return }
        // The title bar and the toolbar of tabs: what the window has above its content.
        let chrome = window.frame.height - window.contentLayoutRect.height
        var frame = window.frame
        frame.origin.y += frame.height - (content.height + chrome)
        frame.size = NSSize(width: content.width, height: content.height + chrome)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true, animate: animated && window.isVisible)
    }
}
