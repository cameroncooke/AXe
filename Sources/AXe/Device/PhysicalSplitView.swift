import FBSimulatorControl
import Foundation

/// Split view on a physical iPhone Duo, read through the device's live requests. `FBAXSplitView` holds
/// what was measured and the geometry the simulator read shares.
enum PhysicalSplitView {
    private typealias Reader = FBPhysicalAXTreeProjection.LiveReader
    private typealias Element = FBPhysicalAXTreeProjection.LiveElement

    /// The pushed tree with the other pane's app added and each app's frames moved to where its pane is
    /// on screen. Returns the pushed tree unchanged when the display shows no split view.
    ///
    /// `whole` names the one application a read wants in full, an agent's, or the frontmost when its
    /// process is nil. Any other is then listed by name alone: reading an application the device did not
    /// push costs two round trips an element, 3.8 s for Settings' first screen beside the Playground,
    /// which an agent action bound to the other half paid twice.
    static func merged(root: Data, reader: FBPhysicalAXTreeProjection.LiveReader,
                       display: PhysicalDeviceDisplay, whole: PhysicalAccessibility.Bound? = nil) throws -> Data {
        guard let displayID = displayID(display) else { return root }
        let bounds = try CGRect(x: 0, y: 0, width: display.width, height: display.height)
        /// Which process answers at a point, which is all that placing the apps asks.
        func hit(_ point: CGPoint) throws -> Element? {
            try reader.hit(at: display.nativePoint(point), displayID: displayID, described: false)
        }
        guard let handle = try handle(reader: reader, display: display, displayID: displayID, bounds: bounds),
              let springBoard = try reader.application(of: handle) else { return root }
        // There is a card only when an app has SpringBoard's attention; with the home screen in the left
        // half there was none.
        let card = try reader.elements(iOSAttribute: FBAXSplitView.sceneCardAttribute, of: springBoard, described: true)
            .first { $0.identifier?.hasPrefix(FBAXSplitView.cardPrefix) == true }
        let panes = try FBAXSplitView.panes(handle: display.interfaceRect(fromNative: handle.frame),
            card: card.map { try display.interfaceRect(fromNative: $0.frame) }, bounds: bounds)
        let applications = try reader.elements(iOSAttribute: FBAXSplitView.onScreenApplicationsAttribute, of: springBoard, described: false)
            .filter { $0.isApplication && $0.pid != springBoard.pid }
        let apps = try FBAXSplitView.arrange(frontmost: elements(root), frontmostPID: reader.rootPID,
            onScreen: applications.map(\.pid), springBoard: springBoard.pid, panes: (panes.leading, panes.trailing),
            hit: { try hit($0)?.pid },
            read: { pid in
                guard let application = applications.first(where: { $0.pid == pid }) else { return nil }
                if let whole, pid != (whole.pid ?? reader.rootPID) {
                    var named: [String: Any] = ["type": "Application", "pid": NSNumber(value: pid), "children": [[String: Any]]()]
                    if let label = try reader.labelAndRole(of: application).label { named["AXLabel"] = label }
                    if let frame = try elements(root).first?["frame"] { named["frame"] = frame }
                    return [named]
                }
                if PhysicalAccessibility.liveBatch == "compare" {
                    let compared = try reader.applicationJSONCompared(application)
                    PhysicalDeviceTrace.note("batch.compare", seconds: nil, String(format: "%@ serial %.3f batched %.3f bytes %d",
                        compared.same ? "same" : "DIFFERENT", compared.serial, compared.batched, compared.json?.count ?? 0))
                    return try compared.json.map(elements)
                }
                guard let json = try reader.applicationJSON(application) else { return nil }
                return try elements(json)
            })
        // One app beside the home screen: an agent's read names that half too, by SpringBoard's process,
        // so a capture says the screen is split. The home screen's own elements are not read.
        if whole != nil, apps.count == 1 {
            let trailing = !FBAXSplitView.elements(in: apps, within: panes.trailing, limit: 1).isEmpty
                && FBAXSplitView.elements(in: apps, within: panes.leading, limit: 1).isEmpty
            // Only when SpringBoard itself answers in the other half: an app that could not be read or
            // placed is not the home screen. A home screen's widgets are other processes, so several
            // places are asked.
            let other = trailing ? panes.leading : panes.trailing
            let places = [(0.5, 0.5), (0.25, 0.3), (0.75, 0.3), (0.25, 0.75), (0.75, 0.75), (0.5, 0.92)].map {
                CGPoint(x: other.minX + other.width * $0.0, y: other.minY + other.height * $0.1)
            }
            if try places.contains(where: { try hit($0)?.pid == springBoard.pid }) {
                var home: [String: Any] = ["type": "Application", "pid": NSNumber(value: springBoard.pid),
                                           "role_description": homeScreenRole, "children": [[String: Any]]()]
                if let frame = apps[0]["frame"] { home["frame"] = frame }
                return try JSONSerialization.data(withJSONObject: trailing ? [home] + apps : apps + [home], options: [.sortedKeys])
            }
        }
        return try JSONSerialization.data(withJSONObject: apps, options: [.sortedKeys])
    }

    /// How an agent's read marks the half of split view that shows the home screen.
    static let homeScreenRole = "home screen"

    /// An iPad's pushed tree with its frames moved to where the app's window is on screen. An app in a
    /// window reports its frames from the window's corner; SpringBoard's scene card has the window's
    /// rectangle (see `FBAXSplitView`). Measured on the iPad simulator only: no physical iPad has been
    /// read this way yet, so anything that does not fit returns the pushed tree as it came. The card is
    /// taken for the app's when it has the window's size, and the move is kept only when one of the
    /// app's controls answers a hit test at its new place.
    static func placedInWindow(root: Data, reader: FBPhysicalAXTreeProjection.LiveReader,
                               display: PhysicalDeviceDisplay) throws -> Data {
        do {
            let applications = try elements(root)
            guard let frame = applications.first?["frame"] as? [String: Any],
                  let width = (frame["width"] as? NSNumber)?.doubleValue, let height = (frame["height"] as? NSNumber)?.doubleValue,
                  width > 0, height > 0, let displayID = display.displayID.flatMap(UInt32.init(exactly:)) else { return root }
            // An app the size of the screen is in no window that could be anywhere: it is at the screen's
            // corner, as an iPad set to Full-Screen Apps always shows one. Seven round trips, 0.45 s on
            // an iPad Pro, are not asked.
            if abs(width - (try display.width)) < 1, abs(height - (try display.height)) < 1 { return root }
            func hit(_ point: CGPoint) throws -> Element? {
                try reader.hit(at: display.nativePoint(point), displayID: displayID)
            }
            // The status bar is SpringBoard's: the clock at its left end, or a link back to another app.
            var springBoard: Element?
            for point in [CGPoint(x: 36, y: 16), CGPoint(x: 24, y: 16), CGPoint(x: 60, y: 16), CGPoint(x: 150, y: 16)] {
                guard let found = try hit(point) else { continue }
                springBoard = found.pid == reader.rootPID ? nil : try reader.application(of: found)
                break
            }
            guard let springBoard else { return root }
            let cards = try reader.elements(iOSAttribute: FBAXSplitView.sceneCardAttribute, of: springBoard, described: true)
                .filter { $0.identifier?.hasPrefix(FBAXSplitView.cardPrefix) == true }
                .map { try display.interfaceRect(fromNative: $0.frame) }
            guard let card = cards.first(where: { abs($0.width - width) < 1 && abs($0.height - height) < 1 }),
                  abs(card.minX) >= 1 || abs(card.minY) >= 1 else { return root }
            let moved = applications.map { FBAXSplitView.moved($0, by: card.origin) }
            // The element that answers at a control's new place must be that control: the same process and
            // the frame the tree gave before the move. A tree that already had screen positions fails this.
            let probes = FBAXSplitView.elements(in: moved, within: card, limit: 4)
            guard try probes.contains(where: { probe in
                guard let found = try hit(CGPoint(x: probe.frame.midX, y: probe.frame.midY)), found.pid == probe.pid else { return false }
                let reported = probe.frame.offsetBy(dx: -card.minX, dy: -card.minY)
                func same(_ frame: CGRect) -> Bool {
                    abs(frame.minX - reported.minX) < 1 && abs(frame.minY - reported.minY) < 1
                        && abs(frame.width - reported.width) < 1 && abs(frame.height - reported.height) < 1
                }
                return same(found.frame) || ((try? display.interfaceRect(fromNative: found.frame)).map(same) ?? false)
            }) else {
                return root
            }
            return try JSONSerialization.data(withJSONObject: moved, options: [.sortedKeys])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return root
        }
    }

    /// What the divider says, after performing one of its actions when `action` names one. A state with
    /// `split` false means the screen has no divider, and no action was performed. `root` is the pushed
    /// tree, which places the app when the other half shows the home screen.
    static func divider(performing action: String?, root: Data, reader: FBPhysicalAXTreeProjection.LiveReader,
                        display: PhysicalDeviceDisplay) throws -> SplitViewState {
        guard let displayID = displayID(display) else { return .none }
        let bounds = try CGRect(x: 0, y: 0, width: display.width, height: display.height)
        guard let handle = try handle(reader: reader, display: display, displayID: displayID, bounds: bounds) else {
            return .none
        }
        let before = try reader.state(of: handle)
        var loneAppOnLeft = true
        if SplitViewState.appCount(in: before.customActions) == 1, let springBoard = try reader.application(of: handle) {
            let panes = try FBAXSplitView.panes(handle: display.interfaceRect(fromNative: handle.frame), card: nil, bounds: bounds)
            loneAppOnLeft = try FBAXSplitView.frontmostIsLeading(application: elements(root),
                panes: (panes.leading, panes.trailing), springBoard: springBoard.pid) { point in
                    try reader.hit(at: display.nativePoint(point), displayID: displayID, described: false)?.pid
                }
        }
        if let action {
            guard before.customActions.contains(action) else {
                throw CLIOutputFailure(code: "splitViewActionFailed",
                    message: "The split-view divider has no action \"\(action)\". It offers: \(before.customActions.joined(separator: ", ")).")
            }
            guard try reader.performCustomAction(named: action, on: handle) else {
                throw CLIOutputFailure(code: "splitViewActionFailed",
                    message: "The split-view divider did not perform \"\(action)\".")
            }
        }
        return SplitViewState(value: before.value, actions: before.customActions, loneAppOnLeft: loneAppOnLeft)
    }

    /// Only an iPhone Duo's inner display shows two apps.
    private static func displayID(_ display: PhysicalDeviceDisplay) -> UInt32? {
        display.isSecondaryBuiltIn ? UInt32(exactly: display.hidTarget) : nil
    }

    /// SpringBoard's divider, or nil with no split view. The middle of the dividing line is the
    /// divider's grabber, a separate element without the identifier.
    private static func handle(reader: Reader, display: PhysicalDeviceDisplay, displayID: UInt32,
                               bounds: CGRect) throws -> Element? {
        guard let handle = try reader.hit(at: display.nativePoint(CGPoint(x: bounds.midX, y: bounds.height / 4)),
                                          displayID: displayID),
              handle.identifier == FBAXSplitView.handleIdentifier else { return nil }
        return handle
    }

    private static func elements(_ json: Data) throws -> [[String: Any]] {
        guard let elements = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
            throw CLIOutputFailure(code: "treeUnavailable", message: "The device accessibility tree was not a list of applications.")
        }
        return elements
    }
}
