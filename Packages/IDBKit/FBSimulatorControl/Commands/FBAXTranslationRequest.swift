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
/// the resolved CoreSimulator device + translator, the profiling collector, and
/// the synchronous XPC timeout. The `kind` selects how the root element is
/// obtained (the frontmost application or the element at a point) and how the
/// response is serialized.
///
/// Created and driven entirely from Swift in this module (the dispatcher, the
/// element handle, and the facade), so it is a plain Swift class.
final class FBAXTranslationRequest {

  /// What the request resolves and how it serializes.
  enum Kind {
    /// The frontmost application's element tree, with frame-coverage calculation
    /// and remote (separate-process) content discovery.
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
  /// AX display used by every lookup in this request, including remote grid hits.
  let pointDisplayID: UInt32
  let displayContext: FBSimulatorHIDDisplayContext?
  let token: String
  var device: SimDevice?
  var collector: FBAccessibilityProfilingCollector?
  var logger: FBControlCoreLogger?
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

  /// Serializes the resolved element into a response. The frontmost-application
  /// path additionally computes frame coverage and merges remote (separate-process)
  /// content; the point path is a single-element description.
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
    let serializationStart = CFAbsoluteTimeGetCurrent()
    var elements: Any = try FBSimulatorAccessibilitySerializer.formattedDescription(
      ofElement: element,
      token: token,
      nestedFormat: options.nestedFormat,
      keys: Self.serializerKeys(options),
      collector: collector,
      coverageGrid: nil,
      transform: pointFrameTransform(for: element)
    )
    if options.includeSplitViewApplications, let translator, let displayContext, case .point(let native) = kind {
      // The request carries the panel-native point; the panes are in interface coordinates.
      let point = FBAXPanelFrameTransform(context: displayContext)?.logicalPoint(native) ?? native
      elements = try movingToSplitViewPane(elements, at: point,
        bounds: CGRect(origin: .zero, size: displayContext.logicalSize), translator: translator)
    } else if options.includeSplitViewApplications, readsWindowedDevice, let translator {
      elements = try movingToWindow(elements, keys: Self.serializerKeys(options), translator: translator)
    }
    return buildResponse(elements: elements, serializationStart: serializationStart, frameCoverage: nil, additionalFrameCoverage: nil)
  }

  // MARK: - Frontmost Application

  private func runFrontmostApplication(_ element: FBAXPlatformElement, options: FBAccessibilityRequestOptions) throws -> FBAccessibilityElementsResponse {
    // Selected requests use measured, oriented display points. An application's
    // AX root frame can retain portrait dimensions after its children rotate.
    // Keep element frames unchanged; only the coverage and default grid use this.
    let screenBounds: CGRect
    if let displayContext {
      screenBounds = CGRect(origin: .zero, size: displayContext.logicalSize)
    } else {
      // Preserve the legacy request contract when no selected context is supplied.
      screenBounds = element.axFrame()
    }

    // Coverage grid (populated during traversal) when requested.
    let grid: FBAccessibilityCoverageGrid? = options.collectFrameCoverage ? FBAccessibilityCoverageGrid(screenBounds: screenBounds) : nil

    // PIDs seen during traversal, for dedup during remote-content discovery.
    let seenPids = SeenPIDs()

    let keys = Self.serializerKeys(options)
    let serializationStart = CFAbsoluteTimeGetCurrent()

    // Serialize, passing the grid to be populated during traversal.
    var mainAppElements = try FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: element,
      token: token,
      nestedFormat: options.nestedFormat,
      keys: keys,
      collector: collector,
      coverageGrid: grid,
      seenPids: seenPids,
      panel: makePanelRead()
    )
    if options.includeSplitViewApplications, options.nestedFormat, displayContext != nil, let translator {
      mainAppElements = try mergingSplitView(mainAppElements, root: element,
        bounds: screenBounds, keys: keys, translator: translator)
    } else if options.includeSplitViewApplications, options.nestedFormat, readsWindowedDevice, let translator {
      mainAppElements = try mergingWindows(mainAppElements, root: element, keys: keys, translator: translator)
    }

    // Base coverage after the main traversal.
    var frameCoverage: Double?
    if let grid {
      let baseCoverage = grid.coverageRatio()
      if baseCoverage >= 0 {
        frameCoverage = Double(baseCoverage)
      }
    }

    // Remote content fetching (only when requested and a translator is present).
    guard let remoteOptions = options.remoteContentOptions, let translator else {
      return buildResponse(elements: mainAppElements, serializationStart: serializationStart, frameCoverage: frameCoverage, additionalFrameCoverage: nil)
    }

    let frontmostPid = element.axTranslationPid
    return try processRemoteContent(
      mainAppElements: mainAppElements,
      nestedFormat: options.nestedFormat,
      screenBounds: screenBounds,
      frontmostPid: frontmostPid,
      seenPids: seenPids,
      coverageGrid: grid,
      frameCoverage: frameCoverage,
      serializationStart: serializationStart,
      keys: keys,
      remoteOptions: remoteOptions,
      translator: translator
    )
  }

  // MARK: Remote content

  // Discover remote elements via grid-based hit-testing, skipping PIDs already
  // seen in the main traversal. Returns the discovered element dictionaries.
  private func discoverRemoteElements(
    screenBounds: CGRect,
    frontmostPid: pid_t,
    seenPids: SeenPIDs,
    coverageGrid: FBAccessibilityCoverageGrid?,
    keys: Set<FBAXKeys>,
    remoteOptions: FBAccessibilityRemoteContentOptions,
    translator: AXPTranslator
  ) throws -> [[String: Any]] {
    var discoveredElements: [[String: Any]] = []
    var discoveredFrames = Set<String>()

    // Always include AXFrame for hit-tested elements (needed for nesting and coverage).
    var keysWithFrame = keys
    keysWithFrame.insert(.frame)

    let stepSize = remoteOptions.gridStepSize > 0 ? remoteOptions.gridStepSize : 50.0
    let region = remoteOptions.region.isNull ? screenBounds : remoteOptions.region
    let maxPoints = remoteOptions.maxPoints
    var pointCount: UInt = 0

    var y = stepSize
    while y < region.size.height - stepSize {
      var x = stepSize
      while x < region.size.width - stepSize {
        try Task.checkCancellation()
        if maxPoints > 0, pointCount >= maxPoints {
          break
        }

        let point = CGPoint(x: region.origin.x + x, y: region.origin.y + y)

        // Skip points already covered by native accessibility elements.
        if let coverageGrid, coverageGrid.isFilled(at: point) {
          x += stepSize
          continue
        }

        pointCount += 1

        let nativePoint = try nativePoint(from: point)
        guard let hitTranslation = translator.object(at: nativePoint, displayId: pointDisplayID, bridgeDelegateToken: token) else {
          x += stepSize
          continue
        }
        hitTranslation.bridgeDelegateToken = token
        let hitPid = hitTranslation.pid

        // Skip PIDs already seen in the main traversal, and the frontmost app itself.
        if seenPids.contains(hitPid) || hitPid <= 0 || hitPid == frontmostPid {
          x += stepSize
          continue
        }

        guard let hitElement = translator.macPlatformElement(fromTranslation: hitTranslation) as? FBAXPlatformElement else {
          x += stepSize
          continue
        }

        try Task.checkCancellation()
        let hitFrame = hitElement.axFrame()
        let hitFrameKey = "\(hitFrame.origin.x),\(hitFrame.origin.y),\(hitFrame.size.width),\(hitFrame.size.height)"
        if discoveredFrames.contains(hitFrameKey) {
          x += stepSize
          continue
        }
        discoveredFrames.insert(hitFrameKey)

        coverageGrid?.markFilled(with: hitFrame)

        let elemDict = try FBSimulatorAccessibilitySerializer.accessibilityDictionary(
          forElement: hitElement,
          token: token,
          keys: keysWithFrame,
          collector: collector,
          coverageGrid: nil, // already marked above
          seenPids: nil, // already filtered
          discoveryMethod: "point_grid"
        )
        discoveredElements.append(elemDict)

        x += stepSize
      }
      if maxPoints > 0, pointCount >= maxPoints {
        break
      }
      y += stepSize
    }

    return discoveredElements
  }

  // Process remote-content discovery and merge with the main elements.
  private func processRemoteContent(
    mainAppElements: [[String: Any]],
    nestedFormat: Bool,
    screenBounds: CGRect,
    frontmostPid: pid_t,
    seenPids: SeenPIDs,
    coverageGrid: FBAccessibilityCoverageGrid?,
    frameCoverage: Double?,
    serializationStart: CFAbsoluteTime,
    keys: Set<FBAXKeys>,
    remoteOptions: FBAccessibilityRemoteContentOptions,
    translator: AXPTranslator
  ) throws -> FBAccessibilityElementsResponse {
    let coverageBefore = coverageGrid?.coverageRatio() ?? 0

    let discoveredElements = try discoverRemoteElements(
      screenBounds: screenBounds,
      frontmostPid: frontmostPid,
      seenPids: seenPids,
      coverageGrid: coverageGrid,
      keys: keys,
      remoteOptions: remoteOptions,
      translator: translator
    )

    var additionalFrameCoverage: Double?
    if let coverageGrid, !discoveredElements.isEmpty {
      let additionalCoverage = coverageGrid.coverageRatio() - coverageBefore
      if additionalCoverage > 0 {
        additionalFrameCoverage = Double(additionalCoverage)
      }
    }

    var elements = mainAppElements
    if !discoveredElements.isEmpty {
      if nestedFormat, var applicationElement = elements.first {
        // Append to the root Application element's children (nested format).
        var children = applicationElement["children"] as? [[String: Any]] ?? []
        children.append(contentsOf: discoveredElements)
        applicationElement["children"] = children
        elements[0] = applicationElement
      } else {
        // Append to the flat array.
        elements.append(contentsOf: discoveredElements)
      }
    }

    return buildResponse(elements: elements, serializationStart: serializationStart, frameCoverage: frameCoverage, additionalFrameCoverage: additionalFrameCoverage)
  }

  /// Remote grid points use the same oriented-to-native transform as explicit point queries.
  func nativePoint(from point: CGPoint) throws -> CGPoint {
    guard let displayContext else { return point }
    let normalized = try displayContext.normalizedPoint(from: point)
    return CGPoint(x: normalized.x * displayContext.nativePixelSize.width / displayContext.scale,
                   y: normalized.y * displayContext.nativePixelSize.height / displayContext.scale)
  }

  // MARK: - Helpers

  // Builds the response, finalizing profiling timing — the Swift equivalent of the
  // old `FBAccessibilityElementsResponse (ResponseBuilder)` ObjC category.
  private func buildResponse(
    elements: Any,
    serializationStart: CFAbsoluteTime,
    frameCoverage: Double?,
    additionalFrameCoverage: Double?
  ) -> FBAccessibilityElementsResponse {
    let serializationDuration = CFAbsoluteTimeGetCurrent() - serializationStart
    let profilingData = collector?.finalize(withSerializationDuration: serializationDuration)
    return FBAccessibilityElementsResponse(
      elements: elements,
      profilingData: profilingData,
      frameCoverage: frameCoverage,
      additionalFrameCoverage: additionalFrameCoverage
    )
  }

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
  /// application's windows are classified once when it is the hit's process.
  func pointFrameTransform(for element: FBAXPlatformElement) -> FBAXPanelFrameTransform? {
    guard pointDisplayID != 0, let transform = displayContext.flatMap(FBAXPanelFrameTransform.init(context:)),
          let key = processKey(transform)?.process(element.axTranslationPid), key.pid > 0 else {
      return nil
    }
    if let space = FBAXNativeFrameProcesses.space(for: key) { return space == .native ? transform : nil }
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
    return space == .native ? transform : nil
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
    let started = CFAbsoluteTimeGetCurrent()
    let elements: Any
    switch kind {
    case .point:
      nativeIdentity.invalidate("pointSubtreeOnly")
      elements = try FBSimulatorAccessibilitySerializer.formattedDescription(ofElement: element,
        token: token, nestedFormat: options.nestedFormat, keys: Self.serializerKeys(options),
        collector: collector, coverageGrid: nil, nativeIdentity: nativeIdentity,
        transform: pointFrameTransform(for: element))
    case .frontmostApplication:
      // Identity completeness is defined for the current recursive tree only.
      // Preserve the existing semantic remote-content behavior if requested.
      if options.remoteContentOptions != nil {
        nativeIdentity.invalidate("remoteDiscoveryUnsupported")
        return try run(element, options: options)
      }
      let bounds = displayContext.map { CGRect(origin: .zero, size: $0.logicalSize) } ?? element.axFrame()
      let grid = options.collectFrameCoverage ? FBAccessibilityCoverageGrid(screenBounds: bounds) : nil
      let values = try FBSimulatorAccessibilitySerializer.recursiveDescription(fromElement: element,
        token: token, nestedFormat: options.nestedFormat, keys: Self.serializerKeys(options),
        collector: collector, coverageGrid: grid, seenPids: SeenPIDs(), nativeIdentity: nativeIdentity,
        panel: makePanelRead())
      let coverage = grid.map { $0.coverageRatio() }.flatMap { $0 >= 0 ? Double($0) : nil }
      return buildResponse(elements: values, serializationStart: started,
        frameCoverage: coverage, additionalFrameCoverage: nil)
    }
    return buildResponse(elements: elements, serializationStart: started,
      frameCoverage: nil, additionalFrameCoverage: nil)
  }
}
