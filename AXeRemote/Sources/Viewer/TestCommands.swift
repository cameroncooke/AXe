import AppKit
import BuildsFeature
import MirrorCore
import MirrorProtocol
import MirrorSession

/// How a test works the windows that show another Mac, with no permission to control this one: it
/// appends lines to a file (`AXE_REMOTE_COMMANDS`) and the app does what they say. A click, a drag
/// and a key are given to the window as the events a mouse and a keyboard make, so they take the
/// path a person's do. What came of it is in the state file. Nothing here runs outside a test.
///
///     pair <code>                     pair with the Mac showing this code
///     show <screen>                   open a screen; "viewer" is the first paired Mac
///     ask <name>                      ask a Mac listed as nearby for a pairing code
///     open <udid>                     choose one of the Mac's simulators
///     leave                           back to the Mac's list, leaving the simulator running
///     click <x> <y>                   a click at a share of the picture
///     drag <x1> <y1> <x2> <y2> [option]
///     scroll <x> <y> <dy>             a mouse wheel turned by dy points with the pointer at a share of the picture
///     key <keyCode> [shift]           a key down and up, by its Mac key code
///     button <number>                 a hardware button: 2 Home, 3 Lock
///     fold begin | <degrees> | end    fold an iPhone Duo
///     pick simulator <udid> | app <bundle ID> | build <id> | group <name>
///                                     pick a row of the sidebar, or of the builds of the app picked
///     group <name> open | closed      open or close a group of the builds of the app picked
///     close                           close the window that shows the Mac; "show viewer" opens it again
///     start                           start or open the simulator picked in the sidebar
///     pop out | in                    make the window the simulator alone, and bring the rest back
///     zoom in | out | fit             draw the picture larger or smaller
///     rotate left | right             turn the simulator, as the toolbar's buttons do
///     inspector <tab> | hide          show a tab of the simulator's inspector, or hide the inspector
///     keyboard on | off               whether this Mac's keyboard types in the simulator
///     send <build id>                 pass a build on to the other Mac's devices
///     code                            show the picked build's install code
///     snapshot-popover <file>         a picture of the popover that is open
///     snapshot <file>                 a picture of the window
@MainActor
final class TestCommands {
    private let file: URL
    private let model: AppModel
    private var done = 0
    /// What the last `pair` came to, for the state file.
    private(set) var pairing = ""

    init(file: URL, model: AppModel) {
        self.file = file
        self.model = model
    }

    func run() async {
        while !Task.isCancelled {
            let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            for line in lines.dropFirst(done) {
                done += 1
                await perform(line.split(separator: " ").map(String.init))
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private var viewer: (window: NSWindow, session: StreamSession, state: HubState)? {
        model.viewer.hosts.lazy.compactMap { self.model.windows?.viewer($0.id) }.first
    }

    private func perform(_ words: [String]) async {
        guard let verb = words.first else { return }
        let numbers = words.dropFirst().compactMap(Double.init)
        switch verb {
        case "pair" where words.count > 1:
            pairing = "pairing"
            switch await model.viewer.pair(code: words[1]) {
            case .success(let host): pairing = "paired \(host.name)"
            case .failure(let failure): pairing = "failed \(failure)"
            }
        case "show" where words.count > 1:
            if words[1] == "viewer", let host = model.viewer.hosts.first {
                model.windows?.show(.viewer(host.id))
            } else if let screen = Screen(argument: words[1]) {
                model.windows?.show(screen)
            }
        case "ask" where words.count > 1:
            let name = words.dropFirst().joined(separator: " ")
            if let mac = model.nearby.macs.first(where: { $0.name == name }) { await model.nearby.ask(mac, as: MirrorPlatform.current.deviceName()) }
        case "open" where words.count > 1:
            if let session = viewer?.session, let simulator = session.list?.simulators.first(where: { $0.udid == words[1] }) {
                session.open(simulator)
            }
        case "leave":
            viewer?.session.leave(shutDown: false)
        case "click" where numbers.count >= 2:
            await mouse(from: CGPoint(x: numbers[0], y: numbers[1]), to: nil, option: false)
        case "drag" where numbers.count >= 4:
            await mouse(from: CGPoint(x: numbers[0], y: numbers[1]), to: CGPoint(x: numbers[2], y: numbers[3]), option: words.contains("option"))
        case "scroll" where numbers.count >= 3:
            guard let surface = viewer?.session.surface as? SurfaceView else { return }
            let here = surface.convert(surface.windowPoint(share: CGPoint(x: numbers[0], y: numbers[1])), from: nil)
            for _ in 0..<10 {
                surface.scroll(at: here, by: CGSize(width: 0, height: numbers[2] / 10), phase: [], timestamp: ProcessInfo.processInfo.systemUptime)
                try? await Task.sleep(for: .milliseconds(16))
            }
        case "key" where !numbers.isEmpty:
            await key(UInt16(numbers[0]), shift: words.contains("shift"))
        case "button" where !numbers.isEmpty:
            viewer?.session.client?.pressButton(UInt8(numbers[0]))
        case "fold" where words.count > 1:
            guard let session = viewer?.session else { return }
            switch words[1] {
            case "begin": session.beginFolding()
            case "end": session.endFolding()
            default: if let degrees = Double(words[1]) { session.setFold(degrees) }
            }
        case "pick" where words.count > 2:
            guard let viewer else { return }
            let what = words.dropFirst(2).joined(separator: " ")
            switch words[1] {
            case "simulator": viewer.state.pick(.simulator(what), in: viewer.session)
            case "app": viewer.state.pick(.app(what), in: viewer.session)
            case "build":
                if let build = viewer.session.builds.first(where: { $0.id == what }) { viewer.state.picked[build.bundleID] = .build(what) }
            case "group":
                if case .app(let app) = viewer.state.place { viewer.state.picked[app] = .group("group." + what) }
            default: break
            }
        case "group" where words.count > 2:
            guard let viewer, case .app(let id) = viewer.state.place,
                  let app = BuildApp.group(viewer.session.builds).first(where: { $0.id == id }) else { return }
            let groups = MirrorBuildGroup.groups(of: app.builds)
            let name = words.dropFirst().dropLast().joined(separator: " ")
            guard let group = groups.first(where: { $0.title == name }) else { return }
            var open = BuildsBrowser.open(groups, in: viewer.state, app: id)
            if words.last == "open" { open.insert(group.id) } else { open.remove(group.id) }
            viewer.state.open[id] = open
        case "close":
            if let host = model.viewer.hosts.first { model.windows?.close(.viewer(host.id)) }
        case "start":
            if let viewer, let waiting = viewer.state.waiting(in: viewer.session) { viewer.state.show(waiting, in: viewer.session) }
        case "pop" where words.count > 1:
            guard let viewer else { return }
            if words[1] == "out" { viewer.state.popOut(video: viewer.session.videoSize) } else { viewer.state.popIn() }
        case "rotate" where words.count > 1:
            viewer?.session.rotate(words[1] == "left" ? MirrorRotationRequest.left : MirrorRotationRequest.right)
        case "zoom" where words.count > 1:
            guard let state = viewer?.state else { return }
            switch words[1] {
            case "in": state.zoomIn()
            case "out": state.zoomOut()
            default: state.zoom = nil
            }
        case "inspector" where words.count > 1:
            guard let state = viewer?.state else { return }
            if let tab = HubState.SimulatorTab.allCases.first(where: { $0.rawValue.lowercased() == words[1] }) {
                state.tab = tab
                state.showsInspector = true
            } else {
                state.showsInspector = false
            }
        case "keyboard" where words.count > 1:
            viewer?.state.capturesKeyboard = words[1] == "on"
        case "code":
            viewer?.state.showsCode = true
        case "send" where words.count > 1:
            if let viewer, let build = viewer.session.builds.first(where: { $0.id == words[1] }) { viewer.session.passOn(build) }
        case "snapshot-popover" where words.count > 1:
            // A popover is a window of its own, which the picture of the window under it leaves out.
            guard let popover = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("Popover") }),
                  let served = Snapshot.served(popover) else { return }
            try? served.write(to: URL(fileURLWithPath: words[1]))
        case "snapshot" where words.count > 1:
            guard let window = viewer?.window ?? NSApp.keyWindow else { return }
            let file = URL(fileURLWithPath: words[1])
            if let served = Snapshot.served(window) { try? served.write(to: file) } else { Snapshot.write(window, to: file) }
        default:
            break
        }
    }

    /// A press at `from`, a drag to `to` if there is one, and a release, as shares of the picture.
    private func mouse(from: CGPoint, to: CGPoint?, option: Bool) async {
        guard let window = viewer?.window, let surface = viewer?.session.surface as? SurfaceView else { return }
        let flags: NSEvent.ModifierFlags = option ? .option : []
        func send(_ type: NSEvent.EventType, _ share: CGPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: surface.windowPoint(share: share), modifierFlags: flags,
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            window.sendEvent(event)
        }
        send(.leftMouseDown, from)
        if let to {
            for step in 1...12 {
                try? await Task.sleep(for: .milliseconds(16))
                let share = CGFloat(step) / 12
                send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share))
            }
        }
        try? await Task.sleep(for: .milliseconds(60))
        send(.leftMouseUp, to ?? from)
    }

    private func key(_ code: UInt16, shift: Bool) async {
        guard let window = viewer?.window else { return }
        func send(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
            let event = type == .flagsChanged
                ? NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                   isARepeat: false, keyCode: keyCode)
                : NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                   isARepeat: false, keyCode: keyCode)
            if let event { window.sendEvent(event) }
        }
        if shift { send(.flagsChanged, 0x38, .shift) }
        send(.keyDown, code, shift ? .shift : [])
        try? await Task.sleep(for: .milliseconds(40))
        send(.keyUp, code, shift ? .shift : [])
        if shift { send(.flagsChanged, 0x38, []) }
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// The rows the builds table lists for the app picked: each group, whether it is open, how many
    /// of its builds are listed and how many wait behind "Show older builds". One row with no
    /// name for an app whose builds are listed without groups.
    private static func outline(of state: HubState?, in session: StreamSession) -> [[String: Any]] {
        guard let state, case .app(let id) = state.place, let app = BuildApp.group(session.builds).first(where: { $0.id == id }) else { return [] }
        let groups = MirrorBuildGroup.groups(of: app.builds)
        guard groups.count > 1 else { return [["group": "", "open": true, "listed": app.builds.count, "waiting": 0]] }
        let open = BuildsBrowser.open(groups, in: state, app: id)
        return groups.map { group in
            let rows = MirrorBuildOutline.rows(of: group, whole: state.whole.contains("\(id)/\(group.id)"), picked: BuildsBrowser.pickedBuild(app, in: state)?.id)
            return ["group": group.title, "open": open.contains(group.id), "listed": rows.listed.count, "waiting": rows.waiting]
        }
    }

    private static func name(of place: HubState.Place?) -> String {
        switch place {
        case .simulator(let udid)?: return "simulator \(udid)"
        case .app(let id)?: return "app \(id)"
        case nil: return ""
        }
    }

    /// What the windows that show another Mac are doing, for the state file.
    var state: [String: Any] {
        var report: [String: Any] = ["hosts": model.viewer.hosts.map(\.name), "pairing": pairing]
        let nearby = model.nearby
        report["nearby"] = [
            "looking": "\(nearby.looking)", "macs": nearby.macs.map(\.name),
            "asked": nearby.answer?.mac ?? "", "shown": nearby.answer.map { $0.shown.map { $0 ? "yes" : "no" } ?? "no answer" } ?? "",
        ] as [String: Any]
        if let session = viewer?.session {
            let surface = session.surface as? SurfaceView
            report["session"] = [
                "state": "\(session.state)", "choosing": session.choosing, "picture": session.hasPicture,
                "showing": session.showing?.name ?? "", "udid": session.showing?.udid ?? "",
                "video": [session.videoSize.width, session.videoSize.height],
                "pictureOnScreen": [surface?.pictureSize.width ?? 0, surface?.pictureSize.height ?? 0],
                "window": [viewer?.window.contentLayoutRect.width ?? 0, viewer?.window.contentLayoutRect.height ?? 0],
                // What the title bar says: the simulator, then its iOS version and whose it is.
                "title": [viewer?.window.title ?? "", viewer?.window.subtitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                "compact": viewer?.state.compact ?? false,
                "frame": [viewer?.window.frame.width ?? 0, viewer?.window.frame.height ?? 0],
                "place": Self.name(of: viewer?.state.place),
                "zoom": viewer?.state.zoom ?? 0,
                "inspector": (viewer?.state.showsInspector ?? false) && !(viewer?.state.compact ?? false),
                "outline": Self.outline(of: viewer?.state, in: session),
                "builds": session.builds.map { ["id": $0.id, "app": $0.bundleID, "version": $0.versionText, "group": $0.group ?? "", "page": $0.page ?? ""] },
                "sent": session.passedOn.map { ["id": $0.id, "devices": $0.devices, "problem": $0.problem ?? ""] as [String: Any] } ?? [:],
                "fps": session.stats.framesPerSecond, "route": session.stats.route,
                "simulators": (session.list?.simulators ?? []).map { ["name": $0.name, "udid": $0.udid, "booted": $0.booted] },
                "folding": session.folding, "screen": session.screen?.role ?? "", "degrees": session.screen?.degrees ?? -1,
                "keyboard": viewer?.window.firstResponder === surface,
            ] as [String: Any]
        }
        return report
    }
}
