/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import Foundation
import XPC

/**
 A hardware keyboard in the guest, attached while Full Keyboard Access is on (#121).

 The digitizer service's keys come from a keyboard `dtuhidd` creates as a software one, so
 `backboardd` attaches no hardware keyboard for them. Apps still get those keys, but Full Keyboard
 Access takes its commands from a hardware keyboard only, and ignored every key AXe sent. This one
 is created on `dtuhidd`'s universal HID service with the Generic Desktop / Keyboard usage, as in
 idb's commit 2ada7505, where the messages come from.

 idb sends only Tab and its chords this way. AXe also sends the arrows, Space and every other key that
 is not text, because they are commands of Full Keyboard Access too. Text stays on the digitizer
 service's keyboard: Full Keyboard Access takes a Space as a command, and at typing speed the key
 before it was lost in 5 of 20 sentences sent this way (iOS 27.3).

 An attached hardware keyboard hides the software keyboard, so it is attached for no other reason, and
 detached at the first command key after the setting goes off. The guest keeps it only while its
 connection lives.

 `FBSimulatorDTUHIDTransport` calls it from its own isolation, one key at a time. The lock is for
 `disconnect()`, which can come from any thread.
 */
final class FBSimulatorHardwareKeyboard: @unchecked Sendable {
  static let serviceName = "com.apple.coredevice.feature.remote.universalhidservice"

  private let isWanted: @Sendable () -> Bool
  private let connect: @Sendable () throws -> xpc_connection_t
  private let lock = NSLock()
  private var attached: Attachment?
  private var isDisconnected = false
  /// The keys down on this keyboard. Each report is the keyboard's whole state.
  private var held: Set<UInt32> = []

  private struct Attachment {
    let connection: FBSimulatorDTUHIDConnection
    let gate: FBSimulatorDTUHIDEnqueueGate
  }

  init(isWanted: @escaping @Sendable () -> Bool, connect: @escaping @Sendable () throws -> xpc_connection_t) {
    self.isWanted = isWanted
    self.connect = connect
  }

  /// Sends the key when it belongs on this keyboard. False means it was not sent and belongs on the
  /// digitizer service's keyboard. A key goes up where it went down, whatever the setting says by then.
  func send(direction: FBSimulatorHIDDirection, keyCode: UInt32, isText: Bool = false, ownedRelease: Bool = false) async throws -> Bool {
    let isHeld = lock.withLock { held.contains(keyCode) }
    switch direction {
    case .up:
      guard isHeld else { return false }
    case .down:
      guard FBSimulatorKeyboardReport.usages.contains(keyCode) else { return false }
      // A chord stays on the keyboard it began on.
      let isChord = lock.withLock { !held.isEmpty }
      if isText, !isChord { return false }
      if !isChord, !isWanted() {
        // The guest may not have taken this keyboard's last key yet, and loses it with the connection.
        let drain = remainingDisconnectDrain
        if drain > 0 { try await Task.sleep(nanoseconds: UInt64(drain * 1_000_000_000)) }
        detach()
        return false
      }
    }
    let attachment = try await attachment(ownedRelease: ownedRelease)
    // A key is recorded as down before it is sent, and as up only once that is known to have gone,
    // so the session's cleanup can release whatever may be down.
    let keys = lock.withLock {
      if direction == .down { held.insert(keyCode) }
      return direction == .down ? held : held.subtracting([keyCode])
    }
    let message = FBSimulatorKeyboardReport.message(keys: keys).xpcObject
    try await attachment.gate.perform(ownedRelease: ownedRelease) {
      attachment.connection.send(message, completion: $0)
    }
    // As on the digitizer service, so that a key sent next on either keyboard arrives after this one.
    try await attachment.gate.performResult(operation: "Hardware keyboard guest barrier", ownedRelease: ownedRelease) {
      attachment.connection.sendGuestBarrier(completion: $0)
    }
    if direction == .up { lock.withLock { _ = held.remove(keyCode) } }
    return true
  }

  var remainingDisconnectDrain: TimeInterval {
    lock.withLock { attached }?.gate.remainingDisconnectDrain ?? 0
  }

  func disconnect() {
    lock.withLock { isDisconnected = true }
    detach()
  }

  private func detach() {
    let attachment = lock.withLock {
      defer { attached = nil; held = [] }
      return attached
    }
    attachment?.gate.disconnect()
  }

  /// `dtuhidd` answers once it has created the keyboard, and holds reports until the guest has opened it.
  private func attachment(ownedRelease: Bool) async throws -> Attachment {
    if let attached = lock.withLock({ attached }), ownedRelease || attached.gate.acceptsInput { return attached }
    let connection = FBSimulatorDTUHIDConnection(try connect())
    let gate = FBSimulatorDTUHIDEnqueueGate(retainForOwnedCleanup: true,
      disconnectDrainSeconds: Double(FBSimulatorDTUHIDTransport.drainNanos) / 1_000_000_000) { connection.disconnect() }
    connection.start(gate: gate)
    do {
      try await gate.performInitialGuestBarrier {
        connection.request(FBSimulatorKeyboardReport.createKeyboard.xpcObject,
          validate: FBSimulatorKeyboardReport.validateCreated, completion: $0)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw FBSimulatorHIDError.dtuhidKeyboardNotAttached(detail: "\(error)")
    }
    let attachment = Attachment(connection: connection, gate: gate)
    let isClosed = lock.withLock {
      if !isDisconnected { attached = attachment; held = [] }
      return isDisconnected
    }
    guard !isClosed else {
      gate.disconnect()
      throw FBSimulatorDTUHIDEnqueueError.connectionClosed
    }
    return attachment
  }

  /// The guest's own record of Settings > Accessibility > Keyboards & Typing > Full Keyboard Access.
  static func isFullKeyboardAccessOn(dataDirectory: String?) -> Bool {
    guard let dataDirectory else { return false }
    let url = URL(fileURLWithPath: dataDirectory)
      .appendingPathComponent("Library/Preferences/com.apple.Accessibility.plist")
    guard let data = try? Data(contentsOf: url),
          let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
    return values["FullKeyboardAccessEnabled"] as? Bool ?? false
  }
}

/// The universal HID service's messages for one keyboard, keyed as Swift encodes an enum case.
enum FBSimulatorKeyboardReport {
  /// The service ID after that of `dtuhidd`'s own keyboard, 0x200.
  static let serviceID: UInt64 = 0x201
  /// Keyboard A to Keyboard Right GUI. Below are error codes.
  static let usages: ClosedRange<UInt32> = 0x04...0xE7

  /// Whether a request's keys type text: a letter, digit or punctuation key goes down with nothing but
  /// Shift or Option held. With another key held it is a chord, such as Tab+H.
  static func typesText(_ events: [FBSimulatorHIDEvent]) -> Bool {
    let shiftOrOption: Set<UInt32> = [0xE1, 0xE2, 0xE5, 0xE6]
    var held: Set<UInt32> = []
    for case let .keyboard(direction, key) in events {
      if direction == .up { held.remove(key); continue }
      if (0x04...0x27).contains(key) || (0x2D...0x38).contains(key) || key == 0x64,
         held.isSubset(of: shiftOrOption) { return true }
      held.insert(key)
    }
    return false
  }

  static var createKeyboard: RemoteXPCValue {
    let usagePair: RemoteXPCValue = .dictionary(["dictionary": .dictionary([
      "DeviceUsagePage": .dictionary(["int": .int64(1)]), "DeviceUsage": .dictionary(["int": .int64(6)])])])
    let properties: [String: RemoteXPCValue] = [
      "_ServiceID": .dictionary(["uint": .uint64(serviceID)]),
      "Product": .dictionary(["string": .string("AXe keyboard")]),
      "Transport": .dictionary(["string": .string("CoreDevice")]),
      "DeviceTypeHint": .dictionary(["string": .string("Keyboard")]),
      "PrimaryUsagePage": .dictionary(["int": .int64(1)]),
      "PrimaryUsage": .dictionary(["int": .int64(6)]),
      "DeviceUsagePairs": .dictionary(["array": .array([usagePair])]),
    ]
    return message(["createService": .dictionary(["_0": .dictionary([
      "_CoreDevice_codablePropertyStorage": .dictionary(properties)])])])
  }

  static func validateCreated(_ reply: xpc_object_t) throws {
    guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_uint64(reply, "serviceID") == serviceID else {
      throw FBSimulatorDTUHIDEnqueueError.invalidBarrierReply
    }
  }

  static func message(keys: Set<UInt32>) -> RemoteXPCValue {
    message(["send": .dictionary(["_0": .data(Data(bytes(keys: keys))), "_1": .uint64(serviceID)])])
  }

  /// Report ID 1, then one bit per key that is down, usage `n` at bit `8 + n`, then a state byte.
  static func bytes(keys: Set<UInt32>) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 31)
    bytes[0] = 1
    for key in keys where usages.contains(key) {
      let bit = 8 + Int(key)
      bytes[bit / 8] |= 1 << UInt8(bit % 8)
    }
    return bytes
  }

  private static func message(_ payload: [String: RemoteXPCValue]) -> RemoteXPCValue {
    .dictionary(["isBarrier": .bool(false), "payload": .dictionary(payload)])
  }
}
