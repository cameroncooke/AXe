/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
import Foundation

/// Selects which transport an `FBSimulatorHID` uses for the touch / button / keyboard primitives.
public enum FBSimulatorHIDTransportType: Equatable, Sendable {
  /// The legacy Indigo path via SimulatorKit's runtime-only `SimDeviceLegacyHIDClient`.
  case indigo
  /// The modern DTUHID path via the `dtuhidd` daemon (Xcode 27 / iOS 26+).
  case dtuhid
}

/// A transport for the Indigo-family HID primitives (touch, two-finger touch, button, keyboard).
///
/// `FBSimulatorHID` routes exactly these four primitives through the selected transport. Device
/// orientation, lock, shake, and the in-call status bar are not transport-switchable and stay on
/// `FBSimulatorHID`'s Purple / Darwin paths.
///
/// Conformers serialize their own sends, so the protocol refines `Sendable`.
public protocol FBSimulatorHIDTransport: Sendable {
  /// Tears down any resources held by the transport.
  func disconnect()
  /// Sends a single-finger touch at the given point (in points).
  func sendTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double) async throws
  /// Sends a two-finger touch (for multi-touch gestures) at the given points (in points).
  func sendTwoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint) async throws
  /// Sends a hardware button event.
  func sendButton(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton) async throws
  /// Sends a keyboard key event.
  func sendKeyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32) async throws
  /// Drains the transport so the daemon consumes what was sent before the connection is torn down.
  /// `FBSimulatorHIDSession` calls it once when a session without a transport owner completes, and
  /// once after it releases owned input during cleanup.
  func flush() async throws
  /// Waits before a disconnect, for a caller that sent several events on one connection, such as
  /// `FBSimulatorHID.waitBeforeDisconnect()` after a stroke. Defaults to one `flush()`.
  func waitBeforeDisconnect() async throws
  /// Throws when the transport knows the simulator would ignore a touch sent now, so a caller can
  /// find out before it records the touch as begun. Defaults to never throwing.
  func requireUsableTouchscreen() async throws
  /// Says before a request's first event whether its keys type text. Defaults to nothing.
  func willSend(typingText: Bool) async
}

public extension FBSimulatorHIDTransport {
  func waitBeforeDisconnect() async throws { try await flush() }
  func requireUsableTouchscreen() async throws {}
  func willSend(typingText: Bool) async {}
}

/// A transport that can mark one touch as coming from a screen edge.
public protocol FBSimulatorHIDEdgeTouchTransport: Sendable {
  func sendEdgeTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double,
                     edge: FBSimulatorHIDLogicalEdge, ownedRelease: Bool) async throws
}

extension FBSimulatorHIDTransport {
  func sendEdgeTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double,
                     edge: FBSimulatorHIDLogicalEdge, ownedRelease: Bool = false) async throws {
    guard let transport = self as? any FBSimulatorHIDEdgeTouchTransport else {
      throw FBSimulatorHIDSessionError.invalidEvent("This transport does not support edge touches")
    }
    try await transport.sendEdgeTouch(direction: direction, x: x, y: y, edge: edge, ownedRelease: ownedRelease)
  }
}

/// Only the session's owned state can construct these release requests. No DOWN is representable.
@frozen public enum FBSimulatorHIDOwnedRelease: Sendable {
  case touch(CGPoint)
  case pair(CGPoint, CGPoint)
  case key(UInt32)
  case button(FBSimulatorHIDButton)
}

/// Keeps normal input closed after failure while allowing release on the original connection.
public protocol FBSimulatorHIDOwnedCleanupTransport: Sendable {
  func releaseOwnedInput(_ release: FBSimulatorHIDOwnedRelease) async throws
}
