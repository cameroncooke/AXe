/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
@preconcurrency import CoreSimulator
import Darwin
@preconcurrency import FBControlCore
import Foundation
import XPC

/// Tracks the per-contact phase so that a stream of Indigo `.down`/`.up` events maps onto the
/// `dtuhidd` `start` / `position` / `end` model: the first `.down` is a `start`, subsequent `.down`s
/// (a drag/swipe) are `position`s, and `.up` is the `end`.
public struct DigitizerContactTracker: Sendable {
  private var active = false

  public init() {}

  public mutating func eventType(for direction: FBSimulatorHIDDirection) -> DigitizerEventType {
    switch direction {
    case .down:
      if active {
        return .position
      }
      active = true
      return .start
    case .up:
      active = false
      return .end
    }
  }
}

/**
 The DTUHID transport (Xcode 27 / macOS 26 / iOS 26+).

 Drives the modern `dtuhidd` daemon: events cross the host→guest boundary as plain-XPC dictionaries
 delivered to the `com.apple.coredevice.feature.remote.hid.digitizer` service. The messages are the
 ones a device's HID service takes (`CoreDeviceHIDMessage`), sent as plain XPC. The host XPC
 connection is built from the simulator's Mach port via the private `_4sim` endpoint symbols
 (resolved with `dlsym`) and must be marked simulator-to-host with `xpc_connection_enable_sim2host_4sim`
 before messages reach the service handler.

 Capabilities are added one per commit; not-yet-implemented primitives throw
 `notImplementedOnDTUHIDTransport` rather than silently falling back to Indigo.

 An `actor`: the mutable contact state is actor-isolated, so the type needs no `@unchecked Sendable`.
 The XPC connection handle is thread-safe, so `disconnect()` cancels it from a `nonisolated` context.
 */
actor FBSimulatorDTUHIDTransport: FBSimulatorHIDTransport, FBSimulatorHIDEdgeTouchTransport,
    FBSimulatorHIDCleanupTransportDiagnostics, FBSimulatorHIDOwnedCleanupTransport {

  private var latestSendEvidence: FBSimulatorHIDSendEvidence?
  func lastSendEvidence() -> FBSimulatorHIDSendEvidence? { latestSendEvidence }

  static let digitizerServiceName = "com.apple.coredevice.feature.remote.hid.digitizer"

  // Private XPC endpoint functions, resolved at runtime (not in the XPC module headers).
  private typealias EndpointFromMachPortFn = @convention(c) (mach_port_t, UInt64, UInt64) -> xpc_object_t?
  private typealias ConnectionFromEndpointFn = @convention(c) (xpc_object_t) -> xpc_connection_t?
  private typealias EnableSim2HostFn = @convention(c) (xpc_connection_t) -> Void

  /// Bounded connection keepalive after one dispatched gesture, not a guest acknowledgement.
  /// The XPC send barrier confirms host enqueue only. In the Duo timing proof, an extra 300 ms
  /// after the previous 80 ms drain allowed an unchanged default tap to arrive before disconnect;
  /// a 200 ms pre-send wait did not. Keep event spacing unchanged and retain the connection for
  /// that measured total of 380 ms. UI outcome still requires independent readback. This is not
  /// a general delivery guarantee, and cancellation can still interrupt the existing sleep.
  /// Every disconnect also defers the XPC cancel until this long after the last dispatch, so a
  /// caller whose process stays alive need not wait in `flush()`.
  static let drainNanos: UInt64 = 380_000_000 // 380 ms

  private let connection: FBSimulatorDTUHIDConnection
  private let enqueueGate: FBSimulatorDTUHIDEnqueueGate
  private let mainScreenSize: CGSize
  private let mainScreenScale: Float
  private let displayContext: FBSimulatorHIDDisplayContext?
  private let nativeEdge: FBSimulatorHIDNativeEdge
  /// Takes the keys that are not text while Full Keyboard Access is on.
  private let hardwareKeyboard: FBSimulatorHardwareKeyboard?
  private var isTypingText = false
  private var contact = DigitizerContactTracker()
  private var twoFingerContact = DigitizerContactTracker()
  private let setUp: FBSimulatorDTUHIDSetUpWatch?
  private let hold: FBSimulatorDTUHIDFirstInputHold
  private let setUpTimeout: TimeInterval
  /// When the simulator answered the connection's first message; until then, when it was created.
  private var openedUptime = ProcessInfo.processInfo.systemUptime
  private var setUpAwaited = false
  private var setUpLogWasLive = false
  private var touchscreenKnownUsable = false

  /// How long a new connection waits for a log reader that has been started but is not attached
  /// yet. A reader started with the command is attached long before the connection opens (10 to
  /// 50 ms against 115 ms or more, iOS 27.3); this bounds a slow start. Past it the first key is
  /// held on the clock alone.
  static let setUpLogLiveTimeout: TimeInterval = 0.5
  /// The longest the first key is held, counted from when the connection opened. The log normally
  /// ends the hold far sooner: with the keys held back, set-up takes about 60 ms on a fresh boot
  /// and about 130 ms after 160 connections in one boot (iPad, iOS 27.3). When the log does not
  /// say, because it cannot be read or words its lines differently, the key goes out at this limit
  /// instead. With the log unreadable on that slowed simulator, a first step of 300 characters
  /// then passed 16 of 16 where no hold passed 0 of 8; a 0.2 s pause had passed 9 of 12.
  static let setUpTimeout: TimeInterval = 0.8

  // MARK: Initializers

  /// Builds a DTUHID transport for the provided Simulator, establishing the host XPC connection to
  /// `dtuhidd`. All setup is synchronous, so the returned transport is ready to send.
  ///
  /// `setUpLog` is a reader of the simulator's log, from a caller that will type. With one, the
  /// connection holds its first key until the simulator has set the connection up, or for
  /// `setUpTimeout` when the reader cannot say, and refuses a touch the simulator would ignore; see
  /// `awaitSetUpBeforeFirstInput` and `requireUsableTouchscreen`. `holdsEveryFirstInput` holds a
  /// first touch or button the same way, for a caller that reads the screen straight after it.
  static func dtuhid(for simulator: FBSimulator, displayContext: FBSimulatorHIDDisplayContext? = nil, nativeEdge: FBSimulatorHIDNativeEdge = .none, ownedCleanup: Bool = false, setUpLog: FBSimulatorDTUHIDSetUpLog? = nil, holdsEveryFirstInput: Bool = false) throws -> FBSimulatorDTUHIDTransport {
    let connection = try connect(to: digitizerServiceName, of: simulator) {
      .dtuhidDigitizerServiceUnavailable(underlying: $0)
    }

    // `dtuhidd` sees the connection once its first message arrives, in `prepareConnection`, so
    // every connection the log has reported up to here is an earlier one.
    return FBSimulatorDTUHIDTransport(
      connection: connection,
      mainScreenSize: simulator.device.deviceType.mainScreenSize,
      mainScreenScale: simulator.device.deviceType.mainScreenScale,
      displayContext: displayContext, nativeEdge: nativeEdge, ownedCleanup: ownedCleanup,
      hardwareKeyboard: hardwareKeyboard(for: simulator),
      setUp: setUpLog.flatMap { log in
        // Without the simulator's two processes its lines cannot be told from another simulator's.
        guard let processes = simulator.dtuhidSetUpProcesses else { log.stop(); return nil }
        return FBSimulatorDTUHIDSetUpWatch(watching: log, processes: processes)
      },
      hold: setUpLog == nil ? FBSimulatorDTUHIDFirstInputHold.none : holdsEveryFirstInput ? .anyInput : .key)
  }

  /// `hold` says which first input waits; without it a connection with a `setUp` watch holds its
  /// first key. A hold needs no watch: it then runs on the clock alone.
  init(connection: xpc_connection_t, mainScreenSize: CGSize, mainScreenScale: Float, displayContext: FBSimulatorHIDDisplayContext? = nil, nativeEdge: FBSimulatorHIDNativeEdge = .none, ownedCleanup: Bool = false, hardwareKeyboard: FBSimulatorHardwareKeyboard? = nil, setUp: FBSimulatorDTUHIDSetUpWatch? = nil, hold: FBSimulatorDTUHIDFirstInputHold? = nil, setUpTimeout: TimeInterval = FBSimulatorDTUHIDTransport.setUpTimeout) {
    self.setUp = setUp
    self.hold = hold ?? (setUp != nil ? .key : .none)
    self.setUpTimeout = setUpTimeout
    let handle = FBSimulatorDTUHIDConnection(connection)
    self.connection = handle
    let gate = FBSimulatorDTUHIDEnqueueGate(retainForOwnedCleanup: ownedCleanup,
      disconnectDrainSeconds: Double(Self.drainNanos) / 1_000_000_000) { handle.disconnect() }
    self.enqueueGate = gate
    handle.start(gate: gate)
    self.mainScreenSize = mainScreenSize
    self.mainScreenScale = mainScreenScale
    self.displayContext = displayContext
    self.nativeEdge = nativeEdge
    self.hardwareKeyboard = hardwareKeyboard
  }

  private static func hardwareKeyboard(for simulator: FBSimulator) -> FBSimulatorHardwareKeyboard {
    let dataDirectory = simulator.dataDirectory
    return FBSimulatorHardwareKeyboard(
      isWanted: { FBSimulatorHardwareKeyboard.isFullKeyboardAccessOn(dataDirectory: dataDirectory) },
      connect: { [simulator] in
        try connect(to: FBSimulatorHardwareKeyboard.serviceName, of: simulator) {
          .dtuhidKeyboardNotAttached(detail: $0.map { "\($0)" } ?? "the service is not there")
        }
      })
  }

  /// A host connection to one of `dtuhidd`'s services in the simulator, not yet resumed.
  private static func connect(to serviceName: String, of simulator: FBSimulator,
                              unavailable: (NSError?) -> FBSimulatorHIDError) throws -> xpc_connection_t {
    guard let handle = dlopen(nil, RTLD_NOW) else {
      throw FBSimulatorHIDError.dtuhidXPCSymbolsUnavailable
    }
    guard
      let endpointFromPort = symbol(handle, "xpc_endpoint_create_mach_port_4sim", as: EndpointFromMachPortFn.self),
      let connectionFromEndpoint = symbol(handle, "xpc_connection_create_from_endpoint", as: ConnectionFromEndpointFn.self),
      let enableSim2Host = symbol(handle, "xpc_connection_enable_sim2host_4sim", as: EnableSim2HostFn.self)
    else {
      throw FBSimulatorHIDError.dtuhidXPCSymbolsUnavailable
    }

    var lookupError: NSError?
    let servicePort = simulator.device.lookup(serviceName, error: &lookupError)
    if servicePort == 0 {
      throw unavailable(lookupError)
    }

    guard
      let endpoint = endpointFromPort(servicePort, 0, 0),
      let connection = connectionFromEndpoint(endpoint)
    else {
      throw FBSimulatorHIDError.dtuhidConnectionFailed
    }

    // The load-bearing step: without this the daemon observes the peer but never the payload.
    enableSim2Host(connection)
    return connection
  }

  private static func symbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
    guard let sym = dlsym(handle, name) else {
      return nil
    }
    return unsafeBitCast(sym, to: type)
  }

  // MARK: FBSimulatorHIDTransport

  nonisolated func disconnect() {
    hardwareKeyboard?.disconnect()
    enqueueGate.disconnect()
  }

  /// Local eligibility only. A later send still requires its normal host and guest proof.
  func acceptsInput() -> Bool { enqueueGate.acceptsInput }

  /// Connection startup. This confirms guest service progress before the first input; it does
  /// not confirm UIKit readiness or change contact timing. A failure closes the connection.
  func prepareConnection(timeout: TimeInterval = 2) async throws {
    if let setUp {
      // The log line for this connection is written as soon as the first message arrives; a
      // reader that is not attached by then misses it.
      setUpLogWasLive = await setUp.log.wait(timeout: Self.setUpLogLiveTimeout) { $0.isLive }
    }
    try await enqueueGate.performInitialGuestBarrier(timeout: timeout) {
      connection.sendGuestBarrier(completion: $0)
    }
    openedUptime = ProcessInfo.processInfo.systemUptime
  }

  func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double) async throws {
    try await sendTouch(direction: direction, x: x, y: y, nativeEdge: nativeEdge)
  }

  func sendEdgeTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double, edge: FBSimulatorHIDLogicalEdge,
                     ownedRelease: Bool) async throws {
    try await sendTouch(direction: direction, x: x, y: y,
      nativeEdge: edge.nativeEdge(for: displayContext?.rotation ?? .rot0), ownedRelease: ownedRelease)
  }

  private func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double,
                         nativeEdge: FBSimulatorHIDNativeEdge, ownedRelease: Bool = false) async throws {
    if direction == .down {
      if hold == .anyInput { await awaitSetUpBeforeFirstInput() }
      try refuseIgnoredTouch()
    }
    try await send(touch(CGPoint(x: x, y: y), nil, edge: nativeEdge) { contact.eventType(for: direction) },
      ownedRelease: ownedRelease)
  }

  func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws {
    if direction == .down {
      if hold == .anyInput { await awaitSetUpBeforeFirstInput() }
      try refuseIgnoredTouch()
    }
    try await send(touch(finger1, finger2) { twoFingerContact.eventType(for: direction) })
  }

  /// The phase is taken only once the points are on the screen, so a refused touch leaves the
  /// contact as it was and the next press still starts.
  private func touch(_ first: CGPoint, _ second: CGPoint?, edge: FBSimulatorHIDNativeEdge? = nil,
                     phase: () -> DigitizerEventType) throws -> [String: RemoteXPCValue] {
    let points = (try normalizedPoint(first), try second.map(normalizedPoint))
    return CoreDeviceHIDMessage.touch(points.0, points.1, phase: phase(),
                                      edge: (edge ?? nativeEdge).simulatorNumber, target: displayContext?.hidTarget ?? 0)
  }

  private func normalizedPoint(_ point: CGPoint) throws -> CGPoint {
    if let displayContext {
      return try displayContext.normalizedPoint(from: point)
    }
    return FBSimulatorIndigoHID.screenRatio(
      from: point, screenSize: mainScreenSize, screenScale: mainScreenScale)
  }

  func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws {
    guard let usage = button.dtuhidUsage else {
      throw FBSimulatorHIDError.notImplementedOnDTUHIDTransport(
        operation: "sendButton(.applePay) — Apple Pay is a double side-button press, not a single HID usage; send two .sideButton presses instead")
    }
    if hold == .anyInput { await awaitSetUpBeforeFirstInput() }
    try await send(CoreDeviceHIDMessage.button(page: UInt64(usage.page), usage: UInt64(usage.code), down: direction == .down))
  }

  func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws {
    await awaitSetUpBeforeFirstInput()
    if try await hardwareKeyboard?.send(direction: direction, keyCode: keyCode, isText: isTypingText) == true { return }
    try await send(CoreDeviceHIDMessage.key(UInt64(keyCode), down: direction == .down))
  }

  // MARK: Connection set-up

  /// Holds the first input of a new connection until the simulator's log says the connection is
  /// set up or `setUpTimeout` has passed since the connection opened, whichever comes first.
  /// Returns at once on every later input, and on a connection whose caller asked for no hold.
  ///
  /// Keys that reach `dtuhidd` while it is still opening the connection's devices stall that set-up
  /// (measured on iOS 27.3). Two faults follow. `backboardd` can attach the touchscreen unusable
  /// and then ignore every touch the connection sends, while the guest barrier still answers. And
  /// on a simulator whose set-up has slowed, a long first text times out at the guest barrier with
  /// part of it typed. Neither can be repaired afterwards, so the keys wait for set-up instead.
  ///
  /// A touch or button sent that early is not lost: `dtuhidd` keeps it and delivers it when its
  /// device opens, while the guest barrier has long answered. That was 45 ms after the connection
  /// began on a fresh boot and 190 ms after 350 connections in one boot (iPad, iOS 27.3). A caller
  /// that reads the screen straight after the touch, as a batch does for its next step, then reads
  /// it before the touch has landed; `FBSimulatorDTUHIDFirstInputHold.anyInput` holds those too.
  func awaitSetUpBeforeFirstInput() async {
    guard hold != .none, !setUpAwaited else { return }
    setUpAwaited = true
    let logger = FBControlCoreGlobalConfiguration.defaultLogger
    let started = ProcessInfo.processInfo.systemUptime
    let deadline = openedUptime + setUpTimeout
    guard started < deadline else { return }
    // A reader that was not attached when the connection opened has missed its lines for good.
    if let setUp, setUpLogWasLive {
      let index = setUp.index, processes = setUp.processes
      if await setUp.log.wait(timeout: deadline - started, until: { $0.setUp(at: index, of: processes)?.isComplete == true }) {
        logger.log("DTUHID first input: connection set up, waited \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms")
        return
      }
    }
    // The wait above returns early when the reader has stopped; the clock still has to run out.
    let remaining = deadline - ProcessInfo.processInfo.systemUptime
    if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
    logger.log("DTUHID first input: the log did not report the connection set up; sent after \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms")
  }

  /// Throws before a touch that the simulator has said it will ignore, so the caller can close this
  /// connection and the next input opens a new one. A touchscreen with no verdict yet takes the touch as before: touches sent
  /// while the devices open are held by `dtuhidd` and delivered, and only keys disturb set-up.
  func requireUsableTouchscreen() async throws { try refuseIgnoredTouch() }

  func willSend(typingText: Bool) async { isTypingText = typingText }

  private func refuseIgnoredTouch() throws {
    guard let setUp, !touchscreenKnownUsable else { return }
    guard let usable = setUp.log.snapshot.setUp(at: setUp.index, of: setUp.processes)?.touchscreenUsable else { return }
    guard usable else { throw FBSimulatorHIDError.dtuhidTouchscreenUnusable }
    touchscreenKnownUsable = true
  }

  /// Release only input recorded by the owning session, using its original connection.
  /// Normal input remains closed. These requests retain the same host and guest proof.
  func releaseOwnedInput(_ release: FBSimulatorHIDOwnedRelease) async throws {
    switch release {
    case let .touch(point):
      try await send(touch(point, nil) { contact.eventType(for: .up) }, ownedRelease: true)
    case let .pair(first, second):
      try await send(touch(first, second) { twoFingerContact.eventType(for: .up) }, ownedRelease: true)
    case let .key(code):
      if try await hardwareKeyboard?.send(direction: .up, keyCode: code, ownedRelease: true) == true { return }
      try await send(CoreDeviceHIDMessage.key(UInt64(code), down: false), ownedRelease: true)
    case let .button(button):
      guard let usage = button.dtuhidUsage else {
        throw FBSimulatorHIDError.notImplementedOnDTUHIDTransport(operation: "Owned Apple Pay release")
      }
      try await send(CoreDeviceHIDMessage.button(page: UInt64(usage.page), usage: UInt64(usage.code), down: false),
                     ownedRelease: true)
    }
  }

  // MARK: Sending

  /// Bounds host enqueue and the separate guest service reply. A failed session send closes
  /// normal input admission but preserves the connection for owned UP cleanup only. Other
  /// transports, XPC errors and failed cleanup still cancel the connection. A guest reply
  /// confirms service order; it does not confirm a UIKit event or an application effect.
  func send(_ message: [String: RemoteXPCValue], ownedRelease: Bool = false) async throws {
    latestSendEvidence = FBSimulatorHIDSendEvidence(messageType: message["messageType"]?.stringValue ?? "",
      startedUptime: ProcessInfo.processInfo.systemUptime)
    var phase = "hostEnqueue"
    do {
      let object = RemoteXPCValue.dictionary(message).xpcObject
      try await enqueueGate.perform(ownedRelease: ownedRelease) { connection.send(object, completion: $0) }
      latestSendEvidence?.hostEnqueueCompletedUptime = ProcessInfo.processInfo.systemUptime
      phase = "guestBarrier"
      latestSendEvidence?.guestBarrierStartedUptime = ProcessInfo.processInfo.systemUptime
      try await enqueueGate.performResult(operation: "DTUHID guest barrier", ownedRelease: ownedRelease) {
        connection.sendGuestBarrier(completion: $0)
      }
      latestSendEvidence?.guestBarrierCompletedUptime = ProcessInfo.processInfo.systemUptime
    } catch {
      latestSendEvidence?.failedUptime = ProcessInfo.processInfo.systemUptime
      latestSendEvidence?.failurePhase = phase
      latestSendEvidence?.errorDescription = String(describing: error)
      throw error
    }
  }

  /// Keeps the connection alive for `drainNanos` after a dispatched gesture. This wait does not
  /// acknowledge guest consumption. It runs once per send, not after every primitive.
  func flush() async throws {
    try? await Task.sleep(nanoseconds: Self.drainNanos)
  }

  /// Waits out what is left of `drainNanos` since the last dispatch, and nothing when no input
  /// was sent. A caller that keeps one connection for several events needs the keepalive only
  /// before the connection goes away, not after each event.
  func waitBeforeDisconnect() async throws {
    let remaining = max(enqueueGate.remainingDisconnectDrain, hardwareKeyboard?.remainingDisconnectDrain ?? 0)
    guard remaining > 0 else { return }
    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
  }

}

/// Which first input of a new connection waits for the simulator to set the connection up.
enum FBSimulatorDTUHIDFirstInputHold: Sendable {
  case none
  /// The first key. Touches and buttons go out at once.
  case key
  /// The first input of any kind.
  case anyInput
}

/// A connection's place in the simulator's set-up log.
struct FBSimulatorDTUHIDSetUpWatch: Sendable {
  let log: FBSimulatorDTUHIDSetUpLog
  /// The simulator's processes whose lines are this connection's.
  let processes: FBSimulatorDTUHIDSetUpProcesses
  /// How many of the simulator's connections the log had reported before this one was opened;
  /// this one is the next.
  let index: Int

  /// For a connection that is about to be opened. The reader stops itself once it has shown this
  /// connection set up.
  init(watching log: FBSimulatorDTUHIDSetUpLog, processes: FBSimulatorDTUHIDSetUpProcesses) {
    self.log = log
    self.processes = processes
    index = log.snapshot.sessionCount(of: processes)
    log.stop(afterUsableSetUpAt: index, of: processes)
  }
}

/// XPC permits send and cancellation from different threads. The handle never changes.
final class FBSimulatorDTUHIDConnection: @unchecked Sendable {
  private let value: xpc_connection_t
  init(_ value: xpc_connection_t) { self.value = value }
  deinit { xpc_connection_cancel(value) }
  func start(gate: FBSimulatorDTUHIDEnqueueGate) {
    xpc_connection_set_event_handler(value) { [weak gate] event in
      if xpc_get_type(event) == XPC_TYPE_ERROR { gate?.disconnect() }
    }
    xpc_connection_resume(value)
  }
  func send(_ object: xpc_object_t, completion: @escaping @Sendable () -> Void) {
    xpc_connection_send_message(value, object)
    xpc_connection_send_barrier(value, completion)
  }
  func sendGuestBarrier(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    request(FBSimulatorDTUHIDGuestBarrier.request(), validate: FBSimulatorDTUHIDGuestBarrier.validate(reply:), completion: completion)
  }
  func request(_ object: xpc_object_t, validate: @escaping @Sendable (xpc_object_t) throws -> Void,
               completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    xpc_connection_send_message_with_reply(value, object, DispatchQueue.global(qos: .userInitiated)) { reply in
      completion(Result { try validate(reply) })
    }
  }
  func disconnect() { xpc_connection_cancel(value) }
}

enum FBSimulatorDTUHIDEnqueueError: Error { case connectionClosed, invalidBarrierReply }

/// A one-field request sent after each touch. The installed dtuhidd handler
/// creates and sends a reply before returning from the barrier branch. No UI result is encoded.
enum FBSimulatorDTUHIDGuestBarrier {
  static func request() -> xpc_object_t {
    let request = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_bool(request, "isBarrier", true)
    return request
  }

  static func validate(reply: xpc_object_t) throws {
    if xpc_get_type(reply) == XPC_TYPE_ERROR {
      throw FBSimulatorDTUHIDEnqueueError.connectionClosed
    }
    guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else {
      throw FBSimulatorDTUHIDEnqueueError.invalidBarrierReply
    }
  }
}

/// One connection owner for pending barriers, caller cancellation, timeout, and disconnect.
/// All mutable fields use the lock. The start closure only enqueues; it must not wait for completion.
/// Callback completion uses a separate one-shot result, so synchronous and late callbacks are safe.
final class FBSimulatorDTUHIDEnqueueGate: @unchecked Sendable {
  private let lock = NSLock()
  private let cancelConnection: @Sendable () -> Void
  private enum Admission { case open, ownedReleaseOnly, closed }
  private var admission = Admission.open
  private let retainForOwnedCleanup: Bool
  private let disconnectDrainSeconds: TimeInterval
  private var lastDispatchUptime: TimeInterval?
  private var pending: [UUID: FBSimulatorBoundedResult<Void>] = [:]

  /// `disconnectDrainSeconds` keeps the XPC connection alive after the last dispatched message
  /// before it is cancelled. Admission still closes at once; only the cancel waits.
  init(retainForOwnedCleanup: Bool = false, disconnectDrainSeconds: TimeInterval = 0,
       disconnect: @escaping @Sendable () -> Void) {
    self.retainForOwnedCleanup = retainForOwnedCleanup
    self.disconnectDrainSeconds = disconnectDrainSeconds
    cancelConnection = disconnect
  }

  /// The initial service request carries no input. Own cancellation before, during and after
  /// the reply so an unsuccessful open cannot leave a live connection behind.
  func performInitialGuestBarrier(timeout: TimeInterval = 2,
      start: (@escaping @Sendable (Result<Void, Error>) -> Void) -> Void) async throws {
    do {
      try Task.checkCancellation()
      try await performResult(timeout: timeout, operation: "DTUHID initial guest barrier", start: start)
      try Task.checkCancellation()
    } catch {
      disconnect()
      throw error
    }
  }

  func perform(timeout: TimeInterval = 2, ownedRelease: Bool = false,
               start: (@escaping @Sendable () -> Void) -> Void) async throws {
    try await performResult(timeout: timeout, operation: "DTUHID host enqueue", ownedRelease: ownedRelease) { finish in
      start { finish(.success(())) }
    }
  }

  func performResult(timeout: TimeInterval = 2, operation: String, ownedRelease: Bool = false,
                     start: (@escaping @Sendable (Result<Void, Error>) -> Void) -> Void) async throws {
    if ownedRelease { stopInput() }
    let identifier = UUID()
    let result = FBSimulatorBoundedResult<Void>()
    defer { remove(identifier) }
    do {
      try await result.value(timeout: timeout, operation: operation) { finish in
        lock.lock()
        guard admission == .open || (ownedRelease && retainForOwnedCleanup && admission == .ownedReleaseOnly) else {
          lock.unlock()
          finish(.failure(FBSimulatorDTUHIDEnqueueError.connectionClosed))
          return
        }
        pending[identifier] = result
        lastDispatchUptime = ProcessInfo.processInfo.systemUptime
        start(finish)
        lock.unlock()
      }
    } catch {
      // Stop the failed operation before returning. Only the owning session may then send
      // UP cleanup, on this same connection. A failed cleanup cannot reopen the connection.
      if retainForOwnedCleanup && !ownedRelease { stopInput() }
      else { disconnect() }
      throw error
    }
  }

  var acceptsInput: Bool {
    lock.lock()
    defer { lock.unlock() }
    return admission == .open
  }

  /// How long the connection still has to stay open for the last dispatched message; 0 when
  /// nothing was dispatched.
  var remainingDisconnectDrain: TimeInterval {
    lock.lock()
    defer { lock.unlock() }
    guard let lastDispatchUptime else { return 0 }
    return max(0, lastDispatchUptime + disconnectDrainSeconds - ProcessInfo.processInfo.systemUptime)
  }

  private func remove(_ identifier: UUID) {
    lock.lock(); pending.removeValue(forKey: identifier); lock.unlock()
  }

  private func stopInput() {
    lock.lock()
    guard admission == .open else { lock.unlock(); return }
    admission = .ownedReleaseOnly
    let waiting = Array(pending.values)
    pending.removeAll()
    lock.unlock()
    for result in waiting { result.finish(.failure(FBSimulatorDTUHIDEnqueueError.connectionClosed)) }
  }

  /// Admission closes now. The connection is cancelled once `disconnectDrainSeconds` have passed
  /// since the last dispatch, so the guest can consume input that has already been sent. The
  /// scheduled cancel retains the connection until then.
  func disconnect() {
    lock.lock()
    guard admission != .closed else { lock.unlock(); return }
    admission = .closed
    let waiting = Array(pending.values)
    pending.removeAll()
    let remaining = lastDispatchUptime.map { $0 + disconnectDrainSeconds - ProcessInfo.processInfo.systemUptime } ?? 0
    lock.unlock()
    if remaining > 0 {
      let cancel = cancelConnection
      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + remaining) { cancel() }
    } else {
      cancelConnection()
    }
    for result in waiting { result.finish(.failure(FBSimulatorDTUHIDEnqueueError.connectionClosed)) }
  }
}

// MARK: - Button usage mapping

extension FBSimulatorHIDButton {

  /// The HID usage (page, code) that drives this hardware button via `dtuhidd`'s `mainScreenButtons`
  /// service. All live-confirmed against a booted Xcode 27 / iOS 26 simulator (Consumer page 0x0C).
  /// Apple Pay has no single usage — it is a double-press of the side button — so it is nil.
  public var dtuhidUsage: (page: UInt16, code: UInt16)? {
    switch self {
    case .homeButton:
      return (0x0C, 0x40) // Consumer: Menu
    case .lock:
      return (0x0C, 0x30) // Consumer: Power
    case .sideButton:
      return (0x0C, 0x30) // the side button is the power/lock button
    case .siri:
      return (0x0C, 0xCF) // Consumer: Voice Command
    case .applePay:
      return nil // double-press of the side button; not a single HID usage
    }
  }
}
