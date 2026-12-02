/*
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

@_implementationOnly import AccessibilityPlatformTranslation
import Foundation

/// Split view on a simulator, read through the request's own translator. See `FBAXSplitView`.
extension FBAXTranslationRequest {
  struct SplitViewPanes {
    let leading: CGRect
    let trailing: CGRect
    let springBoard: AXPTranslationObject

    /// The pane a point of the interface is in.
    func pane(containing point: CGPoint) -> CGRect? {
      if leading.contains(point) { return leading }
      if trailing.contains(point) { return trailing }
      return nil
    }
  }

  /// The panes, in interface coordinates, or nil when the display shows no split view.
  func splitViewPanes(translator: AXPTranslator, bounds: CGRect) throws -> SplitViewPanes? {
    try Task.checkCancellation()
    // The middle of the dividing line is the handle's grabber, a separate element without the identifier.
    guard bounds.width > 0, bounds.height > 0,
          let handle = try splitViewHit(CGPoint(x: bounds.midX, y: bounds.height / 4), translator: translator),
          let handleElement = splitViewElement(handle, translator: translator),
          handleElement.axIdentifier() == FBAXSplitView.handleIdentifier,
          let springBoard = splitViewObjects(attribute: 41, parameter: nil, of: handle, translator: translator).first,
          springBoard.isApplicationElement, springBoard.pid == handle.pid else { return nil }
    let card = splitViewObjects(attribute: 63, parameter: FBAXSplitView.sceneCardAttribute, of: springBoard,
                                translator: translator).first
      .flatMap { splitViewElement($0, translator: translator) }
      .flatMap { $0.axIdentifier()?.hasPrefix(FBAXSplitView.cardPrefix) == true ? splitViewInterfaceFrame($0.axFrame()) : nil }
    let panes = FBAXSplitView.panes(handle: splitViewInterfaceFrame(handleElement.axFrame()), card: card, bounds: bounds)
    return SplitViewPanes(leading: panes.leading, trailing: panes.trailing, springBoard: springBoard)
  }

  /// The applications on screen in split view, the left one first, each with its frames moved to where
  /// its pane is. `main` unchanged with no split view.
  func mergingSplitView(_ main: [[String: Any]], root: FBAXPlatformElement, bounds: CGRect, keys: Set<FBAXKeys>,
                        translator: AXPTranslator) throws -> [[String: Any]] {
    let rootPID = root.axTranslationPid
    let panes = try splitViewPanes(translator: translator, bounds: bounds)
    // Where an app's own frames may start on screen: a pane's corner, or the screen's with no split view.
    let offsets = panes.map { [$0.leading.origin, $0.trailing.origin] } ?? [.zero]
    let main = try droppingUnreachableWindows(main, application: root, offsets: offsets, translator: translator)
    guard let panes else { return main }
    let applications = splitViewObjects(attribute: 63, parameter: FBAXSplitView.onScreenApplicationsAttribute,
                                        of: panes.springBoard, translator: translator)
      .filter { $0.isApplicationElement && $0.pid != panes.springBoard.pid }
    return try FBAXSplitView.arrange(frontmost: main, frontmostPID: rootPID, onScreen: applications.map(\.pid),
      springBoard: panes.springBoard.pid, panes: (panes.leading, panes.trailing),
      hit: { try self.splitViewHit($0, translator: translator)?.pid },
      read: { pid in
        guard let object = applications.first(where: { $0.pid == pid }) else { return nil }
        return try self.serializedApplication(object, keys: keys, translator: translator, panel: self.splitViewPanelRead(),
                                              offsets: offsets)
      })
  }

  /// Whether this request reads a panel of a device with two, which is where split view is.
  private var readsFoldingDevice: Bool {
    guard pointDisplayID != 0, let device else { return false }
    return FBAXIntegratedPanelCatalog.panels(for: device).count >= 2
  }

  /// Whether this request's display can show split view: a landscape panel of a device with two.
  private var displayCanSplit: Bool {
    guard let displayContext, displayContext.logicalSize.width > displayContext.logicalSize.height else { return false }
    return readsFoldingDevice
  }

  /// What a request for the frontmost application answers with under a bound operation (see
  /// `FBAXBoundApplication`): the bound application when split view shows it, in either half, and
  /// otherwise the frontmost one, which the caller then finds is not the process it wanted. The half
  /// the bound application is in is recorded for its frames.
  ///
  /// Measured on the iPhone Duo simulator (iOS 27.3): the frontmost application is the left half's app,
  /// and the right half's when the left shows the home screen. Whose half is whose comes from a lookup
  /// in the middle of each; when that settles nothing, a keyboard or another process being there, the
  /// frontmost application has the left half unless the home screen does.
  func boundApplication(for frontmost: AXPTranslationObject?, translator: AXPTranslator) -> AXPTranslationObject? {
    guard let binding = FBAXBoundApplication.current, let frontmost, frontmost.pid > 0 else { return frontmost }
    let bound = binding.bind(frontmost: frontmost.pid)
    if readsWindowedDevice { return boundWindow(for: frontmost, bound: bound, binding: binding, translator: translator) }
    guard displayCanSplit, let displayContext,
          let panes = try? splitViewPanes(translator: translator,
                                          bounds: CGRect(origin: .zero, size: displayContext.logicalSize)) else {
      binding.place(at: .zero, display: displayContext?.logicalSize ?? .zero, applications: [])
      // An app keeps the window it had in split view after split view has ended, and when the screen turns.
      if readsFoldingDevice, bound == frontmost.pid { leaveOutStaleWindows(of: frontmost, binding: binding, translator: translator) }
      return frontmost
    }
    let springBoard = panes.springBoard.pid
    let others = splitViewObjects(attribute: 63, parameter: FBAXSplitView.onScreenApplicationsAttribute,
                                  of: panes.springBoard, translator: translator)
      .filter { $0.isApplicationElement && $0.pid != springBoard && $0.pid != frontmost.pid }
    func owner(_ pane: CGRect) -> Int32? {
      (try? splitViewHit(CGPoint(x: pane.midX, y: pane.midY), translator: translator))??.pid
    }
    // Each half holds an app or the home screen, which is SpringBoard's.
    let home = panes.springBoard
    let placed = FBAXSplitView.halves(frontmost: frontmost.pid, other: others.first?.pid, springBoard: springBoard,
                                      inLeading: owner(panes.leading), inTrailing: owner(panes.trailing))
    let apps = [frontmost] + others.prefix(1)
    let leading = apps.first { $0.pid == placed.leading }, trailing = apps.first { $0.pid == placed.trailing }
    func half(_ object: AXPTranslationObject?, _ pane: CGRect, isLeading: Bool) -> FBAXBoundApplication.OnScreen {
      let shown = object ?? home
      // SpringBoard's own name is a single space.
      let name = binding.name(of: shown.pid) {
        let label = splitViewElement(shown, translator: translator)?.axLabel()?.trimmingCharacters(in: .whitespacesAndNewlines)
        return label?.isEmpty == false ? label : nil
      }
      return .init(pid: shown.pid, pane: pane, isLeading: isLeading, name: name, isHomeScreen: object == nil)
    }
    let applications = [half(leading, panes.leading, isLeading: true), half(trailing, panes.trailing, isLeading: false)]
    // The home screen's elements are SpringBoard's and are already where they are on the display.
    let shown = [leading, trailing].compactMap { $0 } + (applications.contains(where: \.isHomeScreen) ? [home] : [])
    let target = shown.first { $0.pid == bound }
    let origin = target.flatMap { target in applications.first { $0.pid == target.pid && !$0.isHomeScreen } }?.pane.origin ?? .zero
    binding.place(at: origin, display: displayContext.logicalSize, applications: applications)
    if let target, target.pid != springBoard { leaveOutStaleWindows(of: target, binding: binding, translator: translator) }
    return target ?? frontmost
  }

  /// The bound application on an iPad, where apps are windows (see `FBAXSplitView`): the frontmost
  /// application, or another that SpringBoard names as on screen, with the corner of its window recorded
  /// for its frames. Measured on the iPad Air simulator (iPadOS 27.3) with two windows tiled side by
  /// side: the frontmost application stays the one it was when the windows change sides, so the bound
  /// application can be in either window and need not be the frontmost.
  ///
  /// The frontmost application's window comes from the one scene card SpringBoard hands over. Any
  /// other's is among the cards in SpringBoard's own elements, which are walked for it once in an
  /// operation; the application is asked for afresh at every request.
  private func boundWindow(for frontmost: AXPTranslationObject, bound: Int32, binding: FBAXBoundApplication,
                           translator: AXPTranslator) -> AXPTranslationObject {
    let display = displayContext?.logicalSize ?? .zero
    func unplaced(_ object: AXPTranslationObject) -> AXPTranslationObject {
      binding.place(at: .zero, display: display, applications: [])
      return object
    }
    // The frontmost application with the whole screen is where its own frames say it is, and nothing
    // is looked up for it: a read of it costs what it did before windows were read. Turned to
    // landscape, an application's own frame can keep its upright size.
    if bound == frontmost.pid, display.width > 0, display.height > 0,
       let size = splitViewElement(frontmost, translator: translator)?.axFrame().size,
       (size.width >= display.width - 1 && size.height >= display.height - 1)
        || (size.width >= display.height - 1 && size.height >= display.width - 1) {
      return unplaced(frontmost)
    }
    guard let springBoard = try? springBoardApplication(translator: translator), springBoard.pid != frontmost.pid else {
      return unplaced(frontmost)
    }
    var target = frontmost
    if bound != frontmost.pid {
      // An application that is not on screen leaves the frontmost one, which the caller finds is not its process.
      guard let other = splitViewObjects(attribute: 63, parameter: FBAXSplitView.onScreenApplicationsAttribute,
                                         of: springBoard, translator: translator)
        .first(where: { $0.isApplicationElement && $0.pid == bound }) else { return unplaced(frontmost) }
      target = other
    }
    guard let root = splitViewElement(target, translator: translator) else { return unplaced(target) }
    let size = root.axFrame().size
    let label = root.axLabel()
    var origin = target.pid == frontmost.pid
      ? FBAXSplitView.windowOrigin(applicationLabel: label, size: size,
                                   cards: frontmostWindowCard(springBoard: springBoard, translator: translator))
      : nil
    if origin == nil {
      let cards = binding.windowCards { self.windowCards(springBoard: springBoard, translator: translator) }
      origin = FBAXSplitView.windowOrigin(applicationLabel: label, size: size, cards: cards)
    }
    binding.place(at: origin ?? .zero, display: display, applications: [])
    leaveOutStaleWindows(of: target, binding: binding, translator: translator)
    return target
  }

  /// Every scene card among SpringBoard's elements, found by identifier. A card's own elements are not read.
  private func windowCards(springBoard: AXPTranslationObject, translator: AXPTranslator) -> [FBAXSplitView.WindowCard] {
    guard let root = splitViewElement(springBoard, translator: translator) else { return [] }
    var cards: [FBAXSplitView.WindowCard] = []
    var visited = 0
    func visit(_ element: FBAXPlatformElement) {
      guard visited < FBAXSplitView.windowReadLimit else { return }
      visited += 1
      element.axSetBridgeDelegateToken(token)
      if element.axIdentifier()?.hasPrefix(FBAXSplitView.cardPrefix) == true, let label = element.axLabel() {
        cards.append((label, splitViewInterfaceFrame(element.axFrame())))
        return
      }
      element.axChildren().forEach(visit)
    }
    visit(root)
    return cards
  }

  /// Once in a bound operation, finds the windows the bound application keeps from before split view
  /// moved it (see `droppingUnreachableWindows`), which every later read of its children then leaves
  /// out. An operation that walks the app's elements for a control would otherwise find it twice.
  private func leaveOutStaleWindows(of application: AXPTranslationObject, binding: FBAXBoundApplication,
                                    translator: AXPTranslator) {
    guard binding.beginWindowCheck(), let root = splitViewElement(application, translator: translator) else { return }
    let windows = root.axChildren()
    guard windows.count >= 2 else { return }
    // A window counts once it holds ten elements; counting stops there.
    func count(_ element: FBAXPlatformElement, into total: inout Int) {
      guard total < 10 else { return }
      total += 1
      element.axSetBridgeDelegateToken(token)
      for child in element.axChildren() { count(child, into: &total) }
    }
    let sizeable = Set(windows.indices.filter { index in
      var total = 0
      count(windows[index], into: &total)
      return total >= 10
    })
    // The bound application's frames are already places on the display.
    guard sizeable.count >= 2,
          let stale = try? unreachableWindows(windows, sizeable: sizeable, offsets: [.zero], translator: translator) else { return }
    binding.leaveOut(windows: Set(stale.compactMap { windows[$0].axNativeIdentity() }))
  }

  /// A point read's element moved to where its pane is. `point` is the interface point that was read.
  func movingToSplitViewPane(_ elements: Any, at point: CGPoint, bounds: CGRect, translator: AXPTranslator) throws -> Any {
    guard let panes = try splitViewPanes(translator: translator, bounds: bounds),
          let pane = panes.pane(containing: point), pane.origin != .zero else { return elements }
    // A half that shows the home screen holds SpringBoard's own elements. Those are already where they
    // are on the display, but in the panel's native orientation: an icon looked up at (700, 330) in the
    // right half reported {248, 200, 87, 64}, which turned is {687, 248, 64, 87}.
    let pid = ((elements as? [[String: Any]])?.first ?? elements as? [String: Any])?["pid"] as? NSNumber
    if pid?.int32Value == panes.springBoard.pid {
      func placed(_ element: [String: Any]) -> [String: Any] {
        var element = element
        if let frame = FBAXSplitView.rect(element["frame"]) {
          let turned = splitViewInterfaceFrame(frame)
          element["frame"] = ["x": turned.minX, "y": turned.minY, "width": turned.width, "height": turned.height]
          if element["AXFrame"] != nil { element["AXFrame"] = NSStringFromRect(turned) }
        }
        if let children = element["children"] as? [[String: Any]] { element["children"] = children.map(placed) }
        return element
      }
      if let many = elements as? [[String: Any]] { return many.map(placed) }
      if let one = elements as? [String: Any] { return placed(one) }
      return elements
    }
    if let many = elements as? [[String: Any]] { return many.map { FBAXSplitView.moved($0, by: pane.origin) } }
    if let one = elements as? [String: Any] { return FBAXSplitView.moved(one, by: pane.origin) }
    return elements
  }

  // MARK: - Windowed apps on an iPad

  /// Whether this request reads an iPad, where apps are windows. See `FBAXSplitView`.
  ///
  /// Held upright an iPad is read through its default display, with no display context. Turned to
  /// landscape it is read through its measured display: measured on the iPad simulator (iPadOS 27.3), a
  /// point lookup there takes the panel's own portrait coordinates, and SpringBoard reports its
  /// elements, the scene cards among them, in the panel's own orientation, while apps report the
  /// interface's. With a display context SpringBoard's frames are turned and points are converted.
  var readsWindowedDevice: Bool {
    device?.deviceType?.identifier.contains("iPad") == true
  }

  /// The applications on screen on an iPad, the frontmost first, each with its frames moved to where
  /// its window is. `main` unchanged when nothing has moved or SpringBoard gives no card.
  func mergingWindows(_ main: [[String: Any]], root: FBAXPlatformElement, keys: Set<FBAXKeys>,
                      translator: AXPTranslator) throws -> [[String: Any]] {
    try Task.checkCancellation()
    let rootPID = root.axTranslationPid
    guard let springBoard = try springBoardApplication(translator: translator), springBoard.pid != rootPID else { return main }
    let others = splitViewObjects(attribute: 63, parameter: FBAXSplitView.onScreenApplicationsAttribute,
                                  of: springBoard, translator: translator)
      .filter { $0.isApplicationElement && $0.pid != springBoard.pid && $0.pid != rootPID }
    var cards = frontmostWindowCard(springBoard: springBoard, translator: translator)
    guard let springBoardElement = splitViewElement(springBoard, translator: translator) else { return main }
    let screen = displayContext?.logicalSize ?? springBoardElement.axFrame().size
    var trees: [[[String: Any]]] = [try droppingUnreachableWindows(main, application: root,
      offsets: [.zero] + cards.map(\.frame.origin), translator: translator)]
    var home: [[String: Any]]?
    if !others.isEmpty {
      // The one card SpringBoard hands over is the frontmost app's; the rest are in its tree.
      let tree = try FBSimulatorAccessibilitySerializer.recursiveDescription(
        fromElement: springBoardElement, token: token, nestedFormat: true, keys: keys, collector: nil,
        coverageGrid: nil, seenPids: nil, panel: splitViewPanelRead())
      home = tree
      cards += FBAXSplitView.windowCards(in: tree)
      for object in others {
        if let tree = try serializedApplication(object, keys: keys, translator: translator, panel: splitViewPanelRead(),
                                                offsets: cards.map(\.frame.origin)) { trees.append(tree) }
      }
    }
    let placed = try FBAXSplitView.placingWindows(trees, cards: cards, screen: screen,
      hit: { try self.splitViewHit($0, translator: translator)?.pid })
    guard !placed.frontmostPlaced else { return placed.applications }
    // The frontmost app has slid off the screen, which shows the home screen: that is what can be used.
    let springBoardTree = try home ?? FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: springBoardElement, token: token, nestedFormat: true, keys: keys, collector: nil,
      coverageGrid: nil, seenPids: nil, panel: splitViewPanelRead())
    return springBoardTree + placed.applications
  }

  /// A point read's element on an iPad, moved to where its app's window is.
  func movingToWindow(_ elements: Any, keys: Set<FBAXKeys>, translator: AXPTranslator) throws -> Any {
    // The request carries the point as the panel takes it; `splitViewHit` takes the interface's.
    guard case .point(let native) = kind,
          let object = try splitViewHit(displayContext.flatMap(FBAXPanelFrameTransform.init(context:))?.logicalPoint(native) ?? native,
                                        translator: translator),
          let application = splitViewObjects(attribute: 41, parameter: nil, of: object, translator: translator).first,
          application.isApplicationElement, let root = splitViewElement(application, translator: translator),
          let springBoard = try springBoardApplication(translator: translator), springBoard.pid != application.pid else {
      return elements
    }
    let size = root.axFrame().size
    let label = root.axLabel()
    var origin = FBAXSplitView.windowOrigin(applicationLabel: label, size: size,
      cards: frontmostWindowCard(springBoard: springBoard, translator: translator))
    if origin == nil, let element = splitViewElement(springBoard, translator: translator) {
      origin = FBAXSplitView.windowOrigin(applicationLabel: label, size: size,
        cards: FBAXSplitView.windowCards(in: try FBSimulatorAccessibilitySerializer.recursiveDescription(
          fromElement: element, token: token, nestedFormat: true, keys: keys, collector: nil,
          coverageGrid: nil, seenPids: nil, panel: splitViewPanelRead())))
    }
    guard let origin, origin != .zero else { return elements }
    if let many = elements as? [[String: Any]] { return many.map { FBAXSplitView.moved($0, by: origin) } }
    if let one = elements as? [String: Any] { return FBAXSplitView.moved(one, by: origin) }
    return elements
  }

  /// One of the applications SpringBoard names, serialized. An app that was launched beside another
  /// comes back with nothing in it until the simulator's accessibility has been prepared again; the
  /// caller sees the empty application and makes the prepared read.
  private func serializedApplication(_ object: AXPTranslationObject, keys: Set<FBAXKeys>, translator: AXPTranslator,
                                     panel: FBAXPanelRead?, offsets: [CGPoint] = []) throws -> [[String: Any]]? {
    guard let application = splitViewElement(object, translator: translator) else { return nil }
    let tree = try FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: application, token: token, nestedFormat: true, keys: keys, collector: collector,
      coverageGrid: nil, seenPids: nil, panel: panel)
    return offsets.isEmpty ? tree
      : try droppingUnreachableWindows(tree, application: application, offsets: offsets, translator: translator)
  }

  /// An application's tree without the windows that nothing on screen belongs to.
  ///
  /// Measured on the iPhone Duo simulator (iOS 27.3): when split view's halves are swapped, iOS makes a
  /// new scene for an app that supports several windows as it moves to the right half, and the app goes
  /// on listing the old scene's window. Reminders went from 142 elements to 218 to 294 over two swaps,
  /// every control listed once for each window at the same place, so a lookup by identifier found
  /// several. Only the live window answers a hit test, and the app lists the live scene's window before
  /// the old ones: after one, two and three swaps and after split view ended, the live window was
  /// first each time. So an old scene's window is one where lookups at its controls are answered by
  /// elements of a window listed before it and never by one of its own.
  ///
  /// A live window can fail a lookup for ordinary reasons, and must not be left out for it. Measured on
  /// the same simulator:
  /// - With the text menu showing (Select, Select All, AutoFill), the menu's window holds 26 to 36
  ///   elements, and a lookup at one of its labels answers the button the label is in, not the label.
  /// - A page scrolled under the keyboard has controls the keyboard answers for.
  /// - With PencilKit's tool options open, the tool picker's window covers the whole screen and answers
  ///   for every control of the app's main window, which is listed before it.
  ///
  /// So a window is kept as soon as a lookup at one of its controls answers any element of that window,
  /// controls being asked across the window and only where they are on screen. It is left out only when
  /// it was read whole and at least three lookups were answered by elements of windows listed before
  /// it (see `FBAXSplitView.isOldSceneWindow`); a lookup that finds nothing is no evidence. A window
  /// covered by one listed after it, as the main window is by the tool picker's, is kept. Nothing is
  /// asked unless the app has two or more windows of some size, and none is left out unless another
  /// was confirmed. `offsets` are where the app's own frames may start on screen.
  private func droppingUnreachableWindows(_ tree: [[String: Any]], application: FBAXPlatformElement, offsets: [CGPoint],
                                          translator: AXPTranslator) throws -> [[String: Any]] {
    func size(_ element: [String: Any]) -> Int {
      1 + (element["children"] as? [[String: Any]] ?? []).reduce(0) { $0 + size($1) }
    }
    guard var root = tree.first, tree.count == 1, let children = root["children"] as? [[String: Any]] else { return tree }
    let sizeable = Set(children.indices.filter { size(children[$0]) >= 10 })
    guard sizeable.count >= 2 else { return tree }
    application.axSetBridgeDelegateToken(token)
    let windows = application.axChildren()
    guard windows.count == children.count else { return tree }
    let dropped = try unreachableWindows(windows, sizeable: sizeable, offsets: offsets, translator: translator)
    guard !dropped.isEmpty else { return tree }
    root["children"] = children.indices.filter { !dropped.contains($0) }.map { children[$0] }
    return [root]
  }

  /// Which of an application's windows, of those with some size, are an old scene's (see
  /// `droppingUnreachableWindows` and `FBAXSplitView.isOldSceneWindow`). None unless another window
  /// was confirmed as on screen.
  private func unreachableWindows(_ windows: [FBAXPlatformElement], sizeable: Set<Int>, offsets: [CGPoint],
                                  translator: AXPTranslator) throws -> Set<Int> {
    let transform = displayContext.flatMap(FBAXPanelFrameTransform.init(context:))
    let screen = displayContext.map { CGRect(origin: .zero, size: $0.logicalSize) }
    var live: Set<Int> = []
    // A window none of whose looked-up controls answered for it, with what answered instead.
    var unanswered: [(index: Int, answers: [FBSimulatorAXNativeIdentity], readWhole: Bool)] = []
    for index in sizeable.sorted() {
      try Task.checkCancellation()
      let pid = windows[index].axTranslationPid
      // Every element of the window that was read, and what answered where its controls are.
      var members: Set<FBSimulatorAXNativeIdentity> = []
      var answers: [FBSimulatorAXNativeIdentity] = []
      var confirmed = false, visited = 0, controls = 0
      func visit(_ element: FBAXPlatformElement) throws {
        guard !confirmed, visited < FBAXSplitView.windowReadLimit else { return }
        visited += 1
        element.axSetBridgeDelegateToken(token)
        let identity = element.axNativeIdentity()
        if let identity {
          members.insert(identity)
          // The answer at an earlier control was this element, which lies over that control.
          if answers.contains(identity) { confirmed = true; return }
        }
        let below = element.axChildren()
        guard below.isEmpty else { return try below.forEach(visit) }
        let frame = element.axFrame()
        guard identity != nil, frame.width > 0, frame.height > 0 else { return }
        // An app's frames are the interface's; where a process reports the panel's own, the turned frame is tried too.
        let frames = [frame] + (transform.map { [$0.logicalFrame(frame)] } ?? [])
        let points = frames.flatMap { frame in offsets.map { CGPoint(x: frame.midX + $0.x, y: frame.midY + $0.y) } }
          .filter { screen?.contains($0) ?? true }
        guard !points.isEmpty else { return }
        defer { controls += 1 }
        guard FBAXSplitView.asksControl(controls) else { return }
        for point in points {
          // A point the display refuses is not an answer, and neither is a lookup that finds nothing.
          let hit: AXPTranslationObject?
          do { hit = try splitViewHit(point, translator: translator) } catch is CancellationError { throw CancellationError() } catch { continue }
          // Another process there, the other half's app or the home screen, says nothing about this window.
          guard let hit, hit.pid == pid, let answer = splitViewElement(hit, translator: translator)?.axNativeIdentity() else { continue }
          if members.contains(answer) { confirmed = true; return }
          answers.append(answer)
        }
      }
      try visit(windows[index])
      if confirmed { live.insert(index) }
      else { unanswered.append((index, answers, visited < FBAXSplitView.windowReadLimit)) }
    }
    guard !live.isEmpty else { return [] }
    // The elements of the windows listed before a window, read once and only when a window needs them.
    var read: [Int: Set<FBSimulatorAXNativeIdentity>] = [:]
    func elements(ofWindow index: Int) -> Set<FBSimulatorAXNativeIdentity> {
      if let known = read[index] { return known }
      var found: Set<FBSimulatorAXNativeIdentity> = []
      var visited = 0
      func visit(_ element: FBAXPlatformElement) {
        guard visited < FBAXSplitView.windowReadLimit else { return }
        visited += 1
        element.axSetBridgeDelegateToken(token)
        if let identity = element.axNativeIdentity() { found.insert(identity) }
        element.axChildren().forEach(visit)
      }
      visit(windows[index])
      read[index] = found
      return found
    }
    var old: Set<Int> = []
    for window in unanswered where window.readWhole && window.answers.count >= FBAXSplitView.oldSceneAnswers {
      try Task.checkCancellation()
      var fromEarlier = 0
      for answer in window.answers where (0..<window.index).contains(where: { elements(ofWindow: $0).contains(answer) }) {
        fromEarlier += 1
      }
      if FBAXSplitView.isOldSceneWindow(answersFromEarlierWindows: fromEarlier, readWhole: window.readWhole) {
        old.insert(window.index)
      }
    }
    return old
  }

  /// SpringBoard's application element, reached from the status bar, which is SpringBoard's. The clock
  /// is at the bar's left end; where an app was opened from another, a link back takes that place. A
  /// point between two items answers nothing.
  private func springBoardApplication(translator: AXPTranslator) throws -> AXPTranslationObject? {
    for point in [CGPoint(x: 36, y: 16), CGPoint(x: 24, y: 16), CGPoint(x: 60, y: 16), CGPoint(x: 150, y: 16)] {
      guard let object = try splitViewHit(point, translator: translator) else { continue }
      guard let application = splitViewObjects(attribute: 41, parameter: nil, of: object, translator: translator).first,
            application.isApplicationElement, application.pid == object.pid else { return nil }
      return application
    }
    return nil
  }

  /// The card SpringBoard gives for the frontmost app's scene.
  private func frontmostWindowCard(springBoard: AXPTranslationObject, translator: AXPTranslator) -> [FBAXSplitView.WindowCard] {
    splitViewObjects(attribute: 63, parameter: FBAXSplitView.sceneCardAttribute, of: springBoard, translator: translator)
      .compactMap { splitViewElement($0, translator: translator) }
      .compactMap { card -> FBAXSplitView.WindowCard? in
        guard card.axIdentifier()?.hasPrefix(FBAXSplitView.cardPrefix) == true, let label = card.axLabel() else { return nil }
        return (label, splitViewInterfaceFrame(card.axFrame()))
      }
  }

  private func splitViewHit(_ point: CGPoint, translator: AXPTranslator) throws -> AXPTranslationObject? {
    guard let object = translator.object(at: try nativePoint(from: point), displayId: pointDisplayID,
                                         bridgeDelegateToken: token), object.pid > 0 else { return nil }
    object.bridgeDelegateToken = token
    return object
  }

  private func splitViewElement(_ object: AXPTranslationObject, translator: AXPTranslator) -> FBAXPlatformElement? {
    object.bridgeDelegateToken = token
    guard let element = translator.macPlatformElement(fromTranslation: object) as? FBAXPlatformElement else { return nil }
    element.axSetBridgeDelegateToken(token)
    return element
  }

  private func splitViewObjects(attribute: UInt64, parameter: Int?, of object: AXPTranslationObject,
                                translator: AXPTranslator) -> [AXPTranslationObject] {
    guard let request = AXPTranslatorRequest.request(withTranslation: object) as? AXPTranslatorRequest else { return [] }
    request.requestType = 2
    request.attributeType = attribute
    request.clientType = 2
    if let parameter { request.parameters = ["parameter": NSNumber(value: parameter)] }
    guard let reply = translator.sendRequest(request) as? AXPTranslatorResponse, reply.error == 0 else { return [] }
    let found = (reply.resultData as? [AXPTranslationObject]) ?? (reply.resultData as? AXPTranslationObject).map { [$0] } ?? []
    found.forEach { $0.bridgeDelegateToken = token }
    return found
  }

  /// SpringBoard reports its elements in the panel's native orientation.
  private func splitViewInterfaceFrame(_ frame: CGRect) -> CGRect {
    displayContext.flatMap(FBAXPanelFrameTransform.init(context:))?.logicalFrame(frame) ?? frame
  }
}
