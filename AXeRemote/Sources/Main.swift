import AppKit
import RemoteCore

@main
enum AXeRemote {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var statusItem: StatusItemController?
    private var windows: Windows?
    private var signals: [DispatchSourceSignal] = []
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel()
        let windows = Windows(model: model)
        model.windows = windows
        self.model = model
        self.windows = windows
        statusItem = StatusItemController(model: model)
        model.statusItem = statusItem
        NSApp.mainMenu = MainMenu.make(model: model)

        // `kill` and a log-out end the app the same way Quit does, so the services are stopped or left as Settings says.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        model.start()
        if let appearance = TestHooks.appearance { NSApp.appearance = appearance }
        if let screen = TestHooks.show {
            windows.show(screen, statusItem: statusItem)
        } else if !model.settings.welcomed {
            windows.show(.welcome)
        }
        watchIcon()
    }

    /// macOS takes a moment to place the icon, and may not place it at all. Without it there is no menu, so the
    /// app says so in a window of its own rather than run where nobody can find it.
    private func watchIcon() {
        Task { [weak self] in
            // Twice, because a busy Mac can take longer than the first look allows.
            for wait in [2, 4] {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, let model = self.model else { return }
                model.checkIcon()
                guard model.iconHiddenBySystem else { continue }
                let alone = self.windows?.openScreens.isEmpty ?? true
                if alone, TestHooks.show == nil { self.windows?.show(.settings(.general)) }
                return
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.checkIcon()
    }

    /// Clicking the app in Finder while it is already running opens the menu's Settings, the one window worth having.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // With another Mac's window open the Dock icon is that window's, even put away in the Dock.
        if windows?.bringViewersForward() == true { return false }
        if !hasVisibleWindows { windows?.show(model?.settings.welcomed == false ? .welcome : .settings(.general)) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !quitting else { return .terminateNow }
        quitting = true
        let stopServices = model.finish()
        Task.detached {
            await stopServices()
            // Through the run loop, not the main queue: a quit that began on the main queue (a signal does)
            // holds that queue until the app is gone.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }
}

/// The few ways a test or a script looks at the app, all through the environment it is started with.
/// None changes what a person sees.
enum TestHooks {
    private static let environment = ProcessInfo.processInfo.environment

    /// The copy of `axe` to use, whatever Settings says.
    static var axe: String? { environment["AXE_REMOTE_AXE"] }
    /// A separate set of preferences, so a test never touches a person's own.
    static var defaults: UserDefaults {
        environment["AXE_REMOTE_DEFAULTS"].flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }
    /// The app is being run by a test, with preferences of its own.
    static var isUnderTest: Bool { environment["AXE_REMOTE_DEFAULTS"] != nil }
    /// A file the app keeps current with what the menu says, as JSON.
    static var stateFile: URL? { environment["AXE_REMOTE_STATE_FILE"].map { URL(fileURLWithPath: $0) } }
    /// A screen to open as the app starts: menu, welcome:3, settings:devices, settings:signing, about, pair or bridge.
    static var show: Screen? { environment["AXE_REMOTE_SHOW"].flatMap(Screen.init(argument:)) }
    /// With `show`: a PNG of that screen, written once it has settled. "shown" is then printed.
    static var snapshot: URL? { environment["AXE_REMOTE_SNAPSHOT"].map { URL(fileURLWithPath: $0) } }
    /// Look for an update as the app starts, without waiting for the daily check.
    static var checksForUpdates: Bool { environment["AXE_REMOTE_CHECK_UPDATES"] != nil }
    /// A file of commands for the windows that show another Mac (`TestCommands`).
    static var commands: URL? { environment["AXE_REMOTE_COMMANDS"].map { URL(fileURLWithPath: $0) } }
    /// With `snapshot`: how long to let the screen settle first, in seconds.
    static var settle: Double { environment["AXE_REMOTE_SETTLE"].flatMap(Double.init) ?? 1 }
    /// The moment of its loop, in seconds, that a welcome picture holds at, so a picture of it is the same every time.
    static var pictureTime: Double? { environment["AXE_REMOTE_PICTURE_TIME"].flatMap(Double.init) }
    /// "dark" or "light", to look at the app in the appearance the Mac is not in.
    static var appearance: NSAppearance? {
        switch environment["AXE_REMOTE_APPEARANCE"] {
        case "dark": NSAppearance(named: .darkAqua)
        case "light": NSAppearance(named: .aqua)
        default: nil
        }
    }
}

enum MainMenu {
    /// The app has no menu bar of its own, but its windows still need Quit, Close and the editing keys.
    @MainActor static func make(model: AppModel) -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "About AXe", action: #selector(AppModel.showAbout), keyEquivalent: "").target = model
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(AppModel.showSettings), keyEquivalent: ",").target = model
        app.addItem(.separator())
        app.addItem(withTitle: "Quit AXe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "AXe", action: nil, keyEquivalent: "").submenu = app

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        return main
    }
}
