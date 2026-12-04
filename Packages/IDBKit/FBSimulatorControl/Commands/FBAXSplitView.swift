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
  /// Where the divider answers: a quarter of the way down the line between the halves. The middle of
  /// the line is the divider's grabber, a separate element without the identifier.
  public static func handlePoint(in size: CGSize) -> CGPoint { CGPoint(x: size.width / 2, y: size.height / 4) }
  /// The status bar's left end, which is SpringBoard's: the clock, or a link back to another app.
  public static let statusBarPoints = [CGPoint(x: 36, y: 16), CGPoint(x: 24, y: 16), CGPoint(x: 60, y: 16),
                                       CGPoint(x: 150, y: 16)]
  public static func isCard(_ identifier: String?) -> Bool { identifier?.hasPrefix(cardPrefix) == true }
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

  /// How many of a window's elements are read to decide whether it is an old scene's.
  public static let windowReadLimit = 600

  /// Whether the control with this place among a window's on-screen controls is looked up: the first
  /// four, then ever further apart, twelve in the first 145, so that a window whose first controls
  /// are under a keyboard or a menu is still asked about controls elsewhere.
  public static func asksControl(_ index: Int) -> Bool { [0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144].contains(index) }

  /// How many lookups at a window's controls must be answered from a window listed before it.
  public static let oldSceneAnswers = 3

  /// Whether a window none of whose looked-up controls answered for it is an old scene's window, kept
  /// in the app's list after split view moved the app (see `droppingUnreachableWindows`).
  ///
  /// It is only with evidence: the window was read whole, so an answer from outside it is known to be
  /// from outside, and at least three lookups were answered by elements of windows the app lists
  /// before it, where the live scene's window is.
  public static func isOldSceneWindow(answersFromEarlierWindows: Int, readWhole: Bool) -> Bool {
    readWhole && answersFromEarlierWindows >= oldSceneAnswers
  }

  /// Which process has each half, or nil for a half that shows the home screen.
  ///
  /// `frontmost` is the frontmost application's process, `other` the other application SpringBoard
  /// names as on screen, and `inLeading` and `inTrailing` the processes a lookup found in the middle of
  /// each half. The frontmost application is the left half's app, and the right half's when the left
  /// shows the home screen. A lookup that finds the frontmost application in one half only settles
  /// it; one that finds something else there, a keyboard or a web page's process, settles nothing,
  /// and the frontmost application then has the left half unless the home screen does.
  public static func halves(frontmost: Int32, other: Int32?, springBoard: Int32,
                            inLeading: Int32?, inTrailing: Int32?) -> (leading: Int32?, trailing: Int32?) {
    guard frontmost != springBoard else { return (nil, nil) }
    let frontmostIsTrailing = (inTrailing == frontmost && inLeading != frontmost)
      || (inLeading == springBoard && inTrailing != springBoard)
    return frontmostIsTrailing ? (other, frontmost) : (frontmost, other)
  }

  /// A frame an app in split view reported, as a place on the display: moved to its half's corner.
  /// The application's own frame, which it reports as the whole display, stays, as does a
  /// structural element's zero frame.
  public static func placed(_ frame: CGRect, inHalfAt origin: CGPoint, display: CGSize) -> CGRect {
    guard origin != .zero, frame != .zero, !(frame.origin == .zero && frame.size == display) else { return frame }
    return frame.offsetBy(dx: origin.x, dy: origin.y)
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
    /// The application moved into `pane`, or nil when none of its elements answers there. An
    /// application with nothing to look up is taken at its word.
    func verified(_ application: [[String: Any]], in pane: CGRect) throws -> [[String: Any]]? {
      let moved = application.map { shifted(application: $0, by: pane.origin) }
      let probes = elements(in: moved, within: pane, limit: 6)
      guard try probes.isEmpty || probes.contains(where: {
        try hit(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) == $0.pid
      }) else { return nil }
      return moved
    }
    func place(_ application: [[String: Any]], leadingFirst: Bool = false) throws {
      let leadingFree = isFree(panes.leading), trailingFree = isFree(panes.trailing)
      let pane: CGRect
      if leadingFree, trailingFree {
        // With two apps on screen the frontmost one is the left half's, and SpringBoard lists it first
        // (iPhone Duo, device and simulator, iOS 27.3). One lookup that answers there confirms it, in
        // place of the six that find the half; anything else takes the long way.
        if leadingFirst, !elements(in: application, within: CGRect(origin: .zero, size: panes.leading.size), limit: 1).isEmpty,
           let moved = try verified(application, in: panes.leading) {
          placed.append((panes.leading, moved))
          return
        }
        pane = try frontmostIsLeading(application: application, panes: panes, springBoard: springBoard, hit: hit)
          ? panes.leading : panes.trailing
      } else if leadingFree {
        pane = panes.leading
      } else if trailingFree {
        pane = panes.trailing
      } else {
        return
      }
      guard let moved = try verified(application, in: pane) else { return }
      placed.append((pane, moved))
    }
    let apps = onScreen.filter { $0 != springBoard }
    if onScreen.isEmpty || onScreen.contains(frontmostPID) {
      try place(frontmost, leadingFirst: apps.count >= 2 && apps.first == frontmostPID)
    }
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
  /// Elements without children come first, and no place twice. A container's middle can be an empty
  /// place between its children, and nothing answers a hit test there: on the simulator an app whose
  /// page had scrolled left a gap in the middle of its pane, and its three outermost groups, which all
  /// fill the pane, were the only elements asked.
  public static func elements(in elements: [[String: Any]], within bounds: CGRect,
                              limit: Int) -> [(frame: CGRect, pid: Int32)] {
    var leaves: [(frame: CGRect, pid: Int32)] = []
    var containers: [(frame: CGRect, pid: Int32)] = []
    func visit(_ elements: [[String: Any]], depth: Int) {
      for element in elements where leaves.count < limit {
        let children = element["children"] as? [[String: Any]] ?? []
        if depth > 0, let rect = rect(element["frame"]), rect.width > 0, rect.height > 0,
           let pid = (element["pid"] as? NSNumber)?.int32Value, pid > 0 {
          if bounds.contains(rect), !(leaves + containers).contains(where: { $0.frame == rect }) {
            if children.isEmpty { leaves.append((rect, pid)) } else if containers.count < limit { containers.append((rect, pid)) }
          }
        }
        visit(children, depth: depth + 1)
      }
    }
    visit(elements, depth: 0)
    return Array((leaves + containers).prefix(limit))
  }
}

// MARK: - Windowed apps on an iPad

/// Measured on the iPad simulator (iPadOS 27.3, "Windowed Apps", its default): an app is a window that
/// can sit anywhere on screen, and it reports its frames from its own window's corner, with the window's
/// size as its application frame. A window 442 by 760 points whose corner was at (189, 153) gave a
/// button at (24, 248) that was on screen at (213, 401). SpringBoard's scene card for the app
/// (`sceneCardAttribute`, identifier `card:<bundle>:sceneID:...`, labelled with the app's name) has the
/// window's rectangle on screen as its frame.
extension FBAXSplitView {
  /// A scene card: the app it is for, by name, and its window's rectangle on screen.
  public typealias WindowCard = (application: String, frame: CGRect)

  /// The scene cards in SpringBoard's serialized tree.
  public static func windowCards(in springBoard: [[String: Any]]) -> [WindowCard] {
    var found: [WindowCard] = []
    func visit(_ elements: [[String: Any]]) {
      for element in elements {
        if (element["AXUniqueId"] as? String)?.hasPrefix(cardPrefix) == true,
           let label = element["AXLabel"] as? String, let frame = rect(element["frame"]) {
          found.append((label, frame))
        }
        if let children = element["children"] as? [[String: Any]] { visit(children) }
      }
    }
    visit(springBoard)
    return found
  }

  /// Where an app's window starts on screen: the corner of the card that has the app's name and its
  /// window's size. Nil with no such card, as when every app has the whole screen.
  public static func windowOrigin(applicationLabel: String?, size: CGSize, cards: [WindowCard]) -> CGPoint? {
    guard let applicationLabel, size.width > 0, size.height > 0,
          let card = cards.first(where: { $0.application == applicationLabel
            && abs($0.frame.width - size.width) < 1 && abs($0.frame.height - size.height) < 1 }) else { return nil }
    // Less than a point is rounding, not a move.
    return CGPoint(x: abs(card.frame.minX) < 1 ? 0 : card.frame.minX, y: abs(card.frame.minY) < 1 ? 0 : card.frame.minY)
  }

  /// Whether the app's window has been set aside: its cards are all drawn at another size than the
  /// window's. After "Left" or "Right" with no second window, iPadOS shrinks the window to three
  /// quarters and slides it off the side, a strip 42 points wide left showing, and shows the home screen
  /// so that another app can be chosen. The app goes on reporting its frames as if it had its tiled place.
  ///
  /// An app whose card has the whole screen is on screen whatever size it reports. Measured on the
  /// iPad Air simulator (iOS 27.3): an app that opens a smaller window of its own, 656 by 944 points
  /// at (82, 118), reports a frame of 738 by 1062 while its card is the screen's 820 by 1180.
  public static func windowIsAside(applicationLabel: String?, size: CGSize, cards: [WindowCard], screen: CGSize) -> Bool {
    guard let applicationLabel, size.width > 0, size.height > 0 else { return false }
    let own = cards.filter { $0.application == applicationLabel }
    let fillsScreen = own.contains {
      abs($0.frame.minX) < 1 && abs($0.frame.minY) < 1 && $0.frame.width >= screen.width - 1 && $0.frame.height >= screen.height - 1
    }
    return !own.isEmpty && !fillsScreen
      && !own.contains { abs($0.frame.width - size.width) < 1 && abs($0.frame.height - size.height) < 1 }
  }

  /// The applications on screen, each moved to where its window is, application frame included. An app
  /// with no card stays as it came.
  ///
  /// An app whose window has been set aside (`windowIsAside`) is left out, and so is one whose window
  /// is smaller than the screen and none of whose controls answers a hit test where the card puts it.
  /// `frontmostPlaced` is false when the first app was left out. A window that has the whole screen is
  /// never checked or left out.
  public static func placingWindows(_ applications: [[[String: Any]]], cards: [WindowCard], screen: CGSize,
                                    hit: (CGPoint) throws -> Int32?) rethrows
    -> (applications: [[String: Any]], frontmostPlaced: Bool) {
    var placed: [[String: Any]] = []
    var frontmostPlaced = true
    for (index, application) in applications.enumerated() {
      guard let root = application.first, let frame = rect(root["frame"]) else {
        placed += application
        continue
      }
      if windowIsAside(applicationLabel: root["AXLabel"] as? String, size: frame.size, cards: cards, screen: screen) {
        if index == 0 { frontmostPlaced = false }
        continue
      }
      guard let origin = windowOrigin(applicationLabel: root["AXLabel"] as? String, size: frame.size, cards: cards) else {
        placed += application
        continue
      }
      let fillsScreen = origin == .zero && frame.width >= screen.width - 1 && frame.height >= screen.height - 1
      let moved = origin == .zero ? application : application.map { self.moved($0, by: origin) }
      if !fillsScreen {
        let window = CGRect(origin: origin, size: frame.size).intersection(CGRect(origin: .zero, size: screen))
        let probes = elements(in: moved, within: window, limit: 6)
        guard try probes.isEmpty || probes.contains(where: {
          try hit(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) == $0.pid
        }) else {
          if index == 0 { frontmostPlaced = false }
          continue
        }
      }
      placed += moved
    }
    return (placed, frontmostPlaced)
  }

  /// A serialized `frame` dictionary as a rectangle.
  public static func rect(_ value: Any?) -> CGRect? {
    guard let frame = value as? [String: Any], let x = (frame["x"] as? NSNumber)?.doubleValue,
          let y = (frame["y"] as? NSNumber)?.doubleValue, let width = (frame["width"] as? NSNumber)?.doubleValue,
          let height = (frame["height"] as? NSNumber)?.doubleValue else { return nil }
    return CGRect(x: x, y: y, width: width, height: height)
  }
}
