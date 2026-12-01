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
  func mergingSplitView(_ main: [[String: Any]], rootPID: pid_t, bounds: CGRect, keys: Set<FBAXKeys>,
                        translator: AXPTranslator) throws -> [[String: Any]] {
    guard let panes = try splitViewPanes(translator: translator, bounds: bounds) else { return main }
    let applications = splitViewObjects(attribute: 63, parameter: FBAXSplitView.onScreenApplicationsAttribute,
                                        of: panes.springBoard, translator: translator)
      .filter { $0.isApplicationElement && $0.pid != panes.springBoard.pid }
    return try FBAXSplitView.arrange(frontmost: main, frontmostPID: rootPID, onScreen: applications.map(\.pid),
      springBoard: panes.springBoard.pid, panes: (panes.leading, panes.trailing),
      hit: { try self.splitViewHit($0, translator: translator)?.pid },
      read: { pid in
        guard let object = applications.first(where: { $0.pid == pid }) else { return nil }
        return try self.serializedApplication(object, keys: keys, translator: translator, panel: self.splitViewPanelRead())
      })
  }

  /// A point read's element moved to where its pane is. `point` is the interface point that was read.
  func movingToSplitViewPane(_ elements: Any, at point: CGPoint, bounds: CGRect, translator: AXPTranslator) throws -> Any {
    guard let pane = try splitViewPanes(translator: translator, bounds: bounds)?.pane(containing: point),
          pane.origin != .zero else { return elements }
    if let many = elements as? [[String: Any]] { return many.map { FBAXSplitView.moved($0, by: pane.origin) } }
    if let one = elements as? [String: Any] { return FBAXSplitView.moved(one, by: pane.origin) }
    return elements
  }

  // MARK: - Windowed apps on an iPad

  /// Whether this request reads an iPad, where apps are windows. See `FBAXSplitView`.
  var readsWindowedDevice: Bool {
    displayContext == nil && device?.deviceType?.identifier.contains("iPad") == true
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
    let screen = springBoardElement.axFrame().size
    var trees: [[[String: Any]]] = [main]
    var home: [[String: Any]]?
    if !others.isEmpty {
      // The one card SpringBoard hands over is the frontmost app's; the rest are in its tree.
      let tree = try FBSimulatorAccessibilitySerializer.recursiveDescription(
        fromElement: springBoardElement, token: token, nestedFormat: true, keys: keys, collector: nil,
        coverageGrid: nil, seenPids: nil, panel: nil)
      home = tree
      cards += FBAXSplitView.windowCards(in: tree)
      for object in others {
        if let tree = try serializedApplication(object, keys: keys, translator: translator, panel: nil) { trees.append(tree) }
      }
    }
    let placed = try FBAXSplitView.placingWindows(trees, cards: cards, screen: screen,
      hit: { try self.splitViewHit($0, translator: translator)?.pid })
    guard !placed.frontmostPlaced else { return placed.applications }
    // The frontmost app has slid off the screen, which shows the home screen: that is what can be used.
    let springBoardTree = try home ?? FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: springBoardElement, token: token, nestedFormat: true, keys: keys, collector: nil,
      coverageGrid: nil, seenPids: nil, panel: nil)
    return springBoardTree + placed.applications
  }

  /// A point read's element on an iPad, moved to where its app's window is.
  func movingToWindow(_ elements: Any, keys: Set<FBAXKeys>, translator: AXPTranslator) throws -> Any {
    guard case .point(let point) = kind, let object = try splitViewHit(point, translator: translator),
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
          coverageGrid: nil, seenPids: nil, panel: nil)))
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
                                     panel: FBAXPanelRead?) throws -> [[String: Any]]? {
    guard let application = splitViewElement(object, translator: translator) else { return nil }
    return try FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: application, token: token, nestedFormat: true, keys: keys, collector: collector,
      coverageGrid: nil, seenPids: nil, panel: panel)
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
        return (label, card.axFrame())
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
