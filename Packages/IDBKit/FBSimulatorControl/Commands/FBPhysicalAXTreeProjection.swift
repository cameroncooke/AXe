/*
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

@_implementationOnly @preconcurrency import AccessibilityPlatformTranslation
import FBControlCore
import Foundation

/// Converts one validated pushed archive through the same translator used by simulator reads.
public enum FBPhysicalAXTreeProjection {
  public struct Entry: Sendable {
    let requestType: UInt64
    let pid: Int32?
    let objectID: UInt64?
    let attribute: UInt64

    public init(requestType: UInt64, pid: Int32?, objectID: UInt64?, attribute: UInt64) {
      self.requestType = requestType
      self.pid = pid
      self.objectID = objectID
      self.attribute = attribute
    }
  }

  public struct LiveRequest: Sendable {
    public let archive: Data
    public let requestType: UInt64
    public let attribute: UInt64
    public let pid: Int32
    public let objectID: UInt64
  }

  public struct PressTarget: Equatable, Sendable {
    public let identifier: String
    public let pid: Int32
    public let objectID: UInt64
    public let path: [Int]
    public let frame: CGRect
    public let value: Bool

    public func matchesReadback(_ other: Self) -> Bool {
      identifier == other.identifier && pid == other.pid && path == other.path && frame == other.frame
    }
  }

  public struct PreparedPress: Sendable {
    public let target: PressTarget
    public let request: LiveRequest
  }

  /// `additionalKeys` adds attributes to every element of the serialized tree, such as `.focused`,
  /// which agent mode needs and a plain read does not.
  public static func json(archive: Data, entries: [Entry],
                          forward: ((LiveRequest) throws -> Data)? = nil,
                          additionalKeys: Set<FBAXKeys> = []) throws -> Data {
    try withTree(archive: archive, entries: entries, forward: forward) { element, token in
      try serialize(element, token: token, additionalKeys: additionalKeys)
    }
  }

  /// An element outside the pushed tree.
  public struct LiveElement: Sendable {
    public let pid: Int32
    public let isApplication: Bool
    /// Nil unless the element was read with its description.
    public let identifier: String?
    /// As the device reports it, and zero unless the element was read with its description. An app in a
    /// split-view pane reports its own pane's coordinates; SpringBoard reports the display's upright ones.
    public let frame: CGRect
    fileprivate let index: Int
  }

  /// Asks the device about what the pushed tree does not hold. The pushed tree is one application; others
  /// on screen are reached through a point lookup and SpringBoard. Every call is at least one round trip.
  public final class LiveReader {
    public let rootPID: Int32
    private let translator: AXPTranslator
    private let token: String
    private let bridge: LiveBridge
    private var objects: [AXPTranslationObject] = []

    private let additionalKeys: Set<FBAXKeys>

    fileprivate init(rootPID: Int32, translator: AXPTranslator, token: String, bridge: LiveBridge,
                     additionalKeys: Set<FBAXKeys>) {
      self.rootPID = rootPID
      self.translator = translator
      self.token = token
      self.bridge = bridge
      self.additionalKeys = additionalKeys
    }

    /// The element at a point in the display's own upright coordinates, with its description, or nil
    /// when the device finds none.
    ///
    /// `described` false asks only which process answers there, one round trip in place of three: a
    /// read that places split view's apps asks that of a dozen points.
    public func hit(at point: CGPoint, displayID: UInt32, described: Bool = true) throws -> LiveElement? {
      try Task.checkCancellation()
      guard let object = try bridge.live({
        translator.object(at: point, displayId: displayID, bridgeDelegateToken: token)
      }) else { return nil }
      return try element(object, described: described)
    }

    /// The application an element belongs to.
    public func application(of element: LiveElement) throws -> LiveElement? {
      let found = try objects(attribute: LiveBridge.applicationAttribute, parameter: nil, of: element)
      guard let application = found.first, application.isApplicationElement, application.pid == element.pid else {
        return nil
      }
      return try self.element(application, described: false)
    }

    /// The elements an element names under one of iOS's own accessibility attributes, by its number.
    public func elements(iOSAttribute number: Int, of element: LiveElement, described: Bool) throws -> [LiveElement] {
      try objects(attribute: LiveBridge.iOSAttribute, parameter: number, of: element)
        .compactMap { try self.element($0, described: described) }
    }

    /// An element's value and the names of its custom actions.
    public func state(of element: LiveElement) throws -> (value: String?, customActions: [String]) {
      try Task.checkCancellation()
      guard let platform = platformElement(element) else { return (nil, []) }
      return try bridge.readingCustomActions { (platform.axValue().map { "\($0)" }, platform.axFreshCustomActionNames()) }
    }

    /// Performs one of an element's custom actions by its exact name. False when the element has no
    /// such action or the device reports failure.
    public func performCustomAction(named name: String, on element: LiveElement) throws -> Bool {
      try Task.checkCancellation()
      guard let platform = platformElement(element) else { return false }
      return try bridge.acting { platform.axPerformCustomAction(named: name) }
    }

    /// What a control says about itself now: its value, and whether it has the keyboard's focus. Two
    /// round trips, against a whole tree read for the same answer.
    public func focusAndValue(of element: LiveElement) throws -> (focused: Bool, value: String?) {
      try Task.checkCancellation()
      guard let platform = platformElement(element) else { return (false, nil) }
      return try bridge.live { (platform.axIsFocused(), platform.axValue().map { "\($0)" }) }
    }

    /// Forgets what the device has answered about elements outside the pushed tree, so the next
    /// question about one is asked again. An answer is otherwise kept for the whole read, which is
    /// wrong for a value read back after an action.
    public func forgetAnswers() {
      bridge.forgetLiveAnswers()
    }

    /// A control's value with the range it reports, where it reports one: a slider's are how its value
    /// becomes a fraction. One round trip each.
    public func valueAndRange(of element: LiveElement) throws -> (value: String?, minimum: Double?, maximum: Double?) {
      try Task.checkCancellation()
      guard let platform = platformElement(element) else { return (nil, nil, nil) }
      let native = platform as? AXPMacPlatformElement
      return try bridge.live {
        (platform.axValue().map { "\($0)" },
         (native?.accessibilityMinValue() as? NSNumber)?.doubleValue,
         (native?.accessibilityMaxValue() as? NSNumber)?.doubleValue)
      }
    }

    /// An element's label and role, each one round trip.
    public func labelAndRole(of element: LiveElement) throws -> (label: String?, role: String?) {
      try Task.checkCancellation()
      guard let platform = platformElement(element) else { return (nil, nil) }
      return try bridge.live { (platform.axLabel(), platform.axRole()) }
    }

    /// An accessibility action a control performs itself, with no touch.
    public enum Action: Sendable { case press, increment, decrement }

    /// Asks an element to perform one of its own accessibility actions. False when the device reports
    /// failure or the element is not one the translator can act on.
    public func perform(_ action: Action, on element: LiveElement) throws -> Bool {
      try Task.checkCancellation()
      guard let platform = platformElement(element), let native = platform as? AXPMacPlatformElement else { return false }
      return try bridge.acting {
        switch action {
        case .press: return native.accessibilityPerformPress()
        case .increment: return native.accessibilityPerformIncrement()
        case .decrement: return native.accessibilityPerformDecrement()
        }
      }
    }

    private func platformElement(_ element: LiveElement) -> FBAXPlatformElement? {
      guard objects.indices.contains(element.index),
            let platform = translator.macPlatformElement(fromTranslation: objects[element.index]) as? FBAXPlatformElement else {
        return nil
      }
      platform.axSetBridgeDelegateToken(token)
      return platform
    }

    /// A whole application, serialized like the pushed tree, with frames as the device reports them.
    public func applicationJSON(_ application: LiveElement) throws -> Data? {
      try Task.checkCancellation()
      guard application.isApplication, objects.indices.contains(application.index),
            let element = translator.macPlatformElement(fromTranslation: objects[application.index]) as? FBAXPlatformElement else {
        return nil
      }
      guard bridge.canPrefetch else {
        return try bridge.live {
          try FBPhysicalAXTreeProjection.serialize(element, token: token, additionalKeys: additionalKeys)
        }
      }
      return try bridge.prefetching {
        try FBPhysicalAXTreeProjection.serialize(element, token: token, additionalKeys: additionalKeys)
      }
    }

    /// The same application read twice, one element at a time and then a level at a time, for an
    /// experiment that checks the device answers a level's requests in the order they went. Returns
    /// the second read and whether the two were the same.
    public func applicationJSONCompared(_ application: LiveElement) throws -> (json: Data?, same: Bool, serial: TimeInterval, batched: TimeInterval) {
      guard application.isApplication, objects.indices.contains(application.index),
            let element = translator.macPlatformElement(fromTranslation: objects[application.index]) as? FBAXPlatformElement else {
        return (nil, false, 0, 0)
      }
      let started = ProcessInfo.processInfo.systemUptime
      let serial = try bridge.live {
        try FBPhysicalAXTreeProjection.serialize(element, token: token, additionalKeys: additionalKeys)
      }
      let middle = ProcessInfo.processInfo.systemUptime
      bridge.forgetLiveAnswers()
      let batched = try bridge.prefetching {
        try FBPhysicalAXTreeProjection.serialize(element, token: token, additionalKeys: additionalKeys)
      }
      let ended = ProcessInfo.processInfo.systemUptime
      return (batched, serial == batched, middle - started, ended - middle)
    }

    private func objects(attribute: UInt64, parameter: Int?, of element: LiveElement) throws -> [AXPTranslationObject] {
      try Task.checkCancellation()
      guard objects.indices.contains(element.index),
            let request = AXPTranslatorRequest.request(withTranslation: objects[element.index]) as? AXPTranslatorRequest else {
        return []
      }
      request.requestType = 2
      request.attributeType = attribute
      request.clientType = 2
      if let parameter { request.parameters = ["parameter": NSNumber(value: parameter)] }
      let reply = try bridge.live { translator.sendRequest(request) as? AXPTranslatorResponse }
      guard let reply, reply.error == 0 else { return [] }
      if let many = reply.resultData as? [AXPTranslationObject] { return many }
      return (reply.resultData as? AXPTranslationObject).map { [$0] } ?? []
    }

    private func element(_ object: AXPTranslationObject, described: Bool) throws -> LiveElement? {
      guard object.pid > 0 else { return nil }
      object.bridgeDelegateToken = token
      var identifier: String?
      var frame = CGRect.zero
      if described {
        guard let element = translator.macPlatformElement(fromTranslation: object) as? FBAXPlatformElement else {
          return nil
        }
        element.axSetBridgeDelegateToken(token)
        // One read of both attributes, which then answers each: one round trip in place of two.
        if let request = AXPTranslatorRequest.request(withTranslation: object) as? AXPTranslatorRequest {
          request.requestType = 5
          request.clientType = 2
          request.parameters = ["attributes": [NSNumber(value: LiveBridge.identifierAttribute),
                                               NSNumber(value: LiveBridge.frameAttribute)]]
          _ = try bridge.live { translator.sendRequest(request) }
        }
        (identifier, frame) = try bridge.live { (element.axIdentifier(), element.axFrame()) }
      }
      objects.append(object)
      return LiveElement(pid: object.pid, isApplication: object.isApplicationElement, identifier: identifier,
                         frame: frame, index: objects.count - 1)
    }
  }

  /// Runs `body` with the pushed tree's JSON and a reader for what lies outside it.
  public static func read<T>(archive: Data, entries: [Entry], forward: @escaping (LiveRequest) throws -> Data,
                             forwardMany: (([LiveRequest]) throws -> [Data])? = nil,
                             additionalKeys: Set<FBAXKeys> = [],
                             _ body: (Data, LiveReader) throws -> T) throws -> T {
    try Task.checkCancellation()
    let tree = try Tree(archive: archive, entries: entries)
    let bridge = LiveBridge(tree: tree, forward: forward, forwardMany: forwardMany)
    let dispatcher = FBSimulator.sharedAccessibilityTranslationDispatcher
    return try dispatcher.withPhysicalTree(answer: bridge.response) { translator, token in
      tree.root.bridgeDelegateToken = token
      guard let element = translator.macPlatformElement(fromTranslation: tree.root) as? FBAXPlatformElement else {
        throw ProjectionError.invalidArchive
      }
      let json = try serialize(element, token: token, additionalKeys: additionalKeys)
      try bridge.check()
      let reader = LiveReader(rootPID: tree.root.pid, translator: translator, token: token, bridge: bridge,
                              additionalKeys: additionalKeys)
      return try body(json, reader)
    }
  }

  private static func serialize(_ element: FBAXPlatformElement, token: String,
                                additionalKeys: Set<FBAXKeys> = []) throws -> Data {
    let keys = FBAXKeys.defaultSet.union([.pid, .hidden, .enabled, .frameDict]).union(additionalKeys)
    let descriptions = try FBSimulatorAccessibilitySerializer.recursiveDescription(
      fromElement: element, token: token, nestedFormat: true, keys: keys,
      collector: nil, coverageGrid: nil, seenPids: nil
    )
    return try JSONSerialization.data(withJSONObject: descriptions, options: [.sortedKeys])
  }

  public static func preparePress(archive: Data, entries: [Entry], identifier: String,
                                  displayBounds: CGRect) throws -> PreparedPress {
    try withTree(archive: archive, entries: entries, forward: nil) { root, token in
      var matches: [(AXPMacPlatformElement, [Int], Bool)] = []
      func visit(_ element: FBAXPlatformElement, path: [Int], visible: Bool) throws {
        try Task.checkCancellation()
        element.axSetBridgeDelegateToken(token)
        let visible = visible && !element.axIsHidden()
        if element.axIdentifier() == identifier, let native = element as? AXPMacPlatformElement {
          matches.append((native, path, visible))
        }
        for (index, child) in element.axChildren().enumerated() {
          try visit(child, path: path + [index], visible: visible)
        }
      }
      try visit(root, path: [], visible: true)
      guard matches.count == 1, let (element, path, visible) = matches.first,
            visible, element.axIsEnabled(), element.axRole() == "AXCheckBox",
            element.axActionNames().contains("AXPress"), let translation = element.translation,
            translation.pid > 0, translation.objectID > 0,
            let value = booleanValue(element.axValue()) else {
        throw ProjectionError.invalidPressTarget
      }
      let frame = element.axFrame()
      guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
            frame.width > 0, frame.height > 0, displayBounds.contains(frame),
            let request = AXPTranslatorRequest.request(withTranslation: translation) as? AXPTranslatorRequest else {
        throw ProjectionError.invalidPressTarget
      }
      request.requestType = 7
      request.actionType = 5
      request.clientType = 2
      let target = PressTarget(identifier: identifier, pid: translation.pid, objectID: translation.objectID,
                               path: path, frame: frame, value: value)
      return PreparedPress(target: target, request: try liveRequest(for: request))
    }
  }

  public static func acceptedPressReply(_ data: Data) throws -> Bool {
    let response = try decodeResponse(data)
    return response.error == 0 && response.boolResponse
  }

  private static func withTree<T>(archive: Data, entries: [Entry],
                                  forward: ((LiveRequest) throws -> Data)?,
                                  _ body: (FBAXPlatformElement, String) throws -> T) throws -> T {
    try Task.checkCancellation()
    let tree = try Tree(archive: archive, entries: entries)
    let bridge = LiveBridge(tree: tree, forward: forward, forwardMany: nil)
    let dispatcher = FBSimulator.sharedAccessibilityTranslationDispatcher
    return try dispatcher.withPhysicalTree(answer: bridge.response) { translator, token in
      tree.root.bridgeDelegateToken = token
      guard let element = translator.macPlatformElement(fromTranslation: tree.root) as? FBAXPlatformElement else {
        throw ProjectionError.invalidArchive
      }
      let value = try body(element, token)
      try bridge.check()
      return value
    }
  }

  private static func booleanValue(_ value: Any?) -> Bool? {
    if let number = value as? NSNumber {
      switch number.doubleValue {
      case 0: return false
      case 1: return true
      default: return nil
      }
    }
    if let value = value as? String {
      switch value {
      case "0": return false
      case "1": return true
      default: return nil
      }
    }
    return nil
  }

  private static func liveRequest(for request: AXPTranslatorRequest) throws -> LiveRequest {
    // A hit test names a point, not an element.
    if request.requestType == 6 {
      let data = try NSKeyedArchiver.archivedData(withRootObject: request, requiringSecureCoding: true)
      return LiveRequest(archive: data, requestType: 6, attribute: 0, pid: 0, objectID: 0)
    }
    guard let target = request.translation, target.pid > 0, target.objectID > 0 else {
      throw ProjectionError.invalidPressTarget
    }
    let data = try NSKeyedArchiver.archivedData(withRootObject: request, requiringSecureCoding: true)
    return LiveRequest(archive: data, requestType: request.requestType, attribute: request.attributeType,
                       pid: target.pid, objectID: target.objectID)
  }

  /// The archive with each `NSURL` replaced by its address as a string. iOS 27.3 sends a link's
  /// address as an `NSURL`, and macOS's `AXPTranslatorResponse` refuses that class when it decodes, so a
  /// screen with a web link in it could not be read at all.
  static func replacingURLs(in archive: Data) -> Data {
    typealias UIDValue = @convention(c) (CFTypeRef) -> UInt32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CFKeyedArchiverUIDGetValue"),
          let plist = try? PropertyListSerialization.propertyList(from: archive, options: [.mutableContainers],
                                                                  format: nil) as? NSMutableDictionary,
          let objects = plist["$objects"] as? NSMutableArray else { return archive }
    let uidValue = unsafeBitCast(symbol, to: UIDValue.self)
    func index(_ value: Any?) -> Int? {
      guard let value, let name = CFCopyTypeIDDescription(CFGetTypeID(value as CFTypeRef)) as String?,
            name == "CFKeyedArchiverUID" else { return nil }
      let index = Int(uidValue(value as CFTypeRef))
      return index < objects.count ? index : nil
    }
    var changed = false
    for position in 0..<objects.count {
      guard let object = objects[position] as? NSDictionary, let classIndex = index(object["$class"]),
            (objects[classIndex] as? NSDictionary)?["$classname"] as? String == "NSURL" else { continue }
      objects[position] = (index(object["NS.relative"]).flatMap { objects[$0] as? String } ?? "") as NSString
      changed = true
    }
    guard changed, let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary,
                                                                   options: 0) else { return archive }
    return data
  }

  private static func decodeResponse(_ archive: Data) throws -> AXPTranslatorResponse {
    let data = replacingURLs(in: archive)
    let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
    decoder.requiresSecureCoding = true
    decoder.decodingFailurePolicy = .setErrorAndReturn
    let response = decoder.decodeObject(of: AXPTranslatorResponse.self, forKey: NSKeyedArchiveRootObjectKey)
    decoder.finishDecoding()
    guard decoder.error == nil, let response else { throw ProjectionError.invalidArchive }
    return response
  }

  fileprivate final class LiveBridge {
    /// `AXPAttributeCustomActions`.
    private static let customActionsAttribute: UInt64 = 13
    /// The attribute that names an element's application. Measured on an iPhone Duo on iOS 27.3: a hit
    /// element in Settings answered it with the Settings application element.
    static let applicationAttribute: UInt64 = 41
    /// The attribute that passes one of iOS's own accessibility attributes through, numbered in the
    /// request's `parameter`. `FBAXPlatformElement.axDisplayID` reads the display ID the same way.
    static let iOSAttribute: UInt64 = 63
    /// An element's identifier and frame (iPhone Duo, iOS 27.3).
    static let identifierAttribute: UInt64 = 25
    static let frameAttribute: UInt64 = 21
    private let tree: Tree
    private let forward: ((LiveRequest) throws -> Data)?
    private let forwardMany: (([LiveRequest]) throws -> [Data])?
    private let lock = NSLock()
    /// Set while an application outside the pushed tree is read a level at a time.
    private var prefetchOn = false
    /// Answers to whole-element reads asked ahead of the translator, by element and attribute list.
    private var prefetched: [PrefetchKey: AXPTranslatorResponse] = [:]
    private var prefetchCount = 0
    /// How many elements one application read may ask ahead for.
    private static let prefetchLimit = 600

    private struct PrefetchKey: Hashable {
      let identity: Identity
      let attributes: [UInt64]
    }
    private var error: Error?
    /// Set while a `LiveReader` call runs. Outside it, only single attributes the pushed tree lacks go
    /// to the device, as before.
    private var readingOutsideTree = false
    /// Set while a `LiveReader` performs an action, the only time an action request goes to the device.
    private var performingAction = false
    /// Set while a `LiveReader` reads or performs an element's custom actions.
    private var readingActions = false
    /// Attributes the device sent for elements outside the pushed tree, by element.
    private var liveAttributes: [Identity: NSDictionary] = [:]
    /// The attributes asked for in those reads. One that was asked for and not sent has no value.
    private var liveRequested: [Identity: Set<UInt64>] = [:]
    /// Single answers from the device for elements outside the pushed tree.
    private var liveSingles: [SingleKey: AXPTranslatorResponse] = [:]

    private struct SingleKey: Hashable {
      let identity: Identity
      let requestType: UInt64
      let attribute: UInt64
    }

    init(tree: Tree, forward: ((LiveRequest) throws -> Data)?, forwardMany: (([LiveRequest]) throws -> [Data])?) {
      self.tree = tree
      self.forward = forward
      self.forwardMany = forwardMany
    }

    var canPrefetch: Bool { forwardMany != nil }

    /// Runs one reader call that reads a whole application: each whole-element read the device answers
    /// asks ahead for its children's, all of a level together, so the translator's own requests that
    /// follow are answered here. An element costs a round trip a level instead of one each.
    func prefetching<T>(_ body: () throws -> T) throws -> T {
      lock.withLock { prefetchOn = true; prefetchCount = 0 }
      defer { lock.withLock { prefetchOn = false; prefetched.removeAll() } }
      return try live(body)
    }

    /// The elements an answer names that belong to the same process: an element's children among them.
    private static func descendants(in values: NSDictionary, pid: Int32) -> [AXPTranslationObject] {
      var found: [AXPTranslationObject] = []
      for value in values.allValues {
        guard let objects = value as? [AXPTranslationObject] else { continue }
        found += objects.filter { $0.pid == pid && $0.objectID != 0 }
      }
      return found
    }

    private func prefetch(from values: NSDictionary, pid: Int32, like request: AXPTranslatorRequest, asked: [UInt64]) throws {
      guard let forwardMany else { return }
      var level = Self.descendants(in: values, pid: pid)
      while !level.isEmpty {
        let wanted = lock.withLock { () -> [AXPTranslationObject] in
          let fresh = level.filter { object in
            Identity(pid: object.pid, objectID: object.objectID).map {
              prefetched[PrefetchKey(identity: $0, attributes: asked)] == nil
            } ?? false
          }
          let room = max(0, Self.prefetchLimit - prefetchCount)
          let taken = Array(fresh.prefix(room))
          prefetchCount += taken.count
          return taken
        }
        guard !wanted.isEmpty else { return }
        var next: [AXPTranslationObject] = []
        for chunk in stride(from: 0, to: wanted.count, by: 64).map({ Array(wanted[$0..<min($0 + 64, wanted.count)]) }) {
          let requests = try chunk.map { object -> AXPTranslatorRequest in
            guard let copy = AXPTranslatorRequest.request(withTranslation: object) as? AXPTranslatorRequest else {
              throw ProjectionError.invalidArchive
            }
            copy.requestType = 5
            copy.clientType = request.clientType
            copy.parameters = request.parameters
            return copy
          }
          let answers = try forwardMany(requests.map(FBPhysicalAXTreeProjection.liveRequest))
          guard answers.count == chunk.count else { throw ProjectionError.invalidArchive }
          for (object, data) in zip(chunk, answers) {
            let response = try FBPhysicalAXTreeProjection.decodeResponse(data)
            guard let identity = Identity(pid: object.pid, objectID: object.objectID) else { continue }
            lock.withLock { prefetched[PrefetchKey(identity: identity, attributes: asked)] = response }
            if response.error == 0, let values = response.resultData as? NSDictionary {
              next += Self.descendants(in: values, pid: pid)
            }
          }
        }
        level = next
      }
    }

    func check() throws {
      if let error = lock.withLock({ self.error }) { throw error }
    }

    func forgetLiveAnswers() {
      lock.withLock {
        liveAttributes.removeAll()
        liveRequested.removeAll()
        liveSingles.removeAll()
      }
    }

    /// Runs one reader call with hit tests and whole-element reads allowed, and fails if any round trip did.
    func live<T>(_ body: () throws -> T) throws -> T {
      try check()
      lock.withLock { readingOutsideTree = true }
      defer { lock.withLock { readingOutsideTree = false } }
      let value = try body()
      try check()
      return value
    }

    /// Runs one reader call that may also send an action to the device.
    func acting<T>(_ body: () throws -> T) throws -> T {
      lock.withLock { performingAction = true }
      defer { lock.withLock { performingAction = false } }
      return try readingCustomActions(body)
    }

    /// Runs one reader call that fetches an element's custom actions from the device.
    func readingCustomActions<T>(_ body: () throws -> T) throws -> T {
      lock.withLock { readingActions = true }
      defer { lock.withLock { readingActions = false } }
      return try live(body)
    }

    func response(to request: AXPTranslatorRequest?) -> AXPTranslatorResponse? {
      if let cached = tree.response(to: request) { return cached }
      let empty = AXPTranslatorResponse.empty() as? AXPTranslatorResponse
      guard let request, let forward else { return empty }
      let outside = lock.withLock { readingOutsideTree }
      let identity = Identity(pid: request.translation?.pid, objectID: request.translation?.objectID)
      switch request.requestType {
      case 6:
        guard outside else { return empty }
      case 5:
        guard outside, identity != nil else { return empty }
      case 2:
        guard identity != nil else { return empty }
        // Custom actions missing from the pushed tree are treated as none. With the iPad software keyboard
        // up, each key asked for them live, about 45 ms apiece, and the read exceeded its time bound.
        // Only a reader call that asks for an element's actions fetches them: the split-view divider's
        // are how it is driven.
        if request.attributeType == Self.customActionsAttribute, !lock.withLock({ readingActions }) { return empty }
        // One whole-element read answers the single attributes asked after it.
        if let identity, request.parameters == nil,
           let (values, requested) = lock.withLock({ liveAttributes[identity].map { ($0, liveRequested[identity] ?? []) } }) {
          if let value = values[NSNumber(value: request.attributeType)] as? (NSObjectProtocol & NSCopying & NSSecureCoding) {
            let response = AXPTranslatorResponse()
            response.attribute = request.attributeType
            response.resultData = value
            return response
          }
          if requested.contains(request.attributeType) { return empty }
        }
      case 3:
        guard identity != nil else { return empty }
      case 7:
        guard identity != nil, lock.withLock({ performingAction }) else { return empty }
      default:
        return empty
      }
      // The same question about the same element outside the tree is asked of the device once.
      let single = identity.flatMap { identity -> SingleKey? in
        request.parameters == nil && (request.requestType == 2 || request.requestType == 3)
          ? SingleKey(identity: identity, requestType: request.requestType, attribute: request.attributeType) : nil
      }
      if outside, let single, let known = lock.withLock({ liveSingles[single] }) { return known }
      let asked = (request.parameters?["attributes"] as? [NSNumber])?.map(\.uint64Value) ?? []
      do {
        try check()
        let response: AXPTranslatorResponse
        var fromDevice = true
        if request.requestType == 5, let identity,
           let known = lock.withLock({ prefetched[PrefetchKey(identity: identity, attributes: asked)] }) {
          response = known
          fromDevice = false
        } else {
          let live = try FBPhysicalAXTreeProjection.liveRequest(for: request)
          response = try FBPhysicalAXTreeProjection.decodeResponse(forward(live))
        }
        if request.requestType == 5, let identity, response.error == 0,
           let values = response.resultData as? NSDictionary {
          lock.withLock {
            liveAttributes[identity] = values
            liveRequested[identity] = Set(asked)
          }
          if fromDevice, outside, lock.withLock({ prefetchOn }) {
            try prefetch(from: values, pid: identity.pid, like: request, asked: asked)
          }
        }
        if outside, let single { lock.withLock { liveSingles[single] = response } }
        return response
      } catch {
        lock.withLock { self.error = error }
        return empty
      }
    }
  }

  fileprivate enum ProjectionError: LocalizedError {
    case invalidArchive
    case invalidPressTarget

    var errorDescription: String? {
      switch self {
      case .invalidArchive:
        "The physical accessibility tree could not be read by the platform translator."
      case .invalidPressTarget:
        "Physical semantic press requires one visible, enabled AXCheckBox with AXPress and a Boolean value."
      }
    }
  }

  fileprivate struct Identity: Hashable {
    let pid: Int32
    let objectID: UInt64

    init?(pid: Int32?, objectID: UInt64?) {
      guard let pid, let objectID, pid > 0, objectID != 0 else { return nil }
      self.pid = pid
      self.objectID = objectID
    }
  }

  fileprivate struct Tree {
    private typealias Value = NSObjectProtocol & NSCopying & NSSecureCoding

    let root: AXPTranslationObject
    private let rootResponse: AXPTranslatorResponse
    private let attributes: [Identity: [UInt64: Value]]
    private let canSet: [Identity: [UInt64: AXPTranslatorResponse]]
    private let global: [UInt64: AXPTranslatorResponse]

    init(archive: Data, entries: [Entry]) throws {
      let envelope = try FBPhysicalAXTreeProjection.decodeResponse(archive)
      guard let payload = envelope.resultData as? NSDictionary,
            let responses = payload["treeDump"] as? [AXPTranslatorResponse],
            responses.count == entries.count else { throw ProjectionError.invalidArchive }

      var rootResponse: AXPTranslatorResponse?
      var attributes: [Identity: [UInt64: Value]] = [:]
      var canSet: [Identity: [UInt64: AXPTranslatorResponse]] = [:]
      var global: [UInt64: AXPTranslatorResponse] = [:]
      for (entry, response) in zip(entries, responses) {
        try Task.checkCancellation()
        let identity = Identity(pid: entry.pid, objectID: entry.objectID)
        switch entry.requestType {
        case 4:
          guard rootResponse == nil, let translation = response.translationResponse,
                let identity, translation.pid == identity.pid, translation.objectID == identity.objectID else {
            throw ProjectionError.invalidArchive
          }
          rootResponse = response
        case 5:
          guard let identity, let values = response.resultData as? NSDictionary else {
            throw ProjectionError.invalidArchive
          }
          for (key, value) in values {
            guard let number = key as? NSNumber, let value = value as? Value else {
              throw ProjectionError.invalidArchive
            }
            attributes[identity, default: [:]][number.uint64Value] = value
          }
        case 3:
          if let identity { canSet[identity, default: [:]][entry.attribute] = response }
        case 2:
          if let identity, let value = response.resultData {
            attributes[identity, default: [:]][entry.attribute] = value
          } else if identity == nil {
            global[entry.attribute] = response
          }
        default: break
        }
      }

      guard let rootResponse, let root = rootResponse.translationResponse else {
        throw ProjectionError.invalidArchive
      }
      self.root = root
      self.rootResponse = rootResponse
      self.attributes = attributes
      self.canSet = canSet
      self.global = global
    }

    func response(to request: AXPTranslatorRequest?) -> AXPTranslatorResponse? {
      guard let request else { return nil }
      let identity = Identity(pid: request.translation?.pid, objectID: request.translation?.objectID)
      let attribute = request.attributeType
      switch request.requestType {
      case 4: return rootResponse
      case 2:
        if let identity, let value = attributes[identity]?[attribute] {
          let response = AXPTranslatorResponse()
          response.attribute = attribute
          response.resultData = value
          return response
        }
        if identity == nil, let response = global[attribute] { return response }
      case 3:
        if let identity, let response = canSet[identity]?[attribute] { return response }
      case 5:
        if let identity, let values = attributes[identity] {
          let response = AXPTranslatorResponse()
          response.resultData = Dictionary(uniqueKeysWithValues: values.map { (NSNumber(value: $0.key), $0.value) }) as NSDictionary
          return response
        }
      default: break
      }
      return nil
    }
  }
}
