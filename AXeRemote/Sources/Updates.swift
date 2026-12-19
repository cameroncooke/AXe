import AppKit
import Observation
import Sparkle

/// Software updates, through Sparkle. A release build carries a feed address and a public key;
/// a development build carries neither, and updates are simply off.
@MainActor @Observable
final class Updates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    /// A new version found in the background and not yet looked at: the menu offers it.
    private(set) var waiting: String?
    private(set) var lastCheck: Date?
    /// An update is being installed: the services must stop, and start again afterwards.
    @ObservationIgnored private(set) var isInstalling = false
    @ObservationIgnored private var sparkle: SPUStandardUpdaterController?

    let isAvailable: Bool

    override init() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        isAvailable = !feed.isEmpty && !key.isEmpty
        super.init()
    }

    func start() {
        guard isAvailable, sparkle == nil else { return }
        // Sparkle keeps its own settings with the app's, whatever preferences a test asked for, so a run
        // under test leaves the updater idle unless the test is of updating.
        let runs = !TestHooks.isUnderTest || TestHooks.checksForUpdates
        let sparkle = SPUStandardUpdaterController(startingUpdater: runs, updaterDelegate: self, userDriverDelegate: self)
        self.sparkle = sparkle
        lastCheck = sparkle.updater.lastUpdateCheckDate
        if TestHooks.checksForUpdates { sparkle.updater.checkForUpdatesInBackground() }
    }

    func check() {
        waiting = nil
        NSApp.activate(ignoringOtherApps: true)
        sparkle?.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        get { sparkle?.updater.automaticallyChecksForUpdates ?? false }
        set { sparkle?.updater.automaticallyChecksForUpdates = newValue }
    }

    var installsAutomatically: Bool {
        get { sparkle?.updater.automaticallyDownloadsUpdates ?? false }
        set { sparkle?.updater.automaticallyDownloadsUpdates = newValue }
    }

    /// The welcome window's one choice: keep it up to date, or leave it to the person.
    func keepUpToDate(_ on: Bool) {
        checksAutomatically = on
        installsAutomatically = on
    }

    // MARK: SPUUpdaterDelegate

    // The welcome window asks, once, in its own words. Sparkle's question on the second launch would ask again.
    nonisolated func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        MainActor.assumeIsolated { isInstalling = true }
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { isInstalling = true }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        MainActor.assumeIsolated { lastCheck = updater.lastUpdateCheckDate }
    }

    // MARK: SPUStandardUserDriverDelegate

    // An app with no Dock icon must not put a window in front of whatever the person is doing.
    // A version found in the background waits in the menu until they open it.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString
        MainActor.assumeIsolated {
            if !handleShowingUpdate { waiting = version }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { waiting = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { waiting = nil }
    }
}
