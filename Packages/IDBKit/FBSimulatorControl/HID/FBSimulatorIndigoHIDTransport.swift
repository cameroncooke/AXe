/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
@preconcurrency import CoreSimulator
@preconcurrency import FBControlCore
import Foundation

/**
 The default HID transport (IndigoHIDRegistrationPort).

 Builds `IndigoMessage` payloads with `FBSimulatorIndigoHID` and delivers them through the runtime-only
 `SimDeviceLegacyHIDClient` (owned by `FBSimulatorIndigoHIDClient`). Guest-side:
 `SimHIDVirtualServiceManager` dispatches on eventKind + target. See `Indigo.h` for wire format.

 An `actor`, so sends are serialized by actor isolation (no `@unchecked Sendable`).
 */
actor FBSimulatorIndigoHIDTransport: FBSimulatorHIDTransport, FBSimulatorHIDEdgeTouchTransport {

  /// Delivers the built Indigo message bytes to the simulator. `Sendable`, so `disconnect()` can
  /// reach it from a `nonisolated` context.
  private let indigoClient: FBSimulatorIndigoHIDClient
  /// The Indigo payload builder (touch, button, keyboard).
  private let indigo: FBSimulatorIndigoHID
  /// The dimensions of the main screen.
  private let mainScreenSize: CGSize
  /// The scale of the main screen.
  private let mainScreenScale: Float
  /// Whether an active `dtuhidd` has suppressed this simulator's legacy keyboard HID, captured from
  /// `FBSimulator.isLegacyHIDSuppressed` when the transport is built. `sendKeyboard` fails loudly on
  /// it rather than typing into the void; the DTUHID transport is the workaround.
  private let legacyKeyboardSuppressed: Bool
  /// The screen a selected session measured, when it has one. Indigo addresses the main screen in
  /// portrait points, so a point given in the turned interface is turned back with it first.
  private let displayContext: FBSimulatorHIDDisplayContext?

  // MARK: Initializers

  /// Creates a transport for the provided Simulator, registering a HID client.
  /// Will fail if a HID Port could not be registered for the provided Simulator.
  /// Registration may need to occur prior to booting.
  static func indigo(for simulator: FBSimulator,
                     displayContext: FBSimulatorHIDDisplayContext? = nil) throws -> FBSimulatorIndigoHIDTransport {
    // Indigo takes a point as a share of the screen, and the points are those of the size the
    // screen is drawn at, which on an iPhone 12 mini or 13 mini is not the panel's (#110).
    let panel: CGSize = simulator.device.deviceType.mainScreenSize
    let drawn = FBSimulatorRenderCanvas.sizes(for: simulator).values.first { $0.panel == panel }?.canvas ?? panel
    return FBSimulatorIndigoHIDTransport(
      indigoClient: try FBSimulatorIndigoHIDClient(for: simulator.device),
      indigo: try FBSimulatorIndigoHID(),
      mainScreenSize: drawn,
      mainScreenScale: simulator.device.deviceType.mainScreenScale,
      legacyKeyboardSuppressed: simulator.isLegacyHIDSuppressed,
      displayContext: displayContext)
  }

  /// A point of the turned interface in the main screen's portrait points, as Indigo takes it. With no
  /// measured screen the point is already in portrait points, as the plain commands give it.
  static func portraitPoint(_ point: CGPoint, context: FBSimulatorHIDDisplayContext?) throws -> CGPoint {
    guard let context else { return point }
    return try context.nativePoint(from: point)
  }

  init(
    indigoClient: FBSimulatorIndigoHIDClient,
    indigo: FBSimulatorIndigoHID,
    mainScreenSize: CGSize,
    mainScreenScale: Float,
    legacyKeyboardSuppressed: Bool,
    displayContext: FBSimulatorHIDDisplayContext? = nil
  ) {
    self.displayContext = displayContext
    self.indigoClient = indigoClient
    self.indigo = indigo
    self.mainScreenSize = mainScreenSize
    self.mainScreenScale = mainScreenScale
    self.legacyKeyboardSuppressed = legacyKeyboardSuppressed
  }

  // MARK: FBSimulatorHIDTransport

  nonisolated func disconnect() {
    indigoClient.disconnect()
  }

  func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double) async throws {
    try await sendTouch(direction: direction, x: x, y: y, nativeEdge: .none)
  }

  func sendEdgeTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double, edge: FBSimulatorHIDLogicalEdge,
                     ownedRelease: Bool) async throws {
    try await sendTouch(direction: direction, x: x, y: y,
      nativeEdge: edge.nativeEdge(for: displayContext?.rotation ?? .rot0))
  }

  private func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double,
                         nativeEdge: FBSimulatorHIDNativeEdge) async throws {
    let point = try Self.portraitPoint(CGPoint(x: x, y: y), context: displayContext)
    try await indigoClient.send(
      indigo.touchScreenSize(mainScreenSize, screenScale: mainScreenScale, direction: direction,
        x: Double(point.x), y: Double(point.y), edge: nativeEdge))
  }

  func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws {
    try await indigoClient.send(
      indigo.twoFingerTouchScreenSize(
        mainScreenSize, screenScale: mainScreenScale, direction: direction,
        finger1: try Self.portraitPoint(finger1, context: displayContext),
        finger2: try Self.portraitPoint(finger2, context: displayContext)))
  }

  func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws {
    try await indigoClient.send(indigo.button(with: direction, button: button))
  }

  func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws {
    // On Xcode 27 (CoreSimulator-1155.4)+ an active dtuhidd disconnects the legacy
    // `ExternalKeyboardService`, so legacy keyboard events deliver byte-correctly but produce no
    // text. Fail loudly rather than typing into the void — the DTUHID transport is the workaround.
    if legacyKeyboardSuppressed {
      throw FBSimulatorHIDError.keyboardSuppressedByActiveDTUHIDD
    }
    try await indigoClient.send(indigo.keyboard(with: direction, keyCode: keyCode))
  }

  /// No-op: the legacy client awaits delivery on every `send`, so there is nothing left to drain.
  func flush() async throws {}
}
