import AppKit
import MirrorCore
import MirrorProtocol
import MirrorSession
import StreamFeature
import SwiftUI

/// The middle of the window: the simulator's live picture in a drawn bezel, as large as fits or at
/// the zoom chosen, on the window's own background. While there is no picture, what the shared
/// screen has to say (connecting, starting a simulator, what went wrong) is on a dark screen of
/// its own; with nothing asked for yet, the canvas says what to pick.
///
/// The picture, its touches and every notice are the shared stream screen (MirrorKit), asked for
/// without its bars: the toolbar, the sidebar and the inspector are this window's.
struct SimulatorCanvas: View {
    @Environment(AppModel.self) private var model
    let host: PairedHost
    let session: StreamSession
    @Bindable var state: HubState
    /// False while an app's builds are over the canvas: the keyboard is then not the simulator's.
    let active: Bool
    let pairAgain: () -> Void

    /// The bezel's thickness round the picture.
    private static let rim: CGFloat = 9
    /// How long the device takes to turn on screen.
    private static let turnSeconds = 0.4
    /// The bezel while the device turns: turned back and sized as the picture before, coming to rest.
    @State private var settling = (degrees: 0.0, scale: 1.0)
    /// How far the picture now on screen is turned, as the other Mac last said.
    @State private var shownTurn: Int?

    var body: some View {
        GeometryReader { room in
            let margins = state.compact
                ? EdgeInsets(top: CompactFit.margin, leading: CompactFit.margin, bottom: CompactFit.margin, trailing: CompactFit.margin)
                : EdgeInsets(top: 26, leading: 30, bottom: 54, trailing: 30)
            let inner = CGSize(width: max(80, room.size.width - margins.leading - margins.trailing), height: max(80, room.size.height - margins.top - margins.bottom))
            let waiting = state.waiting(in: session)
            // Nothing asked of the Mac and nothing on screen: the canvas itself says what to do.
            let idle = waiting != nil || (session.state == .connected && session.choosing && session.progress == nil && session.choiceProblem == nil)
            let live = session.hasPicture && !idle
            let fitted = MirrorViewerLayout.picture(video: session.videoSize, in: inner).size
            let zoom = live && !session.folding ? state.zoom : nil
            let picture = CGSize(width: fitted.width * (zoom ?? 1), height: fitted.height * (zoom ?? 1))
            let content = CGSize(width: max(inner.width, picture.width), height: max(inner.height, picture.height))
            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    if live, !session.folding {
                        bezel(picture)
                    } else if session.folding {
                        // The 3D Duo and its buttons are drawn for a dark screen: this is it. What
                        // is said while there is no picture is drawn for this window.
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .fill(Color.black.opacity(0.94))
                            .frame(width: content.width, height: content.height)
                    }
                    StreamScreen(destination: model.viewer.destination(for: host), model: model.viewer, session: session, chrome: .platform, onPairAgain: pairAgain)
                        .buttonStyle(TouchButtonStyle())
                        // The Mac in this window asks for the signing key here, in the system's own alert.
                        .asksToSign(model: model.viewer, hostID: host.id)
                        // At a zoom the picture has exactly its room; fitted, the shared screen fits it itself.
                        .frame(width: zoom == nil ? content.width : picture.width, height: zoom == nil ? content.height : picture.height)
                        .opacity(idle ? 0 : 1)
                        .allowsHitTesting(!idle)
                        .accessibilityHidden(idle)
                    if idle { placeholder(waiting) }
                }
                .frame(width: content.width, height: content.height)
                .padding(margins)
            }
            .scrollDisabled(zoom == nil)
            .scrollIndicators(zoom == nil ? .hidden : .automatic)
            .overlay(alignment: .bottom) {
                // Folding, the shared screen has its own buttons and hint at the foot.
                if !state.compact, !idle, !session.folding, session.state == .connected {
                    HStack(spacing: 8) {
                        LivePill(session: session)
                        // Said here, under the simulator, so that nothing covers its screen.
                        if session.hasPicture, session.hostLoad?.busy == true { BusyPill(mac: host.name) }
                    }
                    .padding(.bottom, 14)
                }
            }
            .onChange(of: fitted) { before, now in
                turned(from: before, to: now, animated: live && !session.folding && session.videoSize.width > 0)
            }
            .onChange(of: session.screen?.rotation) { _, turn in
                // Said a moment before the picture of it. A turn that leaves the picture's shape
                // as it was is not shown turning, and is where the next one starts.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.6))
                    if session.screen?.rotation == turn { shownTurn = turn }
                }
            }
            .onChange(of: session.showing?.udid) { _, _ in shownTurn = nil }
            .onChange(of: Surface(corner: live && !session.folding ? Self.corner(for: session, picture: picture) : 0,
                                  keys: active && !idle && state.capturesKeyboard), initial: true) { _, surface in
                guard let view = session.surface as? SurfaceView else { return }
                view.corner = surface.corner
                view.takesKeys = surface.keys
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier("hub.canvas")
    }

    /// The picture changed between upright and on its side: the device turned. It is shown turning
    /// from where it was, the way the other Mac says it went, or the way last asked from here.
    private func turned(from before: CGSize, to now: CGSize, animated: Bool) {
        let rotation = session.screen?.rotation
        defer { shownTurn = rotation }
        guard animated, before.width > 0, now.width > 0, (before.width > before.height) != (now.width > now.height) else { return }
        var quarter = Double(session.lastTurn == MirrorRotationRequest.right ? 90 : -90)
        if let shownTurn, let rotation {
            let delta = ((rotation - shownTurn) % 360 + 360) % 360
            if delta == 90 || delta == 270 { quarter = delta == 90 ? 90 : -90 }
        }
        let scale = max(before.width, before.height) / max(now.width, now.height)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { settling = (-quarter, scale) }
        Task { @MainActor in
            withAnimation(.easeInOut(duration: Self.turnSeconds)) { settling = (0, 1) }
        }
    }

    /// What the picture's view is told: how round the picture's corners are, and whether the keyboard is its.
    private struct Surface: Equatable {
        var corner: CGFloat
        var keys: Bool
    }

    /// The device's body, behind the picture and a rim wider all round.
    private func bezel(_ picture: CGSize) -> some View {
        let radius = Self.corner(for: session, picture: picture) + Self.rim
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.black)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .frame(width: picture.width + Self.rim * 2, height: picture.height + Self.rim * 2)
            .modifier(Turning(degrees: settling.degrees, scale: settling.scale, picture: session.surface as? SurfaceView))
            .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func placeholder(_ waiting: MirrorSimulator?) -> some View {
        if let waiting {
            ContentUnavailableView {
                Label(waiting.name, systemImage: waiting.symbol)
            } description: {
                Text(waiting.booted ? "Running on \(host.name)." : "\(waiting.detail). Shut down on \(host.name).")
            } actions: {
                Button(waiting.booted ? "Open" : "Start") { state.show(waiting, in: session) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("hub.start")
            }
        } else {
            ContentUnavailableView("Choose a simulator", systemImage: "iphone",
                                   description: Text("\(host.name)’s simulators are in the sidebar. A running one opens at once."))
                .accessibilityIdentifier("hub.choose")
        }
    }

    /// How round the picture's corners are drawn, as the device's own screen is. The Mac sends
    /// the kind of device and not its corners: an iPad's are slight, an iPhone's are deep, and an
    /// iPhone Duo opened flat is between the two.
    @MainActor static func corner(for session: StreamSession, picture: CGSize) -> CGFloat {
        let short = min(picture.width, picture.height), long = max(picture.width, picture.height)
        guard short > 0 else { return 0 }
        let squat = short > 0.62 * long
        let iPad = session.showing?.isIPad ?? false || (session.showing?.model.isEmpty != false && squat)
        if iPad { return short * 0.028 }
        return short * (squat ? 0.07 : 0.125)
    }
}

/// How the stream is doing, in a pill at the foot of the canvas, where Device Hub says what a
/// device is doing: live and how fast, and how long the Mac takes to answer.
private struct LivePill: View {
    let session: StreamSession

    var body: some View {
        let stats = session.stats
        let quiet = !session.hasPicture
        HStack(spacing: 6) {
            Circle().fill(quiet ? Color.orange : Color.green).frame(width: 6, height: 6)
            // Live, with its numbers in short; anything else in the shared screen's own words.
            Text((quiet ? [session.statusLine]
                        : ["Live", stats.framesPerSecond > 0 ? "\(stats.framesPerSecond) fps" : "", stats.roundTripMs > 0 ? "\(stats.roundTripMs) ms" : "", stats.route])
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.status")
    }
}

/// The bezel part of the way round a turn, and the picture in it turned the same: both are set
/// from the one animation, frame by frame, so the picture never leaves its bezel.
private struct Turning: ViewModifier, @preconcurrency Animatable {
    var degrees: Double
    var scale: Double
    let picture: SurfaceView?

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(degrees, scale) }
        set { degrees = newValue.first; scale = newValue.second }
    }

    func body(content: Content) -> some View {
        picture?.turnPicture(degrees: degrees, scale: scale)
        return content.scaleEffect(scale).rotationEffect(.degrees(degrees))
    }
}

/// The other Mac is under heavy load, which is why the picture may lag: beside the live pill.
private struct BusyPill: View {
    let mac: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.100percent").font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
            // The whole of it where there is room beside the live pill, less in a narrow window.
            ViewThatFits(in: .horizontal) {
                Text("\(mac) is very busy, so the simulator may lag")
                Text("\(mac) is very busy")
                Text("Very busy")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .help("\(mac) is very busy, so the simulator may lag.")
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.macBusy")
    }
}

/// The shared screens draw their own buttons, as iOS has them: a label that dims while it is
/// pressed. A Mac would otherwise put its own bezel round each.
struct TouchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .contentShape(Rectangle())
    }
}
