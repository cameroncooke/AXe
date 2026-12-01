import FBSimulatorControl
import Foundation

/// Split view on a physical iPhone Duo, read through the device's live requests. `FBAXSplitView` holds
/// what was measured and the geometry the simulator read shares.
enum PhysicalSplitView {
    private typealias Reader = FBPhysicalAXTreeProjection.LiveReader
    private typealias Element = FBPhysicalAXTreeProjection.LiveElement

    /// The pushed tree with the other pane's app added and each app's frames moved to where its pane is
    /// on screen. Returns the pushed tree unchanged when the display shows no split view.
    static func merged(root: Data, reader: FBPhysicalAXTreeProjection.LiveReader,
                       display: PhysicalDeviceDisplay) throws -> Data {
        guard let displayID = displayID(display) else { return root }
        let bounds = try CGRect(x: 0, y: 0, width: display.width, height: display.height)
        func hit(_ point: CGPoint) throws -> Element? {
            try reader.hit(at: display.nativePoint(point), displayID: displayID)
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
                guard let application = applications.first(where: { $0.pid == pid }),
                      let json = try reader.applicationJSON(application) else { return nil }
                return try elements(json)
            })
        return try JSONSerialization.data(withJSONObject: apps, options: [.sortedKeys])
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
                    try reader.hit(at: display.nativePoint(point), displayID: displayID)?.pid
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
