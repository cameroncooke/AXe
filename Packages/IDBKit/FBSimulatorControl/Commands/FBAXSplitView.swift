/*
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import Foundation

/// Two apps side by side, as an iPhone Duo's inner screen shows them in landscape.
///
/// Measured on an iPhone Duo and on its simulator, both on iOS 27.3:
/// - The frontmost application, and so a tree read, is the app in the left pane, whichever pane was
///   touched last or holds the keyboard. With no app in the left pane it is the right pane's.
/// - Each app reports frames in its own pane's coordinates, and the whole display as its application
///   frame. The left pane starts at the display's origin, so only the right pane's frames are wrong on
///   screen: 482 points too far left on the 951-point-wide display.
/// - SpringBoard owns the line between the panes. A hit test there returns its `splitview-handle`
///   element, except at the line's middle, where the handle's grabber is.
/// - SpringBoard's application element names the applications on screen (iOS attribute 1102) and a card
///   for one application's scene (1521), whose frame is that pane's rectangle. The card was the left
///   app's in one layout and the right app's, the one used last, in another, and there was none with
///   the home screen in the left half. So a hit test in the middle of each pane says whose it is.
/// - The handle's value is "Pinned" or "Not Pinned", and its custom actions arrange the panes:
///   "Full Screen <app>" and "Dismiss <app>" for each app, "Swap Positions", "Pin Apps" or "Unpin Apps",
///   "Switch Left" and "Switch Right" (which open an app switcher inside that half).
public enum FBAXSplitView {
  public static let handleIdentifier = "splitview-handle"
  public static let cardPrefix = "card:"
  /// The iOS accessibility attribute under which SpringBoard's application names the applications on screen.
  public static let onScreenApplicationsAttribute = 1102
  /// The iOS accessibility attribute under which SpringBoard's application gives one scene's card.
  public static let sceneCardAttribute = 1521

  /// The gap between a pane and the handle when no scene card gives it: 4 pixels on the iPhone Duo's
  /// inner display, which draws 3 pixels to a point.
  public static let measuredGap: CGFloat = 4.0 / 3.0

  /// The panes either side of the handle, the left (or upper) one first, in interface coordinates. A
  /// scene card, which SpringBoard gives when an app has its attention, is that app's pane exactly and
  /// supplies the gap between a pane and the handle. With a half showing the home screen there can be
  /// no card, and the measured gap is used.
  public static func panes(handle: CGRect, card: CGRect?, bounds: CGRect) -> (leading: CGRect, trailing: CGRect) {
    let sideBySide = handle.width <= handle.height
    var gap = measuredGap
    if let card {
      let measured = sideBySide
        ? (card.maxX <= handle.minX ? handle.minX - card.maxX : card.minX - handle.maxX)
        : (card.maxY <= handle.minY ? handle.minY - card.maxY : card.minY - handle.maxY)
      if measured >= 0, measured < 16 { gap = measured }
    }
    var leading: CGRect
    var trailing: CGRect
    if sideBySide {
      leading = CGRect(x: bounds.minX, y: bounds.minY, width: handle.minX - gap - bounds.minX, height: bounds.height)
      trailing = CGRect(x: handle.maxX + gap, y: bounds.minY, width: bounds.maxX - handle.maxX - gap, height: bounds.height)
      if let card { if card.midX < handle.midX { leading = card } else { trailing = card } }
    } else {
      leading = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: handle.minY - gap - bounds.minY)
      trailing = CGRect(x: bounds.minX, y: handle.maxY + gap, width: bounds.width, height: bounds.maxY - handle.maxY - gap)
      if let card { if card.midY < handle.midY { leading = card } else { trailing = card } }
    }
    return (leading, trailing)
  }

  /// Whether the frontmost application is in the leading pane. Its elements say where they are within
  /// their pane, so each of a few is looked up at that place in both panes, and the pane where the
  /// element's own process answers is the app's. Asking who is in the middle of a pane is not enough: on
  /// the device the middle of an app showing a web page belonged to the page's process, and the middle
  /// of the home screen to a widget's. When no element settles it, the home screen's half is taken to be
  /// SpringBoard's, and with nothing to go on the frontmost app is the leading pane's, as measured.
  public static func frontmostIsLeading(application: [[String: Any]], panes: (leading: CGRect, trailing: CGRect),
                                        springBoard: Int32, hit: (CGPoint) throws -> Int32?) rethrows -> Bool {
    var leading = 0
    var trailing = 0
    for probe in elements(in: application, within: CGRect(origin: .zero, size: panes.leading.size), limit: 3) {
      let centre = CGPoint(x: probe.frame.midX, y: probe.frame.midY)
      if try hit(CGPoint(x: centre.x + panes.leading.minX, y: centre.y + panes.leading.minY)) == probe.pid { leading += 1 }
      if try hit(CGPoint(x: centre.x + panes.trailing.minX, y: centre.y + panes.trailing.minY)) == probe.pid { trailing += 1 }
    }
    if leading != trailing { return leading > trailing }
    let inLeading = try hit(CGPoint(x: panes.leading.midX, y: panes.leading.midY))
    let inTrailing = try hit(CGPoint(x: panes.trailing.midX, y: panes.trailing.midY))
    if inLeading == springBoard, inTrailing != springBoard { return false }
    return true
  }

  /// The applications on screen in split view, the left (or upper) one first, each with its frames moved
  /// to where its pane is.
  ///
  /// `frontmost` is the tree a read already has, for the process `frontmostPID`; `onScreen` is the
  /// processes SpringBoard names as on screen, SpringBoard itself left out; `read` serializes another of
  /// them; `hit` gives the process at a point of the interface. An application joins the result only
  /// when one of its first few elements answers at its moved position, the frontmost one included: for a
  /// second or two after a half is sent home, the simulator's frontmost application, and SpringBoard's
  /// list, still held the app that had just left the screen. When none can be placed the frontmost tree
  /// is returned as it came.
  public static func arrange(frontmost: [[String: Any]], frontmostPID: Int32, onScreen: [Int32], springBoard: Int32,
                             panes: (leading: CGRect, trailing: CGRect), hit: (CGPoint) throws -> Int32?,
                             read: (Int32) throws -> [[String: Any]]?) rethrows -> [[String: Any]] {
    var placed: [(pane: CGRect, application: [[String: Any]])] = []
    func isFree(_ pane: CGRect) -> Bool { !placed.contains { $0.pane == pane } }
    func place(_ application: [[String: Any]]) throws {
      let leadingFree = isFree(panes.leading), trailingFree = isFree(panes.trailing)
      let pane: CGRect
      if leadingFree, trailingFree {
        pane = try frontmostIsLeading(application: application, panes: panes, springBoard: springBoard, hit: hit)
          ? panes.leading : panes.trailing
      } else if leadingFree {
        pane = panes.leading
      } else if trailingFree {
        pane = panes.trailing
      } else {
        return
      }
      let moved = application.map { shifted(application: $0, by: pane.origin) }
      // An application with nothing to look up is taken at its word.
      let probes = elements(in: moved, within: pane, limit: 3)
      guard try probes.isEmpty || probes.contains(where: {
        try hit(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) == $0.pid
      }) else { return }
      placed.append((pane, moved))
    }
    if onScreen.isEmpty || onScreen.contains(frontmostPID) { try place(frontmost) }
    for pid in onScreen where pid != frontmostPID && pid != springBoard {
      if let application = try read(pid) { try place(application) }
    }
    guard !placed.isEmpty else { return frontmost }
    return placed.sorted { ($0.pane.minX, $0.pane.minY) < ($1.pane.minX, $1.pane.minY) }.flatMap(\.application)
  }

  /// A serialized application with its elements' frames moved by `offset`. The application's own
  /// frame, which it reports as the whole display, stays.
  public static func shifted(application: [String: Any], by offset: CGPoint) -> [String: Any] {
    guard offset != .zero, let children = application["children"] as? [[String: Any]] else { return application }
    var application = application
    application["children"] = children.map { moved($0, by: offset) }
    return application
  }

  /// A serialized element with its frame and its descendants' moved by `offset`.
  public static func moved(_ element: [String: Any], by offset: CGPoint) -> [String: Any] {
    guard offset != .zero else { return element }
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
    if let children = element["children"] as? [[String: Any]] {
      element["children"] = children.map { moved($0, by: offset) }
    }
    return element
  }

  /// The first descendants with a process and a frame inside `bounds`, depth first, at most `limit`.
  public static func elements(in elements: [[String: Any]], within bounds: CGRect,
                              limit: Int) -> [(frame: CGRect, pid: Int32)] {
    var found: [(frame: CGRect, pid: Int32)] = []
    func visit(_ elements: [[String: Any]], depth: Int) {
      for element in elements where found.count < limit {
        if depth > 0, let frame = element["frame"] as? [String: Any],
           let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
           let width = (frame["width"] as? NSNumber)?.doubleValue,
           let height = (frame["height"] as? NSNumber)?.doubleValue, width > 0, height > 0,
           let pid = (element["pid"] as? NSNumber)?.int32Value, pid > 0 {
          let rect = CGRect(x: x, y: y, width: width, height: height)
          if bounds.contains(rect) { found.append((rect, pid)) }
        }
        if let children = element["children"] as? [[String: Any]] { visit(children, depth: depth + 1) }
      }
    }
    visit(elements, depth: 0)
    return found
  }

  /// The first descendant with a process and a frame inside `bounds`, depth first. It is where a moved
  /// application is checked: the element's own process must answer a hit test at its centre.
  public static func firstElement(in elements: [[String: Any]], within bounds: CGRect,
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
