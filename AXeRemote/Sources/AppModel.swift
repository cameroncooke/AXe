import AppKit
import MirrorCore
import Observation
import PairingFeature
import RemoteCore
import ServiceManagement
import UserNotifications

/// Which copy of `axe` the app runs.
enum AxeLocator {
    /// The one inside the app, which is the one a release is tested with.
    static var bundled: URL? {
        guard let url = Bundle.main.resourceURL?.appending(path: "axe/axe"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static func resolve(custom: String?) -> URL {
        if let forced = TestHooks.axe { return URL(fileURLWithPath: forced) }
        if let custom, !custom.isEmpty { return URL(fileURLWithPath: custom) }
        if let bundled { return bundled }
        // A development build has no axe inside it: use one already on this Mac.
        let installed = ["/opt/homebrew/bin/axe", "/usr/local/bin/axe"].first { FileManager.default.isExecutableFile(atPath: $0) }
        return URL(fileURLWithPath: installed ?? Bundle.main.resourceURL?.appending(path: "axe/axe").path ?? "/usr/local/bin/axe")
    }
}

/// Everything the windows share: the controller, the settings and the Mac features around them.
@MainActor @Observable
final class AppModel: NSObject {
    let settings: RemoteSettings
    let controller: RemoteController
    /// The key a cloud agent signs builds with, which `axe` keeps (Settings, Signing).
    let signing: SigningController
    let updates: Updates
    /// The other Macs this one is paired with, to open their simulators here. It is the model the
    /// iPhone app uses (MirrorKit).
    let viewer: MirrorModel
    /// The key in Settings, Signing, as the viewer hands it to another Mac that asks for it.
    @ObservationIgnored private let viewerKeys: ViewerSigningKeys
    /// The Macs on this network that Connect to Another Mac lists, while it is open (MirrorKit).
    let nearby = NearbyMacs()
    private(set) var axe: URL
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    /// What went wrong, or where a file went, for the Settings row that caused it.
    var loginNotice: String?
    var commandNotice: String?
    /// macOS is keeping the icon out of the menu bar, so the menu cannot be reached until the person allows it.
    private(set) var iconHiddenBySystem = false
    /// The device on this network that asked for the pairing code now on screen, if one did.
    var asking: PairRequest?
    /// The pairing code on screen, if one is: only the state file a test reads carries it.
    @ObservationIgnored var pairCode: String?

    @ObservationIgnored weak var windows: Windows?
    @ObservationIgnored weak var statusItem: StatusItemController?
    @ObservationIgnored private var stateWriter: Task<Void, Never>?
    @ObservationIgnored private var commands: TestCommands?

    override init() {
        settings = RemoteSettings(store: TestHooks.defaults)
        let located = AxeLocator.resolve(custom: settings.axePath)
        axe = located
        let controller = RemoteController(client: ProcessAxeClient(executable: located), settings: settings)
        self.controller = controller
        signing = SigningController { controller.axe }
        updates = Updates()
        let keys = ViewerSigningKeys(axe: located)
        viewerKeys = keys
        ViewerPlatform.install(home: Self.home, signingKeys: keys)
        viewer = MirrorModel()
        super.init()
        // The viewer goes by the key Settings shows: one made, replaced or revoked there is what
        // the Macs this one connects to are sent, or have taken back.
        signing.onChange = { [weak self] status in
            keys.kept = status?.kept.map { SigningKeySummary(keyID: $0.keyID, issuerID: $0.issuerID, added: $0.added ?? .distantPast) }
            self?.viewer.signingKeyChanged()
        }
        // Another Mac asks for the key in its window. With the app behind others, say so.
        MirrorPlatform.current.notify = { [weak self] title, text in
            guard !NSApp.isActive else { return }
            self?.notify(title, text)
        }
        controller.onAttention = { [weak self] title, body in self?.notify(title, body) }
        controller.onNeedsSetup = { [weak self] in self?.windows?.show(.bridge) }
        controller.onPairRequest = { [weak self] request in self?.windows?.showPairing(for: request) }
    }

    func start() {
        controller.launch(connectivity: Connectivity.updates())
        updates.start()
        Task { await viewer.loadSettings() }
        Task { await signing.refresh() }
        if let file = TestHooks.commands {
            let commands = TestCommands(file: file, model: self)
            self.commands = commands
            Task { await commands.run() }
        }
        if let file = TestHooks.stateFile { stateWriter = Task { [weak self] in await self?.keepStateFile(file) } }
    }

    /// Looks again at whether macOS shows the icon: asked a moment after launch, and each time the app comes forward.
    func checkIcon() {
        let hidden = statusItem?.isHiddenBySystem ?? false
        if hidden != iconHiddenBySystem { iconHiddenBySystem = hidden }
    }

    /// Terminal, where `xcode-select` is run. The app changes nothing itself.
    func openTerminal() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    /// The Menu Bar pane of System Settings, where the switch for this app is.
    func openMenuBarSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Quit: stop the services, or leave them, as Settings says. An update always stops them, since it
    /// replaces the `axe` they run from, and notes which to start again.
    ///
    /// What can be done at once is done here. What takes time is returned, and needs no main thread:
    /// while macOS waits for the app to finish quitting, the main queue may not be running at all.
    func finish() -> @Sendable () async -> Void {
        stateWriter?.cancel()
        let updating = updates.isInstalling
        let running = controller.halt()
        if updating { settings.resume = running.map(\.rawValue) }
        guard settings.stopOnQuit || updating else { return {} }
        let client = controller.axe
        return { await RemoteController.stop(running, with: client) }
    }

    // MARK: Which axe

    var usesOwnAxe: Bool { settings.axePath == nil }
    var hasOwnAxe: Bool { AxeLocator.bundled != nil }

    func useAxe(at path: String?) {
        settings.axePath = path
        axe = AxeLocator.resolve(custom: path)
        viewerKeys.axe = axe
        controller.use(ProcessAxeClient(executable: axe))
    }

    /// Where `axe` keeps its records, for Show Logs.
    var home: URL { Self.home }
    static var home: URL {
        if let override = ProcessInfo.processInfo.environment["AXE_REMOTE_HOME"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "AXe")
    }

    func showLog(_ kind: ServiceKind) {
        let log = home.appending(path: "remote-services/\(kind.rawValue).log")
        if FileManager.default.fileExists(atPath: log.path) { NSWorkspace.shared.open(log) } else { showLogs() }
    }

    func showLogs() {
        let folder = home.appending(path: "remote-services")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// Puts `axe` on the path, as a link to the copy in use, so Terminal and agents use the same one.
    func installCommand() {
        let manager = FileManager.default
        let folders = ["/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
        for folder in folders {
            let link = folder + "/axe"
            if let existing = try? manager.destinationOfSymbolicLink(atPath: link) {
                if existing == axe.path {
                    commandNotice = "axe is already at \(abbreviated(link))."
                    return
                }
                guard existing.contains("/AXe.app/") else {
                    commandNotice = "There is already another axe at \(abbreviated(link)). It was left alone."
                    return
                }
                try? manager.removeItem(atPath: link)
            } else if manager.fileExists(atPath: link) {
                commandNotice = "There is already another axe at \(abbreviated(link)). It was left alone."
                return
            }
            if folder.hasPrefix(NSHomeDirectory()) { try? manager.createDirectory(atPath: folder, withIntermediateDirectories: true) }
            guard manager.isWritableFile(atPath: folder), (try? manager.createSymbolicLink(atPath: link, withDestinationPath: axe.path)) != nil else { continue }
            let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains(Substring(folder)) || folder == "/usr/local/bin"
            commandNotice = "axe is now at \(abbreviated(link))." + (onPath ? "" : " Add \(abbreviated(folder)) to your PATH to use it.")
            return
        }
        commandNotice = "axe could not be added to /usr/local/bin or ~/.local/bin."
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: The Mac around it

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginNotice = nil
        } catch {
            loginNotice = on ? "macOS would not add AXe to your login items. Move it to Applications and try again."
                             : "macOS would not remove AXe from your login items."
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func allowNotifications() {
        guard settings.notifies, TestHooks.stateFile == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    private func notify(_ title: String, _ body: String) {
        guard settings.notifies, TestHooks.stateFile == nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Menu commands

    @objc func showSettings() { windows?.show(.settings(.general)) }
    @objc func showAbout() { windows?.show(.about) }

    // MARK: For tests

    /// Writes what the menu says whenever it changes, so a test can read the app without looking at the screen.
    private func keepStateFile(_ file: URL) async {
        var last = Data()
        while !Task.isCancelled {
            let shown = controller.presentation()
            func row(_ row: ServiceRow) -> [String: Any] {
                ["status": row.status, "detail": row.detail, "on": row.isOn, "inUse": row.inUse]
            }
            let state: [String: Any] = [
                "summary": shown.summary, "icon": "\(shown.icon)", "server": row(shown.server), "bridge": row(shown.bridge),
                "activity": controller.activity.items.map(\.text), "axe": controller.axeVersion ?? "",
                "paired": controller.devices?.map(\.name) ?? [], "welcomed": settings.welcomed,
                "windows": windows?.openScreens ?? [], "pairCode": pairCode ?? "", "asking": asking?.name ?? "",
                "viewer": commands?.state ?? ["hosts": viewer.hosts.map(\.name)],
                "iconVisible": statusItem?.isVisible ?? false, "iconHiddenBySystem": iconHiddenBySystem, "version": AppVersion.text,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]), data != last {
                last = data
                try? data.write(to: file, options: .atomic)
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}
