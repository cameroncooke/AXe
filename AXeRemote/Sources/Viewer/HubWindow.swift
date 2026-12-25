import AppKit
import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession
import SimulatorsFeature
import StreamFeature
import SwiftUI

/// Another Mac in a window, laid out as Xcode's Device Hub is: its simulators and its apps in a
/// sidebar, the one picked in the middle, and what there is to know about it in an inspector.
/// Pop Out makes the window the simulator alone, and Pop In brings the rest back.
///
/// The connection, the picture and everything the other Mac says are the shared session and the
/// shared stream screen (MirrorKit), as on an iPhone; this is the Mac's own arrangement of them.
struct HubWindow: View {
    let host: PairedHost?
    let session: StreamSession
    @Bindable var state: HubState
    /// Shows another of the paired Macs in this window's place.
    let switchTo: (PairedHost) -> Void
    let connect: () -> Void

    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        if let host {
            NavigationSplitView(columnVisibility: $columns) {
                HubSidebar(host: host, session: session, state: state, switchTo: switchTo, connect: connect)
                    .navigationSplitViewColumnWidth(min: 220, ideal: 256, max: 340)
            } detail: {
                detail(host)
                    .toolbar { HubToolbar(session: session, state: state, showsSimulator: showsSimulator, live: live) }
            }
            .navigationTitle(title(host))
            .navigationSubtitle(state.compact ? "" : subtitle(host))
            // Outside the split view, so the inspector is a pane the whole height of the window
            // with its own stretch of the toolbar: the simulator's buttons stay over the canvas
            // and none lies across the inspector's edge.
            .inspector(isPresented: Binding(get: { state.showsInspector && !state.compact }, set: { if !state.compact { state.showsInspector = $0 } })) {
                inspector(host)
                    .inspectorColumnWidth(min: 250, ideal: 290, max: 400)
                    .toolbar {
                        // At the window's trailing edge, where the button is with the inspector hidden.
                        ToolbarItem { Spacer() }
                        ToolbarItem { InspectorButton(state: state) }
                    }
            }
            .onChange(of: state.compact, initial: true) { _, compact in
                withAnimation(.easeInOut(duration: 0.2)) { columns = compact ? .detailOnly : .all }
            }
            // The simulator on screen is the one picked, however it came to be on screen.
            .onChange(of: Showing(session), initial: true) { _, showing in
                if let udid = showing.udid {
                    if case .app = state.place {} else { state.place = .simulator(udid) }
                    // One that was started to be shown is running now, which the sidebar's list,
                    // sent before it was, does not say.
                    if session.list?.simulators.first(where: { $0.udid == udid })?.booted == false { session.refreshSimulators() }
                } else if state.compact, showing.idle {
                    // Nothing is left to show by itself.
                    state.popIn()
                }
            }
            .onChange(of: session.videoSize) { _, size in state.pictureChanged(to: size) }
            .sheet(isPresented: $state.creating) { newSimulator(host) }
            .confirmsDeleting($state.deleting, on: host.name, with: session)
        } else {
            ContentUnavailableView("This Mac is no longer paired", systemImage: "macbook.slash",
                                   description: Text("Connect to it again from the AXe menu."))
                .frame(minWidth: 480, minHeight: 320)
        }
    }

    /// A simulator is on screen in the middle of the window and its Mac is answering: the
    /// simulator's buttons have something to press.
    private var live: Bool {
        showsSimulator && session.state == .connected && !session.choosing && session.showing != nil && state.waiting(in: session) == nil
    }

    /// Whether the middle of the window is the simulator: it is unless an app's builds are.
    private var showsSimulator: Bool {
        if case .app(let id) = state.place, !state.compact { return !session.builds.contains { $0.bundleID == id } }
        return true
    }

    @ViewBuilder
    private func detail(_ host: PairedHost) -> some View {
        ZStack {
            // Always there, so that the picture keeps its place while an app's builds are looked at.
            SimulatorCanvas(host: host, session: session, state: state, active: showsSimulator) { connect() }
                .opacity(showsSimulator ? 1 : 0)
                .allowsHitTesting(showsSimulator)
                .accessibilityHidden(!showsSimulator)
            if !showsSimulator, case .app(let id) = state.place {
                BuildsBrowser(app: BuildApp(id: id, builds: session.builds.filter { $0.bundleID == id }), state: state)
            }
        }
    }

    @ViewBuilder
    private func inspector(_ host: PairedHost) -> some View {
        if showsSimulator {
            SimulatorInspector(host: host, session: session, state: state)
        } else if case .app(let id) = state.place {
            BuildInspector(app: BuildApp(id: id, builds: session.builds.filter { $0.bundleID == id }), host: host, session: session, state: state)
        }
    }

    private func newSimulator(_ host: PairedHost) -> some View {
        NewSimulatorView(runtimes: session.list?.runtimes ?? [], macName: host.name) { name, deviceType, runtime in
            state.creating = false
            state.place = nil
            session.create(name: name, deviceType: deviceType, runtime: runtime)
        }
        .frame(minWidth: 420, minHeight: 460)
    }

    // MARK: What the title bar says

    private func title(_ host: PairedHost) -> String {
        if !showsSimulator, case .app(let id) = state.place, let build = session.builds.first(where: { $0.bundleID == id }) { return build.name }
        if let waiting = state.waiting(in: session) { return waiting.name }
        if !session.choosing, let name = session.showing?.name, !name.isEmpty { return name }
        return session.progress?.name.flatMap { $0.isEmpty ? nil : $0 } ?? host.name
    }

    private func subtitle(_ host: PairedHost) -> String {
        if !showsSimulator, case .app(let id) = state.place {
            return "\(MirrorBuildOutline.count(of: session.builds.filter { $0.bundleID == id })) · published on \(host.name)"
        }
        if let waiting = state.waiting(in: session) { return "\(waiting.os) · on \(host.name)" }
        if session.state == .connected, !session.choosing, let showing = session.showing {
            return showing.os.isEmpty ? "on \(host.name)" : "\(showing.os) · on \(host.name)"
        }
        return session.state == .connected && session.choosing && session.progress == nil ? "Simulators and builds on \(host.name)" : session.statusLine
    }

    /// Which simulator is on screen, and whether nothing is and nothing is on its way.
    private struct Showing: Equatable {
        var udid: String?
        var idle: Bool

        @MainActor init(_ session: StreamSession) {
            let live = session.state == .connected && !session.choosing
            udid = live ? session.showing.flatMap { $0.udid.isEmpty ? nil : $0.udid } : nil
            idle = session.state == .connected && session.choosing && session.progress == nil
        }
    }
}

/// The popped-out window's buttons, in its title bar: Home, a menu of the simulator's other
/// buttons, and the way back to the whole window.
struct CompactControls: View {
    let session: StreamSession
    @Bindable var state: HubState

    var body: some View {
        let live = session.state == .connected && !session.choosing && session.showing != nil
        HStack(spacing: 2) {
            Button { session.client?.pressButton(2) } label: { Image(systemName: "house").frame(width: 26, height: 22) }
                .help("Home").disabled(!live).accessibilityLabel("Home").accessibilityIdentifier("hub.home")
            Menu {
                Button("App Switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                Button("Lock", systemImage: "lock") { session.client?.pressButton(3) }
                if session.showing?.canRotate == true {
                    Divider()
                    Button("Rotate Left", systemImage: "rotate.left") { session.rotate(MirrorRotationRequest.left) }
                    Button("Rotate Right", systemImage: "rotate.right") { session.rotate(MirrorRotationRequest.right) }
                }
                Divider()
                Toggle("Capture Keyboard", isOn: $state.capturesKeyboard)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 26, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More of the simulator’s buttons").disabled(!live).accessibilityLabel("More").accessibilityIdentifier("hub.more")
            Button { state.popIn() } label: { Image(systemName: "pip.enter").frame(width: 26, height: 22) }
                .help("Pop In: back to the whole window").accessibilityLabel("Pop In").accessibilityIdentifier("hub.popIn")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13, weight: .medium))
        .padding(.trailing, 8)
        .frame(height: 28)
    }
}

/// The whole window's toolbar: the simulator's own buttons, the picture's size, and Pop Out.
struct HubToolbar: ToolbarContent {
    let session: StreamSession
    @Bindable var state: HubState
    let showsSimulator: Bool
    let live: Bool

    var body: some ToolbarContent {
        if showsSimulator {
            if !state.compact {
                ToolbarItem(placement: .primaryAction) {
                    ControlGroup {
                        Button("Home", systemImage: "house") { session.client?.pressButton(2) }
                            .help("Home").accessibilityIdentifier("hub.home")
                        Button("App Switcher", systemImage: "square.on.square") { session.client?.pressButton(2, count: 2) }
                            .help("App Switcher").accessibilityIdentifier("hub.switcher")
                        Button("Lock", systemImage: "lock") { session.client?.pressButton(3) }
                            .help("Lock").accessibilityIdentifier("hub.lock")
                    }
                    .disabled(!live)
                }
                ToolbarItem(placement: .primaryAction) {
                    ControlGroup {
                        Button("Rotate Left", systemImage: "rotate.left") { session.rotate(MirrorRotationRequest.left) }
                            .help("Rotate Left").accessibilityIdentifier("hub.rotateLeft")
                        Button("Rotate Right", systemImage: "rotate.right") { session.rotate(MirrorRotationRequest.right) }
                            .help("Rotate Right").accessibilityIdentifier("hub.rotateRight")
                        if session.showing?.hasHinge == true {
                            Button(session.folding ? "Done Folding" : "Fold", systemImage: session.folding ? "checkmark" : "book.pages") {
                                session.folding ? session.endFolding() : session.beginFolding()
                            }
                            .help(session.folding ? "Go back to using the simulator" : "Fold the iPhone Duo")
                            .accessibilityIdentifier("hub.fold")
                        }
                    }
                    .disabled(!live || session.showing?.canRotate != true)
                }
                ToolbarItem(placement: .primaryAction) {
                    Toggle(isOn: $state.capturesKeyboard) { Label("Capture Keyboard", systemImage: "keyboard") }
                        .help(state.capturesKeyboard ? "The keyboard types in the simulator once you click its picture" : "The keyboard stays with this Mac")
                        .accessibilityIdentifier("hub.keyboard")
                }
                ToolbarItem(placement: .primaryAction) {
                    ControlGroup {
                        Button("Zoom Out", systemImage: "minus.magnifyingglass") { state.zoomOut() }
                            .help("Zoom Out").accessibilityIdentifier("hub.zoomOut")
                        Button("Zoom In", systemImage: "plus.magnifyingglass") { state.zoomIn() }
                            .help("Zoom In").accessibilityIdentifier("hub.zoomIn")
                        Button { state.zoom = nil } label: { Label { Text("Zoom to Fit") } icon: { Image(nsImage: ZoomToFitGlyph.image) } }
                            .help("Zoom to Fit").disabled(state.zoom == nil).accessibilityIdentifier("hub.zoomFit")
                    }
                    .disabled(!live || !session.hasPicture || session.folding)
                }
            }
            if !state.compact {
                ToolbarItem(placement: .primaryAction) {
                    Button("Pop Out", systemImage: "pip.exit") { state.popOut(video: session.videoSize) }
                        .help("Pop Out: show only the simulator")
                        .disabled(!live || !session.hasPicture)
                        .accessibilityIdentifier("hub.popOut")
                }
            }
        }
        // Open, the inspector has the button in its own stretch of the toolbar.
        if !state.compact, !state.showsInspector {
            ToolbarItem(placement: .primaryAction) { InspectorButton(state: state) }
        }
    }
}

/// Shows and hides the inspector, from the trailing end of the toolbar either way.
struct InspectorButton: View {
    @Bindable var state: HubState

    var body: some View {
        Button("Inspector", systemImage: "sidebar.trailing") { state.showsInspector.toggle() }
            .help(state.showsInspector ? "Hide the Inspector" : "Show the Inspector")
            .accessibilityIdentifier("hub.inspector")
    }
}

/// Zoom to Fit's picture: the magnifying glass Zoom In and Zoom Out have, with four arrowheads in
/// its lens pointing out to its edges, as Device Hub's has. Drawn here, as a template the toolbar tints.
enum ZoomToFitGlyph {
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            let centre = NSPoint(x: 7.4, y: 9), radius: CGFloat = 5.6
            NSColor.black.set()
            let glass = NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            glass.lineWidth = 1.5
            glass.stroke()
            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: centre.x + radius * 0.74, y: centre.y - radius * 0.74))
            handle.line(to: NSPoint(x: 16.3, y: 1.1))
            handle.lineWidth = 1.9
            handle.lineCapStyle = .round
            handle.stroke()
            // Up, right, down, left: each arrowhead's point is towards the rim.
            for quarter in 0..<4 {
                let angle = CGFloat(quarter) * .pi / 2
                let turn = AffineTransform(rotationByRadians: angle)
                let head = NSBezierPath()
                head.move(to: NSPoint(x: 0, y: 3.9))
                head.line(to: NSPoint(x: -1.75, y: 1.7))
                head.line(to: NSPoint(x: 1.75, y: 1.7))
                head.close()
                head.transform(using: turn)
                head.transform(using: AffineTransform(translationByX: centre.x, byY: centre.y))
                head.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
