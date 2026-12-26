/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
import FBControlCore
import Foundation

public let DEFAULT_SWIPE_DELTA: Double = 10.0

private let shakeDarwinNotification = "com.apple.UIKit.SimulatorShake"
private let inCallStatusBarNotification = "com.apple.iphonesimulator.toggleincallstatusbar"

// MARK: - FBSimulatorHIDEvent

/// A HID event that can be sent to a Simulator. A discriminated union of the primitive
/// payloads (touch, button, keyboard, two-finger touch, orientation, shake, lock, in-call
/// status bar, delay) plus a `composite` of ordered events.
// All payloads are immutable Sendable value types. No transport handle is stored in an event.
public indirect enum FBSimulatorHIDEvent: Equatable, Hashable, Codable, Sendable {
  case touch(direction: FBSimulatorHIDDirection, x: Double, y: Double)
  case edgeTouch(direction: FBSimulatorHIDDirection, x: Double, y: Double, edge: FBSimulatorHIDLogicalEdge)
  case button(direction: FBSimulatorHIDDirection, button: FBSimulatorHIDButton)
  case keyboard(direction: FBSimulatorHIDDirection, keyCode: UInt32)
  case twoFingerTouch(direction: FBSimulatorHIDDirection, finger1: CGPoint, finger2: CGPoint)
  case delay(TimeInterval)
  case deviceOrientation(FBSimulatorHIDDeviceOrientation)
  case shake
  case toggleInCallStatusBar
  case lockDevice
  case composite([FBSimulatorHIDEvent])

  /// For a `.composite` event, its ordered sub-events; otherwise `nil`.
  public var subEvents: [FBSimulatorHIDEvent]? {
    guard case let .composite(events) = self else {
      return nil
    }
    return events
  }
}

// MARK: - Dispatch

public extension FBSimulatorHIDEvent {

  /// Sends the event on the provided HID, completing when delivery is acknowledged.
  /// A `.composite` sends its sub-events in order; `.delay` suspends the task.
  func sendAsync(on hid: FBSimulatorHID) async throws {
    switch self {
    case let .touch(direction, x, y):
      try await hid.sendTouch(direction: direction, x: x, y: y)
    case let .edgeTouch(direction, x, y, edge):
      try await hid.sendEdgeTouch(direction: direction, x: x, y: y, edge: edge)
    case let .button(direction, button):
      try await hid.sendButton(direction: direction, button: button)
    case let .keyboard(direction, keyCode):
      try await hid.sendKeyboard(direction: direction, keyCode: keyCode)
    case let .twoFingerTouch(direction, finger1, finger2):
      try await hid.sendTwoFingerTouch(direction: direction, finger1: finger1, finger2: finger2)
    case let .delay(duration):
      try await Task.sleep(nanoseconds: UInt64(max(0, duration) * 1_000_000_000))
    case let .deviceOrientation(orientation):
      try hid.sendPurpleEvent(hid.purple.orientationEvent(orientation))
    case .shake:
      try hid.postDarwinNotification(shakeDarwinNotification)
    case .toggleInCallStatusBar:
      try hid.postDarwinNotification(inCallStatusBarNotification)
    case .lockDevice:
      try hid.sendPurpleEvent(hid.purple.lockDeviceEvent())
    case let .composite(events):
      for event in events {
        try await event.sendAsync(on: hid)
      }
    }
  }
}

// MARK: - Transport adaptation

extension FBSimulatorHIDEvent {
  private static let dtuhidApplePayInterPressDelay: TimeInterval = 0.15

  /// Keyboard events are sent back to back, as upstream IDB sends them: every DTUHID send already
  /// waits for the host enqueue and the guest's barrier reply, and the connection is held open after
  /// the last send. A fixed wait after every key (10 ms, plus 50 ms after the sequence) is not added:
  /// typing 30 characters took 0.17 s instead of 1.04 s without it, with exact text and no event
  /// dropped by `dtuhidd`.
  func event(for transportType: FBSimulatorHIDTransportType) -> FBSimulatorHIDEvent {
    guard transportType == .dtuhid else {
      return self
    }
    return replacingApplePayPresses(in: self)
  }

  private func replacingApplePayPresses(in event: FBSimulatorHIDEvent) -> FBSimulatorHIDEvent {
    guard case let .composite(events) = event else {
      return event
    }

    var rewritten: [FBSimulatorHIDEvent] = []
    var index = events.startIndex

    while index < events.endIndex {
      guard case .button(direction: .down, button: .applePay) = events[index],
            let releaseIndex = events[index...].firstIndex(where: {
              if case .button(direction: .up, button: .applePay) = $0 {
                return true
              }
              return false
            }),
            events[events.index(after: index)..<releaseIndex].allSatisfy(isDurationOnly) else {
        rewritten.append(replacingApplePayPresses(in: events[index]))
        index = events.index(after: index)
        continue
      }

      // The caller's hold duration is one command-level invariant, so each physical side-button
      // press receives half of every duration-bearing delay instead of duplicating the duration.
      let press = events[index...releaseIndex].map { applePayPressEvent(from: $0) }
      rewritten.append(contentsOf: press)
      rewritten.append(.delay(Self.dtuhidApplePayInterPressDelay))
      rewritten.append(contentsOf: press)
      index = events.index(after: releaseIndex)
    }

    return .composite(rewritten)
  }

  private func applePayPressEvent(from event: FBSimulatorHIDEvent) -> FBSimulatorHIDEvent {
    switch event {
    case let .button(direction, button) where button == .applePay:
      return .button(direction: direction, button: .sideButton)
    case let .delay(duration):
      return .delay(duration / 2)
    case let .composite(events):
      return .composite(events.map { applePayPressEvent(from: $0) })
    default:
      return event
    }
  }

  private func isDurationOnly(_ event: FBSimulatorHIDEvent) -> Bool {
    switch event {
    case .delay:
      return true
    case let .composite(events):
      return events.allSatisfy(isDurationOnly)
    default:
      return false
    }
  }
}

// MARK: - Factories

public extension FBSimulatorHIDEvent {

  // Single-payload events use the enum cases directly (`.touch(direction:x:y:)`,
  // `.button(direction:button:)`, `.keyboard(direction:keyCode:)`, `.delay(_:)`,
  // `.deviceOrientation(_:)`, `.shake`, `.lockDevice`, `.toggleInCallStatusBar`, `.composite(_:)`).
  // Only composites with real construction logic are wrapped here.

  static func touch(direction: FBSimulatorHIDDirection, x: Double, y: Double,
                    edge: FBSimulatorHIDLogicalEdge?) -> FBSimulatorHIDEvent {
    if let edge { return .edgeTouch(direction: direction, x: x, y: y, edge: edge) }
    return .touch(direction: direction, x: x, y: y)
  }

  /// How long a plain tap rests on the screen. A touch lifted in the frame it went down in is not
  /// always taken as a tap: with no rest a switch flipped about one time in six, with 0.015 s 18 in
  /// 20, and from 0.02 s every time (UIKit and SwiftUI switches, iOS 26.5 and 27.3 simulators).
  static let tapRest = 0.03

  static func tapAt(x: Double, y: Double) -> FBSimulatorHIDEvent {
    tapAt(x: x, y: y, duration: tapRest)
  }

  static func tapAt(x: Double, y: Double, duration: Double) -> FBSimulatorHIDEvent {
    .composite([
      .touch(direction: .down, x: x, y: y),
      .delay(duration),
      .touch(direction: .up, x: x, y: y),
    ])
  }

  static func shortButtonPress(_ button: FBSimulatorHIDButton) -> FBSimulatorHIDEvent {
    .composite([
      .button(direction: .down, button: button),
      .button(direction: .up, button: button),
    ])
  }

  static func shortKeyPress(_ keyCode: UInt32) -> FBSimulatorHIDEvent {
    .composite([
      .keyboard(direction: .down, keyCode: keyCode),
      .keyboard(direction: .up, keyCode: keyCode),
    ])
  }

  static func swipe(
    _ xStart: Double, yStart: Double, xEnd: Double, yEnd: Double, delta: Double, duration: Double,
    edge: FBSimulatorHIDLogicalEdge? = nil
  ) -> FBSimulatorHIDEvent {
    var events: [FBSimulatorHIDEvent] = []
    let distance = sqrt(pow(yEnd - yStart, 2) + pow(xEnd - xStart, 2))
    var effectiveDelta = delta
    if effectiveDelta <= 0.0 {
      effectiveDelta = DEFAULT_SWIPE_DELTA
    }
    var steps = Int(distance / effectiveDelta)
    if steps == 0, distance.isFinite, distance > 0, effectiveDelta.isFinite {
      steps = 1
    }

    let dx = (xEnd - xStart) / Double(steps)
    let dy = (yEnd - yStart) / Double(steps)

    let stepDelay = duration / Double(steps + 2)
    for i in 0...steps {
      events.append(.touch(direction: .down, x: xStart + dx * Double(i), y: yStart + dy * Double(i), edge: edge))
      events.append(.delay(stepDelay))
    }
    // Add an additional touch down event at the end of the swipe to avoid inertial scroll on arm simulators.
    events.append(.touch(direction: .down, x: xStart + dx * Double(steps), y: yStart + dy * Double(steps), edge: edge))
    events.append(.delay(stepDelay))

    events.append(.touch(direction: .up, x: xEnd, y: yEnd, edge: edge))

    return .composite(events)
  }

}

// MARK: - CustomStringConvertible

extension FBSimulatorHIDEvent: CustomStringConvertible {
  public var description: String {
    switch self {
    case let .touch(direction, x, y):
      guard shouldLogHIDEventDetails() else { return "Touch <hidden>" }
      return "Touch \(direction.name) at (\(UInt(x)),\(UInt(y)))"
    case let .edgeTouch(direction, x, y, edge):
      guard shouldLogHIDEventDetails() else { return "Edge touch <hidden>" }
      return "\(edge) edge touch \(direction.name) at (\(UInt(x)),\(UInt(y)))"
    case let .button(direction, button):
      guard shouldLogHIDEventDetails() else { return "Button <hidden>" }
      return "Button \(button.name) \(direction.name)"
    case let .keyboard(direction, keyCode):
      guard shouldLogHIDEventDetails() else { return "Key <hidden>" }
      return "Keyboard Code=\(keyCode) \(direction.name)"
    case let .twoFingerTouch(direction, finger1, finger2):
      guard shouldLogHIDEventDetails() else { return "TwoFingerTouch <hidden>" }
      return "TwoFingerTouch \(direction.name) at (\(finger1.x),\(finger1.y)) (\(finger2.x),\(finger2.y))"
    case let .delay(duration):
      return "Delay for \(duration)"
    case let .deviceOrientation(orientation):
      return "Set Orientation \(orientation.name)"
    case .shake:
      return "Shake"
    case .toggleInCallStatusBar:
      return "Toggle In-Call Status Bar"
    case .lockDevice:
      return "Lock Device"
    case let .composite(events):
      return "Composite [\(events.map { $0.description }.joined(separator: ", "))]"
    }
  }
}

// MARK: - Private helpers

private func shouldLogHIDEventDetails() -> Bool {
  ProcessInfo.processInfo.environment["FBSIMULATORCONTROL_LOG_HID_DETAILS"]?.boolValue ?? false
}

private extension String {
  var boolValue: Bool {
    (self as NSString).boolValue
  }
}
