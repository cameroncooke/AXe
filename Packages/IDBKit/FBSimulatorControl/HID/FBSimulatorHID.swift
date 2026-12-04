/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

@preconcurrency import CoreSimulator
import Darwin
@preconcurrency import FBControlCore
import Foundation

/**
 The HID abstraction layer for a Simulator.

 Touch, button, and keyboard events are delivered through a pluggable `FBSimulatorHIDTransport`
 (the legacy Indigo `SimDeviceLegacyHIDClient` path by default). The remaining event families are
 not transport-switchable and are sent directly from here:

 1. PurpleWorkspacePort — for GSEvent-based events (e.g., device orientation changes).
    Payloads are constructed by `FBSimulatorPurpleHID` and sent via raw `mach_msg`.
    Guest-side: `GraphicsServices._PurpleEventCallback` → backboardd.

 2. Darwin notifications — e.g. shake, in-call status bar — posted via the SimDevice.

 See `Indigo.h` and `GSEvent.h` for wire format documentation.

 Indigo-family sends are serialized by the transport, so the type is `@unchecked Sendable`.
 */
public final class FBSimulatorHID: CustomStringConvertible, @unchecked Sendable {

  /// Default Mach send timeout (in milliseconds) for the `sendPurpleEvent:` convenience wrapper.
  /// Healthy round-trips return in low single-digit milliseconds; 2000ms absorbs scheduler jitter
  /// while bounding the wedge condition where SpringBoard's PurpleWorkspacePort receive queue fills.
  private static let defaultPurpleSendTimeoutMs: mach_msg_timeout_t = 2000

  // MARK: Properties

  /// The transport for the touch / button / keyboard primitives.
  private let transport: FBSimulatorHIDTransport
  /// The Purple/GSEvent payload builder (orientation, lock).
  public let purple: FBSimulatorPurpleHID

  private weak var simulator: FBSimulator?
  /// The transport selected for touch, button, and keyboard primitives.
  public let transportType: FBSimulatorHIDTransportType

  // MARK: Initializers

  /**
   Creates a `FBSimulatorHID` for the provided Simulator.

   `transport` selects the HID path. When `nil` (the default) it is resolved with
   `FBSimulator.defaultHIDTransport` — the DTUHID transport when an active `dtuhidd` has suppressed
   the legacy HID, and the legacy Indigo path otherwise — so a caller that does not care gets a
   working transport without choosing one. Pass an explicit value to force a specific transport. Will
   fail if the chosen transport cannot be established for the provided Simulator (registration may
   need to occur prior to booting).
   */
  public convenience init(
    for simulator: FBSimulator, transport transportType: FBSimulatorHIDTransportType? = nil
  ) throws {
    let resolvedTransportType = transportType ?? simulator.defaultHIDTransport
    let transport: FBSimulatorHIDTransport
    switch resolvedTransportType {
    case .indigo:
      transport = try FBSimulatorIndigoHIDTransport.indigo(for: simulator)
    case .dtuhid:
      transport = try FBSimulatorDTUHIDTransport.dtuhid(for: simulator)
    }
    self.init(transport: transport, transportType: resolvedTransportType, purple: FBSimulatorPurpleHID(), simulator: simulator)
  }

  /// How long a new connection waits for the guest service before any input is sent.
  /// Measured on Xcode 27.2: the guest serves a connection opened straight after another one's
  /// Home press 0.7 to 1 s late, and 3.1 to 3.3 s late on a simulator that had taken input for
  /// hours; after an owned session that held a contact it was 3.5 to 4.3 s late there. Input sent
  /// on a connection that is closed before the guest reaches it is lost.
  static let connectionReadyTimeout: TimeInterval = 10

  /// Opens the default transport and, on DTUHID, waits for the guest service to answer a request
  /// that carries no input, so the caller's first input is not sent to a service that has not
  /// reached this connection yet. There is no reconnect: each abandoned connection adds to the
  /// guest's backlog.
  public static func ready(for simulator: FBSimulator) async throws -> FBSimulatorHID {
    let hid = try FBSimulatorHID(for: simulator)
    if let dtuhid = hid.transport as? FBSimulatorDTUHIDTransport {
      try await dtuhid.prepareConnection(timeout: connectionReadyTimeout)
    }
    return hid
  }

  /// Starts the simulator's `dtuhidd`, which launchd runs only once something connects to it, and
  /// returns once the guest service has answered a request that carries no input. The connection is
  /// then closed and the daemon keeps running for the rest of the boot. Throws when the simulator has
  /// no DTUHID service (Xcode 26) or the service does not answer within `timeout`.
  public static func startDTUHIDService(for simulator: FBSimulator, timeout: TimeInterval) async throws {
    let transport = try FBSimulatorDTUHIDTransport.dtuhid(for: simulator)
    defer { transport.disconnect() }
    try await transport.prepareConnection(timeout: timeout)
  }

  /// Creates an explicitly targeted DTUHID connection using current measured display geometry.
  /// Existing event coordinates must be oriented logical display points. Refresh the connection
  /// after a display or orientation change; this context does not track runtime changes itself.
  public convenience init(for simulator: FBSimulator, displayContext: FBSimulatorHIDDisplayContext) throws {
    let transport = try FBSimulatorDTUHIDTransport.dtuhid(for: simulator, displayContext: displayContext)
    self.init(transport: transport, transportType: .dtuhid, purple: FBSimulatorPurpleHID(), simulator: simulator)
  }

  /// A connection aimed at one display, ready as `ready(for:)` makes the default one: its first
  /// input is not sent before the guest service has reached it. Measured on an iPhone Duo with
  /// iOS 27.2: the default connection's touches go to the outer screen even while the inner one is
  /// lit, and the first tap on a fresh aimed connection that has not waited is lost.
  public static func ready(for simulator: FBSimulator, displayContext: FBSimulatorHIDDisplayContext) async throws -> FBSimulatorHID {
    let hid = try FBSimulatorHID(for: simulator, displayContext: displayContext)
    if let dtuhid = hid.transport as? FBSimulatorDTUHIDTransport {
      try await dtuhid.prepareConnection(timeout: connectionReadyTimeout)
    }
    return hid
  }

  /// A ready DTUHID connection whose every touch carries an edge hint, as a system gesture that starts
  /// at a screen edge needs: without it a stroke from the bottom edge neither goes home nor opens the
  /// app switcher (iOS 27.3). `displayContext` aims it at one display; nil is the default display.
  /// `nativeEdge` is the edge of the panel in its native orientation.
  public static func ready(for simulator: FBSimulator, displayContext: FBSimulatorHIDDisplayContext?,
                           nativeEdge: FBSimulatorHIDNativeEdge) async throws -> FBSimulatorHID {
    let transport = try FBSimulatorDTUHIDTransport.dtuhid(for: simulator, displayContext: displayContext,
                                                          nativeEdge: nativeEdge)
    try await transport.prepareConnection(timeout: connectionReadyTimeout)
    return FBSimulatorHID(transport: transport, transportType: .dtuhid, purple: FBSimulatorPurpleHID(),
                          simulator: simulator)
  }

  private init(transport: FBSimulatorHIDTransport, transportType: FBSimulatorHIDTransportType, purple: FBSimulatorPurpleHID, simulator: FBSimulator) {
    self.transport = transport
    self.transportType = transportType
    self.purple = purple
    self.simulator = simulator
  }

  // MARK: Lifecycle

  /**
   Disconnects from the remote HID.
   */
  public func disconnect() {
    transport.disconnect()
  }

  // MARK: Indigo Event Send Primitives

  /// Sends a single-finger touch at the given point (in points).
  func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double) async throws {
    try await transport.sendTouch(direction: direction, x: x, y: y)
  }

  /// Sends a two-finger touch (for multi-touch gestures) at the given points (in points).
  func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws {
    try await transport.sendTwoFingerTouch(direction: direction, finger1: finger1, finger2: finger2)
  }

  /// Sends a hardware button event.
  func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws {
    try await transport.sendButton(direction: direction, button: button)
  }

  /// Sends a keyboard key event.
  func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws {
    try await transport.sendKeyboard(direction: direction, keyCode: keyCode)
  }

  /// Keeps the connection open for what is left of the transport's drain since the last input.
  /// Call it once after the last input, before disconnecting or exiting.
  public func waitBeforeDisconnect() async throws {
    try await transport.waitBeforeDisconnect()
  }

  // MARK: Purple / GSEvents

  /**
   Sends a raw mach message to the simulator's PurpleWorkspacePort using a default 2000ms send timeout.
   */
  public func sendPurpleEvent(_ data: Data) throws {
    try sendPurpleEvent(data, timeoutMs: FBSimulatorHID.defaultPurpleSendTimeoutMs)
  }

  /**
   Sends a raw mach message to the simulator's PurpleWorkspacePort, bounded by an explicit send-side timeout.
   The `msgh_remote_port` field is patched with the PurpleWorkspacePort looked up from the simulator's
   bootstrap namespace. The send always uses `mach_msg(MACH_SEND_TIMEOUT)`; on `MACH_SEND_TIMED_OUT` the
   kernel guarantees the message is not enqueued.
   */
  public func sendPurpleEvent(_ data: Data, timeoutMs: mach_msg_timeout_t) throws {
    guard let simulator else {
      throw FBSimulatorHIDError.simulatorDeallocatedForPurpleEvent
    }

    var lookupError: NSError?
    let purplePort = simulator.device.lookup("PurpleWorkspacePort", error: &lookupError)
    if purplePort == 0 {
      throw FBSimulatorHIDError.purpleWorkspacePortUnavailable(underlying: lookupError)
    }

    // Copy the payload and patch msgh_remote_port with the looked-up port.
    var mutableData = data
    let kr: kern_return_t = mutableData.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> kern_return_t in
      guard let base = buffer.baseAddress else { return KERN_FAILURE }
      let header = base.assumingMemoryBound(to: mach_msg_header_t.self)
      header.pointee.msgh_remote_port = purplePort
      return mach_msg(
        header,
        MACH_SEND_MSG | MACH_SEND_TIMEOUT,
        header.pointee.msgh_size,
        0,
        mach_port_t(MACH_PORT_NULL),
        timeoutMs,
        mach_port_t(MACH_PORT_NULL))
    }

    if kr == KERN_SUCCESS {
      return
    }
    if kr == MACH_SEND_TIMED_OUT {
      throw FBSimulatorHIDError.machSendTimedOut(
        port: purplePort, timeoutMs: timeoutMs, detail: String(cString: mach_error_string(kr)))
    }
    throw FBSimulatorHIDError.machSendFailed(
      port: purplePort, detail: String(cString: mach_error_string(kr)), code: kr)
  }

  // MARK: Darwin Notifications

  /**
   Posts a Darwin notification to the simulator (e.g. shake, in-call status bar). Synchronous.
   */
  public func postDarwinNotification(_ notificationName: String) throws {
    guard let simulator else {
      throw FBSimulatorHIDError.simulatorDeallocatedForDarwinNotification
    }
    try simulator.device.postDarwinNotification(notificationName)
  }

  // MARK: CustomStringConvertible

  public var description: String {
    "SimulatorKit HID"
  }
}
