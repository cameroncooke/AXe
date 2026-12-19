import AppKit
import RemoteCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general, devices, updates, advanced

    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "switch.2"
        case .devices: "ipad.and.iphone"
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

    /// From `AXE_REMOTE_SHOW`: menu, welcome, welcome:3, settings:devices, about, pair, bridge.
    init?(argument: String) {
        let parts = argument.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "menu": self = .menu
        case "welcome": self = parts.count > 1 ? .welcomePage(Int(parts[1]) ?? 0) : .welcome
        case "settings": self = .settings(parts.count > 1 ? SettingsTab(rawValue: parts[1]) ?? .general : .general)
        case "about": self = .about
        case "pair": self = .pair
        case "bridge": self = .bridge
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
        }
    }
}

/// The app's windows: one of each, made when first asked for and let go when closed.
@MainActor
final class Windows: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var open: [String: NSWindow] = [:]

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
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        (window.contentViewController as? SettingsTabs)?.fit(animated: false)
        if TestHooks.show != nil {
            Task { @MainActor in await self.announce { file in Snapshot.write(window, to: file) } }
        }
    }

    /// Which windows are open, by name.
    var openScreens: [String] { open.keys.sorted() }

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
            window = hosted(WelcomeView(startPage: page) { [weak self] in self?.close(.welcome) }, title: "Welcome to AXe Remote")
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
            window = hosted(AboutView(), title: "About AXe Remote")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.isMovableByWindowBackground = true
        case .pair:
            window = hosted(PairWindowView { [weak self] in self?.close(.pair) }, title: "Pair a Device")
        case .bridge:
            window = hosted(BridgeWindowView { [weak self] in self?.close(.bridge) }, title: "Set Up Wireless Bridge")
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

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let key = window.identifier?.rawValue else { return }
        // Let the views go, so a pairing code is withdrawn and nothing keeps polling behind a closed window.
        window.contentViewController = nil
        open[key] = nil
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
