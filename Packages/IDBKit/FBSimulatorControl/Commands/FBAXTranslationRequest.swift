/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

@_implementationOnly import AccessibilityPlatformTranslation
import CoreSimulator
import FBControlCore
import Foundation

/// A single accessibility translation request. Carries the per-request token,
/// the resolved CoreSimulator device + translator, and the synchronous XPC timeout. The `kind` selects how the root element is
/// obtained (the frontmost application or the element at a point) and how the
/// response is serialized.
///
/// Created and driven entirely from Swift in this module (the dispatcher, the
/// element handle, and the facade), so it is a plain Swift class.
final class FBAXTranslationRequest {

  /// What the request resolves and how it serializes.
  enum Kind {
    /// The frontmost application's element tree.
    case frontmostApplication
    /// The single element at a screen point.
    case point(CGPoint)
  }

  // Default timeout (in seconds) for synchronous accessibility XPC round-trips.
  // Healthy SpringBoard responses return well under 1s; 5s comfortably absorbs
  // scheduler jitter and slow-element edge cases while bounding the wedge condition
  // where the accessibility XPC service stalls and the caller would otherwise hang
  // indefinitely on a `DispatchGroup.wait`.
  private static let defaultRequestTimeoutSeconds: TimeInterval = 5.0

  let kind: Kind
  /// AX display used by every lookup in this request.
  let pointDisplayID: UInt32
  let displayContext: FBSimulatorHIDDisplayContext?
  let token: String
  var device: SimDevice?
  var translator: AXPTranslator?
  /// The dispatcher that routes this request's reads, set when it takes the request.
  weak var dispatcher: FBAXTranslationDispatcher?

  /// Per-request timeout (seconds) applied to each synchronous CoreSimulator
  /// accessibility XPC round-trip. `0` (or negative) is "wait nothing". There is
  /// no "wait forever" mode — a stalled XPC service never hangs the caller.
  // Only the isolated identity diagnostic attaches this bounded evidence owner.
  var identityRoutingRecorder: FBAXIdentityRoutingRecorder?
  var identityPointContextGate: FBAXPointContextGate?
  var opaquePointReadSuccess: FBAXOpaquePointReadSuccess?
  var identityRoutingSource = "unassigned"
  var semanticPressGate: FBAXPressGate?
  var semanticPressRequiresSuccessfulReads = false
  var acquisitionBudget: FBAXAcquisitionBudget?
  var requestTimeoutSeconds: TimeInterval

  init(kind: Kind, pointDisplayID: UInt32 = 0, displayContext: FBSimulatorHIDDisplayContext? = nil) {
    self.kind = kind
    self.pointDisplayID = pointDisplayID
    self.displayContext = displayContext
    self.token = UUID().uuidString
    self.requestTimeoutSeconds = Self.defaultRequestTimeoutSeconds
  }

  /// A fresh request of the same kind with a new token, used to retry after
  /// SpringBoard remediation.
  func cloneWithNewToken() -> FBAXTranslationRequest {
    FBAXTranslationRequest(kind: kind, pointDisplayID: pointDisplayID, displayContext: displayContext)
  }

  /// Resolves the root translation object for this request's kind.
  func perform(withTranslator translator: AXPTranslator) -> AXPTranslationObject? {
    switch kind {
    case .frontmostApplication:
      let frontmost = translator.frontmostApplication(withDisplayId: pointDisplayID, bridgeDelegateToken: token)
      // Under a bound operation this is the bound application, which split view can show in either half.
      guard FBAXBoundApplication.current != nil else { return frontmost }
      return resolvingBoundApplication(frontmost, translator: translator)
    case .point(let point):
      // A point's frames are placed as the bound application's are, so its half must be known first.
      if let binding = FBAXBoundApplication.current, !binding.isResolved {
        _ = resolvingBoundApplication(
          translator.frontmostApplication(withDisplayId: pointDisplayID, bridgeDelegateToken: token), translator: translator)
      }
      return translator.object(at: point, displayId: pointDisplayID, bridgeDelegateToken: token)
    }
  }

  /// Split view is looked up through a request of its own. This one can carry a gate that admits
  /// only the reads its operation declared, or one that stops the operation at the first read that
  /// finds nothing, and the lookups are neither.
  private func resolvingBoundApplication(_ frontmost: AXPTranslationObject?, translator: AXPTranslator) -> AXPTranslationObject? {
    guard let dispatcher else { return frontmost }
    let probe = FBAXTranslationRequest(kind: .frontmostApplication, pointDisplayID: pointDisplayID, displayContext: displayContext)
    probe.device = device
    probe.translator = translator
    probe.acquisitionBudget = acquisitionBudget
    probe.requestTimeoutSeconds = requestTimeoutSeconds
    dispatcher.pushRequest(probe)
    defer {
      dispatcher.popRequest(probe)
      frontmost?.bridgeDelegateToken = token
    }
    frontmost?.bridgeDelegateToken = probe.token
    return probe.boundApplication(for: frontmost, translator: translator)
  }

  /// Serializes the resolved element into a response: the frontmost application's tree,
  /// or the single element at a point.
  func run(_ element: FBAXPlatformElement, options: FBAccessibilityRequestOptions) throws -> FBAccessibilityElementsResponse {
    try Task.checkCancellation()
    switch kind {
    case .point:
      return try runPoint(element, options: options)
    case .frontmostApplication:
      return try runFrontmostApplication(element, options: options)
    }
  }

  // MARK: - Point

  private func runPoint(_ element: FBAXPlatformElement, options: FBAccessibilityRequestOptions) throws -> FBAccessibilityElementsResponse {
    var elements: Any = try FBSimulatorAccessibilitySerializer.formattedDescription(
      ofElement: element,
      token: token,
      nestedFormat: options.nestedFormat,
      keys: Self.serializerKeys(options),
      transform: pointFrameTransform(for: element)
    )
    if options.includeSplitViewApplications, readsWindowedDevice, let translator {
      elements = try movingToWindow(elements, keys: Self.serializerKeys(options), translator: translator)
    } else if options.includeSplitViewApplications, let translator, let displayContext, case .point(let native) = kind {
      // The request carries the panel-native point; the panes are in interface coordinates.
      let point = FBAXPanelFrameTransform(context: displayContext)?.logicalPoint(native) ?? native
      elements = try movingToSplitViewPane(elements, at: point,
        bounds: CGRect(origin: .zero, size: displayContext.logicalSize), translator: translator)
    }
    return FBAccessibilityElementsResponse(elements: elements)
  }

  // MARK: - Frontmost Application

  private func runFrontmostApplication(_ element: FBAXPlatformElement, options: FBAccessibilityRequestOptions) throws -> FBAccessibilityElementsResponse {
    // Selected requests use measured, oriented display points. An application's
    // AX root frame can retain portrait dimensions after its children rotate.
    let screenBounds: CGRect
    if let displayContext {
      screenBounds = CGRect(origin: .zero, size: displayContext.logicalSize)
    } else {
      // Preserve the legacy request contract when no selected context is supplied.
      screenBounds = element.axFrame()
    }
    let keys = Self.serializerKeys(options)
    var mainAppElements = try FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: element,
      token: token,
      nestedFormat: options.nestedFormat,
      keys: keys,
      panel: makePanelRead()
    )
    if options.includeSplitViewApplications, options.nestedFormat, readsWindowedDevice, let translator {
      mainAppElements = try mergingWindows(mainAppElements, root: element, keys: keys, translator: translator)
    } else if options.includeSplitViewApplications, options.nestedFormat, displayContext != nil, let translator {
      mainAppElements = try mergingSplitView(mainAppElements, root: element,
        bounds: screenBounds, keys: keys, translator: translator)
    }
    return FBAccessibilityElementsResponse(elements: mainAppElements)
  }

  /// An oriented point as the panel-native point the translator's hit test takes.
  func nativePoint(from point: CGPoint) throws -> CGPoint {
    guard let displayContext else { return point }
    return try displayContext.nativePoint(from: point)
  }

  // MARK: - Helpers

  /// A selected whole-tree read on a two-panel device leaves the other panel's SpringBoard
  /// windows and icons out; on a quarter-turned panel it orients native-oriented windows (#87).
  /// The AX display ID of a selected request is the active panel's screen ID; legacy requests use 0.
  /// The panel rules for an application read outside the frontmost one.
  func splitViewPanelRead() -> FBAXPanelRead? { makePanelRead() }

  private func makePanelRead() -> FBAXPanelRead? {
    guard pointDisplayID != 0 else { return nil }
    let filter = device.flatMap { FBAXInactivePanelWindowFilter(panels: FBAXIntegratedPanelCatalog.panels(for: $0),
      activeScreenID: pointDisplayID) }
    let transform = displayContext.flatMap(FBAXPanelFrameTransform.init(context:))
    guard let rules = FBAXPanelWindowRules(filter: filter, transform: transform) else { return nil }
    return FBAXPanelRead(rules: rules, activeDisplayID: pointDisplayID, processKey: processKey(transform))
  }

  private func processKey(_ transform: FBAXPanelFrameTransform?) -> FBAXNativeFrameProcesses.DisplayKey? {
    guard let transform, let device else { return nil }
    return .init(device: device.udid.uuidString, displayID: pointDisplayID, rotation: transform.rotation)
  }

  /// A point hit has no window ancestry. Its frames are oriented as its process's windows were
  /// in the last tree read on this display and rotation; without one, the frontmost
  /// application's windows are classified once when it is the hit's process. A process with
  /// panel windows of both kinds is judged by the hit itself (see
  /// `FBAXNativeFrameProcesses.hitIsNative`). One with neither, an app in half of split view or
  /// in an iPad window, reports frames from its own pane and is left alone, as is a process that
  /// was never classified.
  func pointFrameTransform(for element: FBAXPlatformElement) -> FBAXPanelFrameTransform? {
    guard pointDisplayID != 0, let transform = displayContext.flatMap(FBAXPanelFrameTransform.init(context:)),
          let key = processKey(transform)?.process(element.axTranslationPid), key.pid > 0 else {
      return nil
    }
    func judgedByHit() -> FBAXPanelFrameTransform? {
      guard case .point(let native) = kind else { return nil }
      element.axSetBridgeDelegateToken(token)
      return FBAXNativeFrameProcesses.hitIsNative(rawFrame: element.axReportedFrame(), nativePoint: native,
        transform: transform) ? transform : nil
    }
    func applied(to space: FBAXNativeFrameProcesses.Space) -> FBAXPanelFrameTransform? {
      switch space {
      case .native: return transform
      case .oriented, .neither: return nil
      case .both: return judgedByHit()
      }
    }
    if let space = FBAXNativeFrameProcesses.space(for: key) { return applied(to: space) }
    guard let translator,
          let root = translator.frontmostApplication(withDisplayId: pointDisplayID, bridgeDelegateToken: token),
          root.pid == key.pid,
          let application = translator.macPlatformElement(fromTranslation: root) as? FBAXPlatformElement else {
      return nil
    }
    root.bridgeDelegateToken = token
    application.axSetBridgeDelegateToken(token)
    let frames = FBAXElementAttributes(application, keys: [], includeChildren: true).children().map { child in
      child.axSetBridgeDelegateToken(token)
      return FBAXElementAttributes(child, keys: [], includeChildren: false).rawFrame()
    }
    // Just after boot the application can list no windows yet; that is no classification to keep.
    guard !frames.isEmpty else { return nil }
    let space = FBAXNativeFrameProcesses.classify(frames, transform: transform)
    FBAXNativeFrameProcesses.record(space, for: key)
    return applied(to: space)
  }

  // The keys to serialize, or an empty set when none were requested.
  private static func serializerKeys(_ options: FBAccessibilityRequestOptions) -> Set<FBAXKeys> {
    options.keys ?? []
  }
}

// Explicit optional-metadata mode. Legacy run(_:options:) remains unchanged.
extension FBAXTranslationRequest {
  func run(_ element: FBAXPlatformElement, options: FBAccessibilityRequestOptions,
    nativeIdentity: FBAXNativeIdentityCollector) throws -> FBAccessibilityElementsResponse {
    try Task.checkCancellation()
    switch kind {
    case .point:
      nativeIdentity.invalidate("pointSubtreeOnly")
      return FBAccessibilityElementsResponse(elements: try FBSimulatorAccessibilitySerializer.formattedDescription(
        ofElement: element, token: token, nestedFormat: options.nestedFormat, keys: Self.serializerKeys(options),
        nativeIdentity: nativeIdentity, transform: pointFrameTransform(for: element)))
    case .frontmostApplication:
      // Identity completeness is defined for the current recursive tree only.
      return FBAccessibilityElementsResponse(elements: try FBSimulatorAccessibilitySerializer.recursiveDescription(
        fromElement: element, token: token, nestedFormat: options.nestedFormat, keys: Self.serializerKeys(options),
        nativeIdentity: nativeIdentity, panel: makePanelRead()))
    }
  }
}
