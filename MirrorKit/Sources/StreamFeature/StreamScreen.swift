import AVFoundation
import BuildsFeature
import HubFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SimulatorsFeature
import SwiftUI

/// The live simulator: the picture, with the app's own controls beside it, above and below it, or
/// in one bar on top, whichever leaves the picture biggest (see `MirrorViewerLayout`). The controls
/// never cover the picture, so every touch on the picture is a touch on the simulator.
///
/// On an iPhone Duo folded part way, the fold decides instead. Stood on a table like a laptop, the
/// picture has the upright half and the half lying flat has the controls and a trackpad; folded like
/// a book, the picture has one page and the controls the other.
///
/// An iPhone Duo simulator is shown flat, as any simulator is. Fold turns the live picture into a
/// 3D Duo to fold (`DuoFoldView`), and it turns back into the flat picture when the folding is done.
public struct StreamScreen: View {
    /// Who draws the controls round the picture and the Mac's lists.
    public enum Chrome: Sendable {
        /// This screen: its bars, its menu of the Mac and its sheets, as on an iPhone.
        case own
        /// The platform: a Mac window has a toolbar, a sidebar and an inspector for them. The
        /// screen is then the picture alone, with what is said over it and in place of it.
        case platform
    }

    public let destination: StreamDestination
    public let model: MirrorModel
    public var chrome = Chrome.own
    public var onPairAgain: () -> Void = {}
    /// What the platform adds to the Mac's menu beside Simulators and Apps (`HubDoor`). It is
    /// offered while the Mac cannot be reached too: it may not need the Mac's host at all.
    public var extra: HubDoor?
    /// Further sections of the Mac's menu, under that one (`MacHub.more`).
    public var more: [HubDoor] = []
    @State private var showsExtra = false
    /// Leaves the screen, where the platform has its own way: a Mac closes the window. Where
    /// there is none the screen dismisses itself.
    public var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismissal
    private func dismiss() {
        if let onClose { onClose() } else { dismissal() }
    }
    @Environment(\.scenePhase) private var scenePhase
    /// The window's own light or dark, which a platform's notices are drawn in: they stand in its
    /// window, where this screen's own are on the black it draws behind the picture.
    @Environment(\.colorScheme) private var windowScheme
    private var inWindow: Bool { chrome == .platform }
    @State private var session: StreamSession
    @State private var showsInfo = false
    @State private var infoTimer: Task<Void, Never>?
    @State private var copiedID: String?
    @State private var copiedTimer: Task<Void, Never>?
    /// True while the app asks what to do with the simulator being left: Close goes back to the
    /// Mac's list of simulators, and the list's own Close leaves the Mac.
    @State private var leaving = false
    /// The Mac's builds to install, as a sheet over the picture: for a Mac with no menu to go to.
    @State private var showsBuilds = false
    /// What there is to know about the simulator on screen, as a sheet over the picture (`SimulatorInfoSheet`).
    @State private var showsDetails = false
    /// Where the person is in the Mac's menu (`MacHub`). Kept here so that leaving a simulator
    /// comes back to the screen it was opened from.
    @State private var hubPath: [HubPlace] = []
    /// On a wide screen: the platform's section is the one open beside the Mac's menu.
    @State private var extraChosen = false
    /// Whether the menu lists the Mac's apps under their heading (`MacHub`).
    @AppStorage(MacHub.appsOpenKey) private var appsOpen = false

    public var body: some View {
        let live = session.state == .connected && !session.choosing
        GeometryReader { proxy in
            // A simulator on screen is split at the fold. The list of simulators and the notices
            // shown while there is no connection keep the whole screen: they are read, not touched.
            let fold = live ? Self.fold(in: proxy) : nil
            // The list of simulators has no picture to make room for, and the bar above it says
            // whose simulators they are.
            let bare = chrome == .platform
            let placement = fold == nil && !session.choosing ? MirrorViewerLayout.placement(pane: proxy.size, video: session.videoSize) : .bars
            let side = placement == .side && !bare
            // One layout value, so the picture keeps its place in the view tree when the controls move.
            // At a fold the gap between the two is the fold itself, so nothing lies across it.
            let layout = fold.map { $0.sideBySide ? AnyLayout(HStackLayout(spacing: $0.gap)) : AnyLayout(VStackLayout(spacing: $0.gap)) }
                ?? (side ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0)))
            layout {
                // The Mac's menu and the screens behind it bring their own bar, with the way out.
                if fold == nil, !side, !bare, !session.showsHub, !holdsExtra { topBar(withKeys: placement == .singleBar, width: proxy.size.width) }
                ZStack {
                    // A platform that draws the controls draws what is behind the picture too.
                    bare ? Color.clear : Color.black
                    MirrorPlatformViews.current.surface(session)
                        .opacity(session.hasPicture ? 1 : 0)
                    // With no picture, what is said is centred on the screen, not on the room
                    // the bar at the side leaves.
                    overlay
                        .offset(x: side && !session.hasPicture ? MirrorViewerLayout.sideBar / 2 : 0)
                        .environment(\.colorScheme, inWindow ? windowScheme : .dark)
                    if side, showsInfo, session.hasPicture, !session.folding { infoCard }
                    if side, session.hasPicture, session.stats.framesPerSecond > 0, !session.folding { frameRate }
                    if let copiedID { copiedNotice(copiedID) }
                    if session.folding { foldHint }
                    statusNotice
                    // A build published for this device: one line at the foot of the picture or the menu.
                    // Not over the menu's own list of apps or the screens behind it, which have the build in them already.
                    if let build = session.announcedBuild, session.state == .connected, !session.folding, !showsBuilds,
                       !(session.choosing && (hubPath.isEmpty ? appsOpen : !hubPath.contains(.simulators))) {
                        VStack {
                            Spacer(minLength: 0)
                            BuildNotice(build: build, session: session, showAll: showBuilds)
                                .padding(.bottom, 10)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                // The picture's side of the fold, exactly; nil leaves it the room the bars do not take.
                .frame(width: fold.flatMap { $0.sideBySide ? $0.first : nil }, height: fold.flatMap { $0.sideBySide ? nil : $0.first })
                if bare {} else if let fold { deck(trackpad: fold.trackpad) } else if side { sideBar } else if placement == .bars { bottomBar }
            }
            // The shape the picture has room for: one side of the fold, or the whole screen.
            .onChange(of: FitKey(roomIsWide: fold.map { $0.sideBySide ? $0.first > proxy.size.height : proxy.size.width > $0.first } ?? (proxy.size.width > proxy.size.height),
                                 pictureIsWide: session.videoSize.width > session.videoSize.height,
                                 simulator: session.showing?.udid ?? "", picture: session.hasPicture), initial: true) { _, key in
                session.roomIsWide = key.roomIsWide
                guard key.picture, !session.folding else { return }
                session.fit(roomIsWide: key.roomIsWide)
            }
        }
        .background((chrome == .own ? Color.black : Color.clear).ignoresSafeArea())
        .modifier(DarkScreen(wholeScreen: chrome == .own))
        .onAppear {
            MirrorPlatform.current.keepScreenAwake(true)
            session.onHostHello = { [model, id = destination.target.hostID] hello, vpnHostID in
                model.heard(hello, vpnHostID: vpnHostID, from: id)
            }
            // The Mac says which signing key it has; whoever keeps the key says what to send it.
            session.onSigningState = { [model, id = destination.target.hostID] state in
                model.heardSigning(state, from: id)
            }
            // The Developer VPN's identity goes with the connection, so the Mac learns it without
            // pairing again. The demo is told nothing. Started here and not a moment later: the
            // picture's surface says how big it is as it is laid out, once, and the session must
            // be there to hear it.
            session.start(destination: destination, identity: model.identity, ownRelays: model.relays,
                          vpnDeviceID: destination.isDemo ? nil : model.vpnDeviceID)
        }
        .sheet(isPresented: $showsExtra) {
            if let extra {
                NavigationStack {
                    extra.content()
                        .navigationTitle(extra.title)
                        .inlineTitle()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsExtra = false } } }
                }
            }
        }
        // The Mac has been reached and has said what it has: if it never said what it runs, it is
        // an older AXe, and not merely one that has not been asked.
        .onChange(of: session.choosing || session.showing != nil, initial: true) { _, reached in
            if reached, !destination.isDemo { model.reached(destination.target.hostID) }
        }
        .onDisappear {
            MirrorPlatform.current.keepScreenAwake(false)
            session.stop()
            model.bridge[destination.target.hostID] = nil
            model.leftSigning(destination.target.hostID)
        }
        // A key added or removed, or this Mac's switch: the Mac is asked what it has, and its
        // answer decides what it is sent.
        .onChange(of: model.signingRevision) { session.askSigning() }
        // Where the Developer VPN's screen reads it, which has the Mac and not this session.
        .onChange(of: session.bridge) { _, bridge in
            model.bridge[destination.target.hostID] = bridge
        }
        .onChange(of: session.hasPicture) { _, live in
            if live { flashInfo() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.client?.enteredBackground() }
            if phase == .active {
                session.client?.enteredForeground()
                session.checkLocalInstall()     // back from Settings, perhaps with the certificate trusted
            }
        }
        .sheet(isPresented: $showsBuilds) { BuildsSheet(session: session, macName: destination.title) }
        .sheet(isPresented: $showsDetails) { SimulatorInfoSheet(session: session, macName: destination.title) }
        // The sheet is about the simulator on screen: it goes when that does.
        .onChange(of: live) { _, live in
            if !live { showsDetails = false }
        }
        .animation(.easeOut(duration: 0.25), value: session.announcedBuild?.id)
        // Leaving a simulator is a choice: it can go on running on the Mac, or be shut down.
        .confirmationDialog("Leave \(session.showing?.name ?? "the simulator")?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave it running") { session.leave(shutDown: false) }
            Button("Shut it down") { session.leave(shutDown: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Left running, it stays booted on \(destination.title) and keeps its ID. Shut down, it stops; nothing in it is lost.")
        }
    }

    /// Shows the Mac's builds: on its menu when that is on screen, and over the picture otherwise.
    /// An Install tapped before this device is set up for it opens the setup.
    private func showBuilds() {
        if session.choosing {
            appsOpen = true
            hubPath = session.pendingInstall != nil ? [.setup] : []
        } else {
            showsBuilds = true
        }
    }

    /// Where the fold of a partly folded iPhone Duo crosses this screen: how much room there is
    /// before it, how wide the fold itself is, and whether the two parts are side by side (folded
    /// like a book) or one above the other (folded like a laptop).
    private struct Fold: Equatable {
        var first: CGFloat
        var gap: CGFloat
        var sideBySide: Bool
        /// Only a Duo stood on a table has the trackpad: its controls lie flat under the hands.
        var trackpad: Bool
    }

    /// The fold, read from the system's reserved regions, which is where Apple says a layout
    /// should take it from: the regions arrive with the layout pass, hinge angles do not. There is
    /// none when the device is flat, on a device that does not fold, and before iOS 27.1.
    private static func fold(in proxy: GeometryProxy) -> Fold? {
        guard #available(iOS 27.1, macOS 27.1, *), let division = proxy.reservedRegions(kind: .division).first else { return nil }
        let frame = division.frame
        let sideBySide = frame.height > frame.width
        let first = sideBySide ? frame.minX : frame.minY
        let rest = sideBySide ? proxy.size.width - frame.maxX : proxy.size.height - frame.maxY
        // A fold at the very edge of this view leaves nothing to put on one side of it.
        guard first >= 120, rest >= 120 else { return nil }
        return Fold(first: first, gap: sideBySide ? frame.width : frame.height, sideBySide: sideBySide, trackpad: !sideBySide)
    }

    // MARK: The control deck (partly folded iPhone Duo)

    /// Everything the bars hold, with room to spare: which simulator this is, how the stream is
    /// doing, the simulator's buttons at a size for a thumb, and the ways out. It has a whole half
    /// of the screen, so nothing in it is an icon alone.
    private func deck(trackpad withTrackpad: Bool) -> some View {
        GeometryReader { area in
            // On a table the deck is wide: the controls take the left of it and the trackpad the
            // rest. As a page of an open or book-folded Duo it is the controls alone.
            let wide = area.size.width > area.size.height * 1.15
            let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                deckControls(fills: wide || !withTrackpad)
                    .frame(width: wide && withTrackpad ? min(340, area.size.width * 0.46) : nil)
                if withTrackpad { trackpad }
            }
            .padding(16)
        }
        .foregroundStyle(.white)
        // A container: the controls in it keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stream.deck")
    }

    /// True on a Mac that shows one simulator and no menu (`axe remote mirror --udid`) and has builds on
    /// offer. The Mac's menu is where its apps are, and such a Mac has none: the only way to its
    /// builds was the passing note that one was ready, and once that had gone there was no way.
    private var offersAppsHere: Bool {
        !destination.isDemo && session.state == .connected && !session.builds.isEmpty && session.showing?.canChoose == false
    }

    /// Likewise what the platform adds to the Mac's menu: such a Mac has no menu to hold it.
    private var offersDoorHere: Bool {
        !destination.isDemo && session.state == .connected && session.showing?.canChoose == false
    }

    /// True while there is a simulator on screen to say something about. A demo's visitor is told
    /// nothing of the Mac's simulators.
    private var offersDetails: Bool {
        !destination.isDemo && session.state == .connected && !session.choosing && session.showing != nil
    }

    /// How many round buttons the bars hold for the simulator on screen: see `simulatorButtons`.
    private var simulatorButtonCount: Int {
        guard let showing = session.showing, !session.choosing, session.state == .connected else { return 0 }
        return [offersAppsHere, !showing.udid.isEmpty, showing.canRotate, showing.hasHinge, offersDetails].filter { $0 }.count
    }

    /// Which simulator this is, how the stream is doing, the simulator's buttons and the ways out.
    private func deckControls(fills: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                // The Mac names the simulator, not its kind; a picture as squat as an iPad's says which.
                Image(systemName: min(session.videoSize.width, session.videoSize.height) > 0.62 * max(session.videoSize.width, session.videoSize.height) ? "ipad" : "iphone")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    if let screen = session.screenLine, session.state == .connected {
                        hingeLine(screen).font(.footnote)
                    } else {
                        Text(session.stats.route.isEmpty ? statusLine : "\(statusLine) · \(session.stats.route)")
                            .font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            deckStats
            deckButtons
            if fills { Spacer(minLength: 0) }
            HStack(spacing: 10) {
                if let showing = session.showing, !showing.udid.isEmpty {
                    deckKey("Copy ID", systemImage: "doc.on.doc", small: true, action: copyID)
                        .accessibilityIdentifier("stream.copyID")
                }
                if offersDetails {
                    deckKey("Info", systemImage: "info.circle", small: true) { showsDetails = true }
                        .accessibilityIdentifier("stream.details")
                }
                if session.showing?.canRotate == true {
                    rotateMenu {
                        VStack(spacing: 4) {
                            Image(systemName: "rotate.left").font(.body)
                            Text("Rotate").font(Font.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                }
                if session.showing?.hasHinge == true {
                    foldButton {
                        VStack(spacing: 4) {
                            Image(systemName: session.folding ? "checkmark" : "book.pages").font(.body)
                            Text(session.folding ? "Done" : "Fold").font(Font.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(session.folding ? Color.accentColor : Color.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                }
                if offersAppsHere {
                    deckKey("Apps", systemImage: "shippingbox.fill", small: true) { showsBuilds = true }
                        .accessibilityIdentifier("stream.apps")
                }
                if let extra, offersDoorHere {
                    deckKey(extra.title, systemImage: extra.icon, small: true) { showsExtra = true }
                        .accessibilityIdentifier("stream.door")
                }
                deckKey("Close", systemImage: "xmark", small: true) { close() }
                .accessibilityIdentifier("stream.close")
            }
        }
    }

    /// A trackpad for the simulator: it moves a pointer this app draws over the picture, and
    /// clicks, drags and scrolls with it (see `SimulatorPointer`).
    private var trackpad: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.07))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            MirrorPlatformViews.current.trackpad?(session.pointer)
            VStack(spacing: 2) {
                Label("Trackpad", systemImage: "hand.point.up.left").font(.footnote.weight(.semibold))
                Text("Tap to click · rest a finger to drag · two fingers to scroll")
                    .font(.caption2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.4))
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 120)
        .onDisappear { session.pointer.hide() }
        .accessibilityIdentifier("stream.trackpad")
    }

    /// The simulator's own buttons. A demo has none: its visitor is kept inside one app.
    @ViewBuilder
    private var deckButtons: some View {
        if destination.isDemo {
            Text("Demo simulator. Touch the picture to use it.")
                .font(.footnote).foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if showsKeys {
            HStack(spacing: 10) {
                deckKey("Home", systemImage: "house.fill") { session.client?.pressButton(2) }
                deckKey("Switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                deckKey("Lock", systemImage: "lock.fill") { session.client?.pressButton(3) }
            }
        }
    }

    private var deckStats: some View {
        HStack(spacing: 10) {
            deckStat(session.stats.framesPerSecond > 0 ? "\(session.stats.framesPerSecond)" : "–", "fps")
            deckStat(String(format: "%.1f", session.stats.megabits), "Mbps")
            deckStat(session.stats.roundTripMs > 0 ? "\(session.stats.roundTripMs)" : "–", "ms")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(session.stats.framesPerSecond) frames a second, \(String(format: "%.1f", session.stats.megabits)) megabits a second, \(session.stats.roundTripMs) milliseconds round trip")
    }

    private func deckStat(_ number: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(number).font(.title3.weight(.bold).monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// A key of the deck: the simulator's own buttons at full size, the ways out a size smaller
    /// and quieter, so the eye goes to the simulator's first.
    private func deckKey(_ title: String, systemImage: String, small: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: small ? 4 : 6) {
                Image(systemName: systemImage).font(small ? .body : .title2)
                Text(title).font((small ? Font.caption2 : Font.caption).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            // One height for a row of keys, whatever shape each one's symbol is.
            .frame(maxWidth: .infinity, minHeight: small ? 50 : 72)
            .background(.white.opacity(small ? 0.08 : 0.14), in: RoundedRectangle(cornerRadius: small ? 13 : 16, style: .continuous))
        }
        .accessibilityLabel(title == "Switcher" ? "App switcher" : title)
    }

    /// What decides whether the simulator should be turned to fit the room for its picture.
    private struct FitKey: Equatable {
        var roomIsWide: Bool
        var pictureIsWide: Bool
        var simulator: String
        var picture: Bool
    }

    /// Turns the simulator. A tap gives a quarter turn to the left, as Simulator.app's Rotate Left;
    /// a press and hold offers both directions and, for an iPad, turning it to fit the screen by
    /// itself.
    @ViewBuilder
    private func rotateMenu<Face: View>(@ViewBuilder label: () -> Face) -> some View {
        Menu {
            Button("Rotate Left", systemImage: "rotate.left") { session.rotate(MirrorRotationRequest.left) }
            Button("Rotate Right", systemImage: "rotate.right") { session.rotate(MirrorRotationRequest.right) }
            if !MirrorPlatform.current.roomFollowsPicture, session.showing?.isIPad == true || session.showing?.hasHinge == true {
                Divider()
                Toggle(isOn: Binding(get: { session.fitsToScreen }, set: { session.fitsToScreen = $0 })) {
                    Label("Fit to Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
        } label: {
            label()
        } primaryAction: {
            session.rotate(MirrorRotationRequest.left)
        }
        .accessibilityLabel("Rotate")
        .accessibilityHint("Turns the simulator a quarter turn left. Touch and hold for more.")
        .accessibilityIdentifier("stream.rotate")
    }

    /// Fold turns the picture of an iPhone Duo simulator into a 3D Duo to fold; Done turns it back.
    private func foldButton<Face: View>(@ViewBuilder label: () -> Face) -> some View {
        Button { session.folding ? session.endFolding() : session.beginFolding() } label: { label() }
            .accessibilityLabel(session.folding ? "Done folding" : "Fold")
            .accessibilityValue(session.screenLine ?? "")
            .accessibilityHint(session.folding ? "Goes back to using the simulator." : "Shows the simulator as a Duo you fold by dragging its halves.")
            .accessibilityIdentifier("stream.fold")
    }

    /// How an iPhone Duo simulator is folded, in words.
    private func hingeLine(_ text: String) -> some View {
        Text(text).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            .accessibilityIdentifier("stream.screen")
    }

    /// The one notice over the picture, the most important there is, or none:
    ///  1. the simulator is not answering: a card in the middle, as touches would not work anyway,
    ///     saying whether the Mac is busy, which may be why, with Restart;
    ///  2. a fold that did not finish, then a busy Mac: one line at the top that takes no touches.
    /// The connection's own states (connecting, reconnecting, unreachable) cover the whole picture
    /// instead (`overlay`), and then this shows nothing.
    @ViewBuilder
    private var statusNotice: some View {
        if session.state == .connected, session.hasPicture {
            if let health = session.health, !health.responding {
                notAnswering(health)
            } else if let problem = session.foldProblem {
                noticeLine(problem, systemImage: "exclamationmark.triangle.fill", identifier: "stream.foldProblem")
            } else if session.hostLoad?.busy == true, chrome == .own {
                // A window with its own bars says this beside the picture, not over it.
                noticeLine("Your Mac is very busy, so the simulator may lag.", systemImage: "gauge.with.dots.needle.100percent", identifier: "stream.macBusy")
            }
        }
    }

    private func noticeLine(_ text: String, systemImage: String, identifier: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.black.opacity(0.78), in: Capsule())
            .padding(12)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier(identifier)
    }

    /// The simulator has stopped answering the Mac. On a busy Mac that may only be the load, so the
    /// card says so and offers Restart after a minute; on a quiet Mac Restart is offered at once.
    private func notAnswering(_ health: MirrorSimulatorHealth) -> some View {
        let busy = session.hostLoad?.busy == true
        return TimelineView(.periodic(from: .now, by: 5)) { context in
            let waited = session.unansweredSince.map { context.date.timeIntervalSince($0) } ?? 0
            let offersRestart = session.canLeaveByChoice && (!busy || waited >= StreamSession.restartAfterOnBusyMac)
            VStack(spacing: 10) {
                Image(systemName: busy ? "gauge.with.dots.needle.100percent" : "exclamationmark.octagon.fill")
                    .font(.title2)
                    .foregroundStyle(busy ? Color.yellow : Color.orange)
                Text(busy ? "\(title) is slow to answer" : "\(title) is not responding")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Group {
                    if busy, let load = session.hostLoad {
                        Text("Your Mac is very busy (load \(String(format: "%.1f", load.load)) per core), which may be why. It may catch up by itself.")
                    } else {
                        Text(health.reason ?? "The Mac cannot reach it.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                if offersRestart {
                    Button {
                        session.restartShowing()
                    } label: {
                        Label("Restart Simulator", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(busy ? .gray : .orange)
                    .accessibilityIdentifier("stream.restart")
                    Text("Restarting closes the apps running in it; nothing saved in it is lost.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                    // It was restarted from here and has stopped answering again: the Mac's
                    // simulator service is the next thing to restart.
                    if let showing = session.showing, session.restartedHere.contains(showing.udid) {
                        Button {
                            session.askToRestartServiceForShowing()
                        } label: {
                            Label("Restart Simulator Service…", systemImage: "exclamationmark.arrow.circlepath").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .accessibilityIdentifier("stream.restartService")
                        Text("Restarting it did not help. This restarts every simulator’s service on your Mac.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                    }
                } else if !session.canLeaveByChoice {
                    Text("Restart it on the Mac, or start the host without --udid to restart it from here.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: 360)
            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stream.notResponding")
        .confirmsServiceRestart(session)
    }

    /// Under the 3D Duo while it is being folded: the three postures as buttons, and how to fold it
    /// by hand. The buttons are the plain way; dragging and pinching are the direct way.
    private var foldHint: some View {
        VStack(spacing: 10) {
            // Words and pictures where there is room for them, pictures alone where there is not.
            ViewThatFits(in: .horizontal) {
                foldChips(titled: true)
                foldChips(titled: false)
            }
            Text(session.foldNote)
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityIdentifier("stream.foldHint")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .frame(height: StreamSession.foldControlsHeight, alignment: .bottom)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .transition(.opacity)
    }

    private func foldChips(titled: Bool) -> some View {
        HStack(spacing: 8) {
            foldChip("Closed", systemImage: "rectangle.portrait", degrees: 0, titled: titled)
            foldChip("Half open", systemImage: "book", degrees: 90, titled: titled)
            foldChip("Open", systemImage: "rectangle.split.2x1", degrees: 180, titled: titled)
        }
    }

    private func foldChip(_ title: String, systemImage: String, degrees: Double, titled: Bool) -> some View {
        Button { session.setFold(degrees) } label: {
            Group {
                if titled { Label(title, systemImage: systemImage) } else { Image(systemName: systemImage) }
            }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.14), in: Capsule())
        }
        .foregroundStyle(.white)
        .accessibilityLabel(title)
        .accessibilityIdentifier("stream.fold.\(Int(degrees))")
    }

    /// Back to the Mac's list of simulators, asking first whether to leave the simulator running;
    /// out of the Mac when it offers no list.
    private func close() {
        if session.canLeaveByChoice { leaving = true } else { dismiss() }
    }

    private var closeButton: some View {
        Button {
            close()
        } label: {
            Label("Close", systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.14), in: Circle())
        }
        .accessibilityIdentifier("stream.close")
    }

    /// The Mac's name and the state of the stream, laid over the top of the picture for three
    /// seconds: when the picture arrives, and when the route badge is tapped. It takes no touches,
    /// so a touch that lands on it still goes to the simulator. A bar for it would cost the picture
    /// height all the time; a tap on the picture to bring it back would steal a tap from the simulator.
    private var infoCard: some View {
        VStack(spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(session.screenLine.map { "\(statusLine) · \($0)" } ?? statusLine).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            if let udid = session.showing?.udid, !udid.isEmpty {
                Text(udid).font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.black.opacity(0.62), in: Capsule())
        .padding(.top, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityIdentifier("stream.info")
    }

    /// The frame rate, small, in the bottom left corner, while the picture is moving. A still
    /// screen sends no frames, so there is nothing to show then. It takes no touches.
    private var frameRate: some View {
        Text("\(session.stats.framesPerSecond) fps")
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.5), in: Capsule())
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)
            .accessibilityIdentifier("stream.fps")
    }

    /// The simulator's name once the Mac has said which it shows, the Mac's name until then.
    private var title: String {
        guard let name = session.showing?.name, !name.isEmpty, !session.choosing else { return destination.title }
        return name
    }

    /// Says that the simulator's ID is on the clipboard, and shows it, for two seconds, over the
    /// top of the picture. It takes no touches.
    private func copiedNotice(_ udid: String) -> some View {
        VStack(spacing: 2) {
            Label("Simulator ID copied", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold))
            Text(udid).font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(12)
        // At the top, clear of the frame rate in the bottom corner.
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityIdentifier("stream.copied")
    }

    /// Puts the simulator's UDID on the clipboard, to paste where an agent or a command needs it.
    private func copyID() {
        guard let udid = session.showing?.udid, !udid.isEmpty else { return }
        MirrorPlatform.current.copy(udid)
        copiedTimer?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { copiedID = udid }
        copiedTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { copiedID = nil }
        }
    }

    /// The Mac's apps where it has no menu, copy the simulator's ID, turn it, fold it, and what
    /// there is to know about it. Shown while a simulator is on screen.
    @ViewBuilder
    private var simulatorButtons: some View {
        if let showing = session.showing, !session.choosing, session.state == .connected {
            if offersAppsHere {
                roundButton("Apps", systemImage: "shippingbox.fill") { showsBuilds = true }
                    .accessibilityIdentifier("stream.apps")
            }
            if let extra, offersDoorHere {
                roundButton(extra.title, systemImage: extra.icon) { showsExtra = true }
                    .accessibilityIdentifier("stream.door")
            }
            if !showing.udid.isEmpty {
                roundButton("Copy simulator ID", systemImage: "doc.on.doc", action: copyID)
                    .accessibilityIdentifier("stream.copyID")
            }
            if showing.canRotate {
                rotateMenu {
                    Image(systemName: "rotate.left")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.14), in: Circle())
                }
            }
            if showing.hasHinge {
                foldButton {
                    Image(systemName: session.folding ? "checkmark" : "book.pages")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(session.folding ? Color.black : Color.white)
                        .frame(width: 36, height: 36)
                        .background(session.folding ? Color.white : Color.white.opacity(0.14), in: Circle())
                }
            }
            if offersDetails {
                roundButton("Simulator info", systemImage: "info") { showsDetails = true }
                    .accessibilityIdentifier("stream.details")
            }
        }
    }

    private func roundButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.14), in: Circle())
        }
    }

    private func flashInfo() {
        infoTimer?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { showsInfo = true }
        infoTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { showsInfo = false }
        }
    }

    /// In the side column, under the Fold button: which screen of an iPhone Duo simulator is lit and
    /// how far it is open, on two short lines, as the column is narrow. The top bar and the deck say
    /// the same in one line. A tap on it folds, as the button above it does.
    @ViewBuilder
    private var sideScreenLabel: some View {
        if let parts = session.screenParts, !session.choosing, session.state == .connected {
            Button { session.folding ? session.endFolding() : session.beginFolding() } label: {
                VStack(spacing: 1) {
                    Text(parts.screen).font(.caption2.weight(.semibold))
                    if !parts.position.isEmpty {
                        Text(parts.position).font(.caption2).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .padding(.horizontal, 6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(session.screenLine ?? "")
            .accessibilityHint("Shows the simulator as a Duo you can fold.")
            .accessibilityIdentifier("stream.screen")
        }
    }

    /// Everything the bars hold, in one column beside the picture: Close at the top, the route
    /// under it (tap it to see the Mac's name and the frame rate), the simulator's buttons at the
    /// bottom where a thumb rests.
    private var sideBar: some View {
        VStack(spacing: 12) {
            closeButton
            if session.state == .connected, !session.stats.route.isEmpty {
                Button(action: flashInfo) {
                    Text(session.stats.route)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .accessibilityLabel("Connection: \(session.stats.route)")
                .accessibilityHint("Shows the simulator's name and ID and the frame rate")
            }
            simulatorButtons
            sideScreenLabel
            Spacer(minLength: 0)
            if showsKeys {
                Group {
                    controlButton("Home", systemImage: "house.fill") { session.client?.pressButton(2) }
                    controlButton("App switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                    controlButton("Lock", systemImage: "lock.fill") { session.client?.pressButton(3) }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 10)
        .frame(width: MirrorViewerLayout.sideBar)
    }

    /// Close, the simulator's name and state, and its buttons; with `withKeys`, Home, App Switcher
    /// and Lock as well, for a pane wide enough to need no bar below. How the Mac is reached is
    /// said at the end where that leaves the name room (`MirrorViewerLayout.topBarShowsRoute`), and
    /// on the simulator's Info screen always.
    private func topBar(withKeys: Bool, width: CGFloat) -> some View {
        HStack(spacing: 12) {
            closeButton
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let screen = session.screenLine, !session.choosing, session.state == .connected {
                    hingeLine(screen).font(.caption)
                } else {
                    Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            simulatorButtons
            if withKeys, showsKeys {
                HStack(spacing: 8) {
                    controlButton("Home", systemImage: "house.fill") { session.client?.pressButton(2) }
                    controlButton("App switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                    controlButton("Lock", systemImage: "lock.fill") { session.client?.pressButton(3) }
                }
            }
            if session.state == .connected, !session.stats.route.isEmpty,
               MirrorViewerLayout.topBarShowsRoute(width: width, buttons: simulatorButtonCount, withKeys: withKeys && showsKeys) {
                Text(session.stats.route)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.14), in: Capsule())
                    .accessibilityLabel("Connection: \(session.stats.route)")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var statusLine: String { session.statusLine }

    /// Home, App Switcher and Lock are shown only while a simulator is on screen and the Mac is
    /// connected: with no simulator, or while the Mac cannot be reached, they would press nothing.
    private var showsKeys: Bool {
        !destination.isDemo && session.state == .connected && !session.choosing && session.showing != nil
    }

    @ViewBuilder
    private var bottomBar: some View {
        if session.choosing || (!destination.isDemo && !showsKeys) {
            // The simulator's buttons have nothing to press until one is chosen and the Mac answers.
            EmptyView()
        } else if destination.isDemo {
            Text("Demo simulator. Touch the picture to use it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 28) {
                controlButton("Home", systemImage: "house.fill") { session.client?.pressButton(2) }
                controlButton("App switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                controlButton("Lock", systemImage: "lock.fill") { session.client?.pressButton(3) }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
    }

    private func controlButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 52, height: 42)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .foregroundStyle(.white)
    }

    /// One of the platform's sections of the Mac's screen is open, and the Mac is not there just
    /// now. That section stays: what it says is about this device (the Developer VPN, whose steps
    /// include turning off the Wi-Fi this connection was on; Signing, whose sign-in to Apple sends
    /// its user to another app and back, which drops this connection), and a notice in its place
    /// would take those steps away part of the way through them.
    private var holdsExtra: Bool {
        switch hubPath.last {
        case .door: guard extra != nil else { return false }
        case .more: break
        case nil: guard extra != nil, extraChosen else { return false }
        default: return false
        }
        switch session.state {
        case .connecting, .reconnecting, .unreachable(_, retrying: true): return true
        case .connected: return session.choosing || session.showing == nil
        case .unreachable, .refused: return false
        }
    }

    @ViewBuilder
    private var overlay: some View {
        if holdsExtra {
            MacHub(session: session, macName: destination.title, path: $hubPath, extra: extra, more: more, extraChosen: $extraChosen) { dismiss() }
        } else {
            lostOrFound
        }
    }

    @ViewBuilder
    private var lostOrFound: some View {
        switch session.state {
        case .connecting:
            notice(art: .connecting, title: "Connecting to \(destination.title)", detail: nil)
        case .connected:
            if session.choosing, chrome == .platform {
                // The platform lists the Mac's simulators itself: here is only how one it asked
                // for is coming along, or why it did not come.
                if let progress = session.progress {
                    SimulatorProgress(session: session, progress: progress)
                } else if let problem = session.choiceProblem {
                    ProblemCard(problem: problem, session: session).padding(20).frame(maxWidth: 420)
                }
            } else if session.choosing {
                MacHub(session: session, macName: destination.title, path: $hubPath, extra: extra, more: more, extraChosen: $extraChosen) { dismiss() }
            } else if session.showing == nil {
                // Connected, and the Mac has not yet said what it has: a simulator's picture, or
                // its menu, which has none. So nothing is said about a picture until one is coming.
                notice(art: .connecting, title: "Connecting to \(destination.title)", detail: nil)
            } else if !session.hasPicture {
                notice(art: .waiting, title: "Waiting for the picture", detail: nil)
            }
        case .reconnecting:
            notice(art: .reconnecting, title: "Reconnecting", detail: nil)
        case .unreachable(let reason, let retrying):
            unreachable(reason, retrying: retrying)
        case .refused(.notPaired):
            notice(art: .notPaired, title: "This device is no longer paired",
                   detail: "In AXe on your Mac, choose Pair a Device, then pair again here. Without the app, run axe remote pair.") {
                Button("Pair again") { dismiss(); onPairAgain() }.buttonStyle(.borderedProminent)
            }
        case .refused(.busy):
            notice(art: .busy, title: "The demo is in use",
                   detail: "Someone else is trying it right now. It frees up within three minutes.") {
                Button("Try again") { session.client?.retry() }.buttonStyle(.borderedProminent)
            }
        }
    }

    /// What is wrong and what to do about it, with a way to try again. While the app is still
    /// trying by itself it says so; after two minutes it stops and says that instead.
    private func unreachable(_ reason: MirrorUnreachable, retrying: Bool) -> some View {
        VStack(spacing: 14) {
            if inWindow {
                mark(reason == .offline ? "wifi.slash" : reason == .relay ? "network.slash" : "desktopcomputer.trianglebadge.exclamationmark")
            } else {
                Artwork(scene: reason == .offline ? .offline : reason == .relay ? .relayDown : .macAway, width: 210)
            }
            Text(unreachableTitle(reason)).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .accessibilityIdentifier("stream.problem")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(unreachableSteps(reason).enumerated()), id: \.offset) { _, step in
                    if step.hasPrefix("$ ") {
                        Text(step.dropFirst(2))
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(inWindow ? 0.07 : 0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Text(step).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Button(inWindow ? "Try Again" : "Try again") { session.client?.retry() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("stream.retry")
            if let extra, !destination.isDemo {
                // Simulators and apps need the Mac's host; this may not.
                Button(extra.title, systemImage: extra.icon) { showsExtra = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("stream.door")
            }
            HStack(spacing: 8) {
                if retrying { ProgressView().controlSize(.small).tint(inWindow ? nil : .white) }
                Text(retrying ? "Still trying every few seconds." : "Stopped trying after two minutes.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("stream.retrying")
            }
        }
        .foregroundStyle(.primary)
        .padding(24)
        .frame(maxWidth: 380)
    }

    /// A notice's picture in a platform's window: a plain symbol, as its other empty screens have.
    private func mark(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(.secondary)
            .frame(height: 56)
            .accessibilityHidden(true)
    }

    private func unreachableTitle(_ reason: MirrorUnreachable) -> String {
        switch reason {
        case .offline: return "No internet connection"
        case .relay: return "Can't reach the AXe relay"
        case .host: return destination.isDemo ? "The demo isn't answering" : "\(destination.title) isn't answering"
        }
    }

    /// One line per step; a line that starts with "$ " is a command to run on the Mac.
    private func unreachableSteps(_ reason: MirrorUnreachable) -> [String] {
        switch reason {
        case .offline:
            return [inWindow ? "Connect this Mac to the internet." : "Connect this device to Wi-Fi or mobile data."]
        case .relay:
            return ["This network may be blocking it. Try another network, or mobile data.",
                    "Every connection starts through the relay, even to a Mac on the same Wi-Fi."]
        case .host where destination.isDemo:
            return ["The demo simulator may be restarting or offline. Try again in a minute."]
        case .host:
            return ["1. Check that the Mac is awake and online.",
                    "2. Open AXe on it and turn on AXe Server.",
                    "Without the app, run this in Terminal there instead:",
                    "$ axe remote",
                    "This screen connects by itself once AXe Server is on."]
        }
    }

    /// What is going on while there is no picture: a drawing of it, and the words. The drawing
    /// moves where something is under way, so no spinner is needed beside it. In a platform's
    /// window it is a spinner while something is under way and a plain symbol otherwise.
    private func notice(art: Artwork.Scene, title: String, detail: String?, @ViewBuilder actions: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 14) {
            if !inWindow {
                Artwork(scene: art, width: 220)
            } else if art == .connecting || art == .reconnecting || art == .waiting {
                ProgressView().controlSize(.large).frame(height: 56)
            } else {
                mark(art == .notPaired ? "lock.slash" : "person.2.slash")
            }
            Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            actions()
        }
        .foregroundStyle(.primary)
        .padding(24)
        .frame(maxWidth: 360)
    }

    /// `session` is for a platform that needs the session itself, as a Mac does to give its window
    /// the simulator's name and shape; otherwise the screen makes its own.
    @MainActor
    public init(destination: StreamDestination, model: MirrorModel, session: StreamSession? = nil, chrome: Chrome = .own,
                extra: HubDoor? = nil, more: [HubDoor] = [], onPairAgain: @escaping () -> Void = {}, onClose: (() -> Void)? = nil) {
        self.more = more
        self.destination = destination
        self.model = model
        self.chrome = chrome
        self.extra = extra
        _session = State(initialValue: session ?? StreamSession())
        self.onPairAgain = onPairAgain
        self.onClose = onClose
    }
}

/// The screen is dark whatever the device's appearance. Where it has the whole screen it says so
/// to the system, which darkens the bars too; as one part of a platform's window it is dark alone.
private struct DarkScreen: ViewModifier {
    let wholeScreen: Bool

    func body(content: Content) -> some View {
        if wholeScreen {
            content.preferredColorScheme(.dark).hidesSystemChrome()
        } else {
            content.environment(\.colorScheme, .dark)
        }
    }
}

public extension StreamSession {
    /// How the stream is doing, in a few words, for whichever bar says so.
    var statusLine: String {
        switch state {
        case .connecting: return "Connecting"
        case .connected:
            if choosing { return progress == nil ? "Choose a simulator" : "Starting the simulator" }
            // Until the Mac says what it has, there may be no picture coming: it may open on its menu.
            guard showing != nil else { return "Connecting" }
            guard hasPicture else { return "Waiting for the picture" }
            // A still screen sends no frames, so the rate is shown only while the picture moves.
            return stats.framesPerSecond > 0 ? "Live, \(stats.framesPerSecond) \(stats.framesPerSecond == 1 ? "frame" : "frames") a second" : "Live"
        case .reconnecting: return "Reconnecting"
        case .unreachable, .refused: return "Not connected"
        }
    }
}
