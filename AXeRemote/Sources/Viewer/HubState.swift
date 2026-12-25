import AppKit
import MirrorProtocol
import MirrorSession
import Observation
import SwiftUI

/// What one window on another Mac is showing: which simulator or app is picked in its sidebar,
/// whether the simulator has been popped out by itself, and what the person has opened and set.
/// The connection and everything the other Mac says are the session's (MirrorKit); this is only
/// the window's own state.
@MainActor @Observable
final class HubState {
    /// What is picked in the sidebar.
    enum Place: Hashable {
        case simulator(String)      // by its ID
        case app(String)            // by its bundle ID
    }

    enum SimulatorTab: String, CaseIterable, Identifiable {
        case info = "Info", connection = "Connection", builds = "Builds"
        var id: String { rawValue }
    }

    /// A row of an app's builds: a build, a group that opens to its builds, or the row that
    /// stands for a group's older builds.
    enum BuildRow: Hashable {
        case build(String)
        case group(String)
        case more(String)
    }

    var place: Place?
    /// Popped out: the window is the simulator alone, with the way back.
    private(set) var compact = false
    var showsInspector = true
    var tab = SimulatorTab.info
    /// How large the picture is drawn, as a share of the size that fits the room; nil fits it.
    var zoom: Double?
    /// Whether the Mac's keyboard types in the simulator while its picture has been clicked.
    var capturesKeyboard = true
    var search = ""
    /// The row picked in each app's builds, by the app's bundle ID.
    var picked: [String: BuildRow] = [:]
    /// The groups open in each app's builds; an app not here has the one that opens first open.
    /// What a person opened and closed is kept for the Mac, so the window comes back as it was left.
    var open: [String: Set<String>] = [:] {
        didSet { if open != oldValue, let kept { kept.defaults.set(open.mapValues { $0.sorted() }, forKey: kept.key) } }
    }
    @ObservationIgnored private var kept: (defaults: UserDefaults, key: String)?

    private static func openKey(_ mac: String) -> String { "hubOpenGroups." + mac }

    /// A Mac that is no longer paired leaves nothing behind.
    static func forget(mac: String, in defaults: UserDefaults) { defaults.removeObject(forKey: openKey(mac)) }

    /// `mac` is the paired Mac this window shows; without one nothing is kept.
    init(mac: String? = nil, defaults: UserDefaults = .standard) {
        guard let mac else { return }
        let key = Self.openKey(mac)
        if let saved = defaults.dictionary(forKey: key) as? [String: [String]] { open = saved.mapValues(Set.init) }
        kept = (defaults, key)
    }
    /// The groups whose older builds have been asked for: "bundle ID/group ID".
    var whole: Set<String> = []
    var creating = false
    var deleting: MirrorSimulator?

    @ObservationIgnored weak var window: NSWindow?
    /// Where the whole window was before the simulator was popped out of it.
    @ObservationIgnored private var fullFrame: NSRect?
    @ObservationIgnored var keepsInFront: () -> Bool = { false }
    /// The popped-out window's buttons, which sit in its title bar: Home, a menu of the rest, and the way back.
    @ObservationIgnored var compactControls: () -> AnyView = { AnyView(EmptyView()) }
    @ObservationIgnored private var strip: NSTitlebarAccessoryViewController?

    static let zoomSteps: [Double] = [0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 3]
    static let fullMinimum = NSSize(width: 900, height: 540)
    static let compactMinimum = NSSize(width: 380, height: 300)

    // MARK: Choosing

    /// Picks a row of the sidebar. A running simulator is shown at once, in place of the one on
    /// screen, which goes on running on its Mac; one that is shut down waits for Start.
    func pick(_ place: Place?, in session: StreamSession) {
        self.place = place
        guard case .simulator(let udid) = place, let simulator = session.list?.simulators.first(where: { $0.udid == udid }), simulator.booted else { return }
        show(simulator, in: session)
    }

    /// Opens a simulator, starting it first if it is shut down.
    func show(_ simulator: MirrorSimulator, in session: StreamSession) {
        place = .simulator(simulator.udid)
        let onScreen = !session.choosing && session.showing?.udid == simulator.udid
        guard session.state == .connected, !onScreen, session.progress?.udid != simulator.udid else { return }
        if !session.choosing, session.canLeaveByChoice { session.leave(shutDown: false) }
        session.open(simulator)
    }

    /// The simulator picked in the sidebar while it is not the one on screen and is not on its
    /// way there: one that is shut down, or one left running. The middle of the window then says
    /// so, with the button that opens it, over whatever the session still has.
    func waiting(in session: StreamSession) -> MirrorSimulator? {
        guard case .simulator(let udid) = place, session.state == .connected, session.progress == nil,
              let simulator = session.list?.simulators.first(where: { $0.udid == udid }) else { return nil }
        return !session.choosing && session.showing?.udid == udid ? nil : simulator
    }

    /// The sidebar lists every running simulator and this many of the others, most recently used
    /// first; the rest wait behind a row, so that the apps under them are not a long scroll away.
    static let listedShutDown = 4
    var showsEverySimulator = false
    /// The picked build's web page is shown as a code to scan.
    var showsCode = false

    /// The simulators the sidebar lists, and how many wait behind "Show more": the running ones and
    /// the few used last. A search lists all that match, and the one picked is always listed.
    func listed(_ simulators: [MirrorSimulator], searching: Bool) -> (listed: [MirrorSimulator], waiting: Int) {
        guard !searching, !showsEverySimulator else { return (simulators, 0) }
        // Of those shut down, the ones used last, in the list's own order.
        let recent = Set(simulators.filter { !$0.booted }
            .sorted { ($0.lastUsed ?? "") > ($1.lastUsed ?? "") }
            .prefix(Self.listedShutDown).map(\.udid))
        let listed = simulators.filter { $0.booted || recent.contains($0.udid) || place == .simulator($0.udid) }
        let waiting = simulators.count - listed.count
        // A row that hides one simulator is no shorter than the simulator.
        return waiting > 1 ? (listed, waiting) : (simulators, 0)
    }

    // MARK: Zoom

    func zoomIn() { zoom = Self.zoomSteps.first { $0 > (zoom ?? 1) + 0.001 } ?? Self.zoomSteps.last }
    func zoomOut() { zoom = Self.zoomSteps.last { $0 < (zoom ?? 1) - 0.001 } ?? Self.zoomSteps.first }

    // MARK: Popping the simulator out, and back

    /// Makes the window the simulator alone: the sidebar and the inspector go, and the window
    /// takes the picture's shape, about where the picture was.
    func popOut(video: CGSize) {
        guard !compact, let window, video.width > 0, video.height > 0 else { return }
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        fullFrame = window.frame
        compact = true
        zoom = nil
        window.contentMinSize = Self.compactMinimum
        // A window the width of a phone has no room for a toolbar: it gets a plain title bar, as
        // Simulator's windows have, with its few buttons at the end of it.
        window.toolbar?.isVisible = false
        let buttons = NSHostingView(rootView: compactControls())
        buttons.frame.size = buttons.fittingSize
        let strip = NSTitlebarAccessoryViewController()
        strip.view = buttons
        strip.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(strip)
        self.strip = strip
        window.level = keepsInFront() ? .floating : .normal
        fit(window, to: video, animate: true)
    }

    /// Puts the whole window back where it was.
    func popIn() {
        guard compact, let window else { return }
        compact = false
        window.level = .normal
        window.contentMinSize = Self.fullMinimum
        strip?.removeFromParent()
        strip = nil
        window.toolbar?.isVisible = true
        var frame = fullFrame ?? window.frame
        frame.size.width = max(frame.width, Self.fullMinimum.width)
        frame.size.height = max(frame.height, Self.fullMinimum.height)
        window.setFrame(frame, display: true, animate: true)
    }

    /// The popped-out window follows the picture's shape: a simulator turned on its side, or an
    /// iPhone Duo opened, gets a window that shape.
    func pictureChanged(to video: CGSize) {
        guard compact, let window, video.width > 0, video.height > 0, !window.styleMask.contains(.fullScreen) else { return }
        fit(window, to: video, animate: window.isVisible)
    }

    func keepInFront(_ on: Bool) {
        if compact { window?.level = on ? .floating : .normal }
    }

    private func fit(_ window: NSWindow, to video: CGSize, animate: Bool) {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let chrome = window.frame.height - window.contentLayoutRect.height
        let content = CompactFit.contentSize(video: video, longSide: max(window.contentLayoutRect.height, 560) - CompactFit.margin * 2,
                                             available: CGSize(width: visible.width, height: visible.height - chrome), minimum: Self.compactMinimum)
        // The window's top right corner stays where it is: that is where the way back is.
        var frame = NSRect(x: window.frame.maxX - content.width, y: window.frame.maxY - content.height - chrome, width: content.width, height: content.height + chrome)
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        frame.origin.y = max(frame.origin.y, visible.minY)
        window.setFrame(frame, display: true, animate: animate)
    }
}

/// The size of a window that is a simulator's picture and a margin round it.
enum CompactFit {
    static let margin: CGFloat = 20

    /// The content size at which a picture of this shape, `longSide` along its longer side, fills
    /// the window but for the margin: within the screen, and no smaller than the toolbar needs.
    static func contentSize(video: CGSize, longSide: CGFloat, available: CGSize, minimum: CGSize) -> CGSize {
        let long = min(max(longSide, 420), 900)
        var picture = video.width > video.height ? CGSize(width: long, height: long * video.height / video.width)
                                                 : CGSize(width: long * video.width / video.height, height: long)
        let room = CGSize(width: available.width - margin * 2 - 20, height: available.height - margin * 2 - 20)
        let scale = min(1, room.width / picture.width, room.height / picture.height)
        picture = CGSize(width: (picture.width * scale).rounded(), height: (picture.height * scale).rounded())
        return CGSize(width: max(minimum.width, picture.width + margin * 2), height: max(minimum.height, picture.height + margin * 2))
    }
}
