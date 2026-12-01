import FBSimulatorControl
import Foundation

/// Two apps side by side on an iPhone Duo's inner screen.
///
/// Measured on an iPhone Duo on iOS 27.3, where split view exists only in landscape and is centred:
/// - The pushed tree, like the device's frontmost application, is the app in the left pane, whichever
///   pane was touched last or holds the keyboard. With no app in the left pane it is the right pane's.
/// - Each app reports frames in its own pane's coordinates, and the whole display as its application
///   frame. The left pane starts at the display's origin, so only the right pane's frames are wrong on
///   screen: 482 points too far left on the 951-point-wide display.
/// - SpringBoard owns the line between the panes. A hit test there, which takes a point in the display's
///   own upright coordinates, returns its `splitview-handle` element, except at the line's middle, where
///   the handle's grabber is.
/// - SpringBoard's application element names the applications on screen (iOS attribute 1102) and a card
///   for one application's scene (1521), whose frame is that pane's rectangle. Like the handle's frame,
///   it is in the display's upright coordinates. The card was the left app's in one layout and the right
///   app's, the one used last, in another, so a hit test in the card says whose pane it is.
enum PhysicalSplitView {
    static let handleIdentifier = "splitview-handle"
    static let cardPrefix = "card:"
    private static let onScreenApplications = 1102
    private static let sceneCard = 1521

    /// The pushed tree with the other pane's app added and each app's frames moved to where its pane is
    /// on screen. Returns the pushed tree unchanged when the display shows no split view.
    static func merged(root: Data, reader: FBPhysicalAXTreeProjection.LiveReader,
                       display: PhysicalDeviceDisplay) throws -> Data {
        guard display.isSecondaryBuiltIn, let displayID = UInt32(exactly: display.hidTarget) else { return root }
        let bounds = try CGRect(x: 0, y: 0, width: display.width, height: display.height)
        func hit(_ point: CGPoint) throws -> FBPhysicalAXTreeProjection.LiveElement? {
            try reader.hit(at: display.nativePoint(point), displayID: displayID)
        }
        guard let handle = try hit(CGPoint(x: bounds.midX, y: bounds.height / 4)),
              handle.identifier == handleIdentifier,
              let springBoard = try reader.application(of: handle),
              let card = try reader.elements(iOSAttribute: sceneCard, of: springBoard, described: true).first,
              card.identifier?.hasPrefix(cardPrefix) == true else { return root }
        let panes = try panes(card: display.interfaceRect(fromNative: card.frame),
                              handle: display.interfaceRect(fromNative: handle.frame), bounds: bounds)
        // The card is not always the pushed app's: it followed the app used last. Ask who is in it.
        guard let owner = try hit(CGPoint(x: panes.card.midX, y: panes.card.midY)) else { return root }
        let rootPane = owner.pid == reader.rootPID ? panes.card : panes.other
        let otherPane = owner.pid == reader.rootPID ? panes.other : panes.card
        guard let rootPane else { return root }

        var apps = try elements(root).map { shifted($0, by: rootPane.origin) }
        let others = try reader.elements(iOSAttribute: onScreenApplications, of: springBoard, described: false)
            .filter { $0.isApplication && $0.pid != reader.rootPID && $0.pid != springBoard.pid }
        if let otherPane, others.count == 1, let json = try reader.applicationJSON(others[0]) {
            let other = try elements(json).map { shifted($0, by: otherPane.origin) }
            // One element of the added app must be where its moved frame says, or the app is left out.
            // The element's own process answers: an app's web content is another process.
            if let probe = firstElement(in: other, within: otherPane),
               try hit(CGPoint(x: probe.frame.midX, y: probe.frame.midY))?.pid == probe.pid {
                apps += other
            }
        }
        return try JSONSerialization.data(withJSONObject: apps, options: [.sortedKeys])
    }

    /// The card's pane and the pane across the handle from it, in interface coordinates. The other pane
    /// keeps the same gap to the handle and runs to the edge of the display.
    static func panes(card: CGRect, handle: CGRect, bounds: CGRect) -> (card: CGRect, other: CGRect?) {
        let other: CGRect
        if handle.width <= handle.height {
            // Side by side.
            if card.maxX <= handle.minX {
                let start = handle.maxX + (handle.minX - card.maxX)
                other = CGRect(x: start, y: card.minY, width: bounds.maxX - start, height: card.height)
            } else {
                other = CGRect(x: bounds.minX, y: card.minY,
                               width: handle.minX - (card.minX - handle.maxX) - bounds.minX, height: card.height)
            }
        } else if card.maxY <= handle.minY {
            let start = handle.maxY + (handle.minY - card.maxY)
            other = CGRect(x: card.minX, y: start, width: card.width, height: bounds.maxY - start)
        } else {
            other = CGRect(x: card.minX, y: bounds.minY, width: card.width,
                           height: handle.minY - (card.minY - handle.maxY) - bounds.minY)
        }
        return (card, other.width > 0 && other.height > 0 ? other : nil)
    }

    /// An application with its elements' frames moved by `offset`. The application's own frame, which
    /// the device reports as the whole display, stays.
    static func shifted(_ application: [String: Any], by offset: CGPoint) -> [String: Any] {
        guard offset != .zero, let children = application["children"] as? [[String: Any]] else { return application }
        func moved(_ element: [String: Any]) -> [String: Any] {
            var element = element
            if var frame = element["frame"] as? [String: Any], let x = (frame["x"] as? NSNumber)?.doubleValue,
               let y = (frame["y"] as? NSNumber)?.doubleValue {
                frame["x"] = x + Double(offset.x)
                frame["y"] = y + Double(offset.y)
                element["frame"] = frame
            }
            if let text = element["AXFrame"] as? String {
                element["AXFrame"] = NSStringFromRect(NSRectFromString(text).offsetBy(dx: offset.x, dy: offset.y))
            }
            if let children = element["children"] as? [[String: Any]] { element["children"] = children.map(moved) }
            return element
        }
        var application = application
        application["children"] = children.map(moved)
        return application
    }

    private static func elements(_ json: Data) throws -> [[String: Any]] {
        guard let elements = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
            throw CLIOutputFailure(code: "treeUnavailable", message: "The device accessibility tree was not a list of applications.")
        }
        return elements
    }

    /// The first descendant with a process and a frame inside `bounds`, depth first.
    private static func firstElement(in elements: [[String: Any]], within bounds: CGRect,
                                     depth: Int = 0) -> (frame: CGRect, pid: Int32)? {
        for element in elements {
            if depth > 0, let frame = element["frame"] as? [String: Any],
               let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
               let width = (frame["width"] as? NSNumber)?.doubleValue,
               let height = (frame["height"] as? NSNumber)?.doubleValue, width > 0, height > 0,
               let pid = (element["pid"] as? NSNumber)?.int32Value, pid > 0 {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                if bounds.contains(rect) { return (rect, pid) }
            }
            if let children = element["children"] as? [[String: Any]],
               let found = firstElement(in: children, within: bounds, depth: depth + 1) { return found }
        }
        return nil
    }
}
