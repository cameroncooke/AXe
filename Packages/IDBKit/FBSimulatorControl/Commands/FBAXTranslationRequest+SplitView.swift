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
        guard let object = applications.first(where: { $0.pid == pid }),
              let application = self.splitViewElement(object, translator: translator) else { return nil }
        return try FBSimulatorAccessibilitySerializer.recursiveDescription(
          fromElement: application, token: self.token, nestedFormat: true, keys: keys, collector: self.collector,
          coverageGrid: nil, seenPids: nil, panel: self.splitViewPanelRead())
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
