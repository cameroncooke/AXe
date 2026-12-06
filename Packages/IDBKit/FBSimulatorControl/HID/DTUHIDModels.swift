/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import CoreGraphics
import Foundation
import XPC

/// An XPC value as a tree, which a device's RemoteXPC connection and a simulator's plain XPC
/// connection each serialize their own way.
@frozen public enum RemoteXPCValue: Sendable, Equatable {
  case null
  case bool(Bool)
  case int64(Int64)
  case uint64(UInt64)
  case double(Double)
  case date(Int64) // Nanoseconds since 1970.
  case data(Data)
  case string(String)
  case uuid(UUID)
  case array([RemoteXPCValue])
  case dictionary([String: RemoteXPCValue])

  public var dictionaryValue: [String: RemoteXPCValue]? {
    guard case .dictionary(let value) = self else { return nil }
    return value
  }

  public var stringValue: String? {
    guard case .string(let value) = self else { return nil }
    return value
  }

  public var dataValue: Data? {
    guard case .data(let value) = self else { return nil }
    return value
  }

  public var uuidValue: UUID? {
    guard case .uuid(let value) = self else { return nil }
    return value
  }

  public var arrayValue: [RemoteXPCValue]? {
    guard case .array(let values) = self else { return nil }
    return values
  }

  public var number: Double? {
    switch self {
    case let .double(value): return value
    case let .int64(value): return Double(value)
    case let .uint64(value): return Double(value)
    default: return nil
    }
  }

  public var integer: UInt64? {
    switch self {
    case let .uint64(number): return number
    case let .int64(number): return UInt64(exactly: number)
    default: return nil
    }
  }

  /// The value as a plain XPC object, as a simulator's `dtuhidd` connection takes it.
  var xpcObject: xpc_object_t {
    switch self {
    case .null: return xpc_null_create()
    case let .bool(value): return xpc_bool_create(value)
    case let .int64(value): return xpc_int64_create(value)
    case let .uint64(value): return xpc_uint64_create(value)
    case let .double(value): return xpc_double_create(value)
    case let .date(value): return xpc_date_create(value)
    case let .data(value): return value.withUnsafeBytes { xpc_data_create($0.baseAddress, $0.count) }
    case let .string(value): return xpc_string_create(value)
    case let .uuid(value): return withUnsafeBytes(of: value.uuid) { xpc_uuid_create($0.bindMemory(to: UInt8.self).baseAddress!) }
    case let .array(values):
      let array = xpc_array_create(nil, 0)
      for value in values { xpc_array_append_value(array, value.xpcObject) }
      return array
    case let .dictionary(values):
      let dictionary = xpc_dictionary_create(nil, nil, 0)
      for (key, value) in values { xpc_dictionary_set_value(dictionary, key, value.xpcObject) }
      return dictionary
    }
  }
}

/// A digitizer contact's phase: its first event, a move, or its end.
public enum DigitizerEventType: UInt64, Codable, Sendable {
  case start = 0
  case position = 1
  case end = 2
}

/// The Indigo messages the CoreDevice HID service takes, on a device over the tunnel and in a
/// simulator from `dtuhidd` alike. Points are the panel's own 0 to 1 coordinates, top-left origin;
/// `target` names the display (0 is the default one); a button or key state is 1 down, 2 up.
/// `edge` is the number the receiving side gives the native edge: `FBSimulatorHIDNativeEdge.simulatorNumber`
/// or `.deviceNumber`.
public enum CoreDeviceHIDMessage {
  public static func touch(_ first: CGPoint, _ second: CGPoint? = nil, phase: DigitizerEventType,
                           edge: UInt64, target: UInt64) -> [String: RemoteXPCValue] {
    func point(_ value: CGPoint) -> RemoteXPCValue {
      .dictionary(["x": .double(Double(value.x)), "y": .double(Double(value.y))])
    }
    var payload: [String: RemoteXPCValue] = ["pointOne": point(first), "eventType": .uint64(phase.rawValue),
                                             "edge": .uint64(edge), "target": .uint64(target)]
    if let second { payload["pointTwo"] = point(second) }
    return message("IndigoDigitizerEvent", feature: "digitizer", payload)
  }

  public static func key(_ usage: UInt64, down: Bool) -> [String: RemoteXPCValue] {
    message("IndigoKeyboardButtonEvent", feature: "keyboard", ["usageCode": .uint64(usage), "state": .uint64(down ? 1 : 2)])
  }

  public static func button(page: UInt64, usage: UInt64, down: Bool) -> [String: RemoteXPCValue] {
    message("IndigoButtonEvent", feature: "button",
            ["usagePage": .uint64(page), "usageCode": .uint64(usage), "state": .uint64(down ? 1 : 2)])
  }

  private static func message(_ type: String, feature: String, _ payload: [String: RemoteXPCValue]) -> [String: RemoteXPCValue] {
    ["messageType": .string(type), "featureIdentifier": .string("com.apple.coredevice.feature.remote.hid.\(feature)"),
     "payload": .dictionary(payload)]
  }
}

/// An edge of the panel in its native orientation. A simulator and a device number the edges
/// differently, so each side sends its own number.
public enum FBSimulatorHIDNativeEdge: String, Codable, Sendable, CaseIterable {
  case none, top, left, bottom, right

  /// A simulator's `dtuhidd`: top 1, left 2, bottom 3, right 4. The iPhone Duo simulator's inner screen
  /// in landscape at rotation 270 has its logical bottom on the panel's left edge, and its split-view
  /// stroke from the bottom works only flagged 2 (iOS 27.3, December 2026).
  public var simulatorNumber: UInt64 {
    switch self {
    case .none: return 0
    case .top: return 1
    case .left: return 2
    case .bottom: return 3
    case .right: return 4
    }
  }

  /// A device's digitizer, measured on an iPhone and an iPad (November 2026): left 1, bottom 3, right 4;
  /// a stroke from the top works with none.
  public var deviceNumber: UInt64 {
    switch self {
    case .none, .top: return 0
    case .left: return 1
    case .bottom: return 3
    case .right: return 4
    }
  }
}

/// Edge of the currently oriented logical display. Convert once for the immutable session.
public enum FBSimulatorHIDLogicalEdge: String, Codable, Sendable, CaseIterable {
  case top, left, bottom, right

  /// Matches the logical-to-panel-native point transform.
  public func nativeEdge(for rotation: FBSimulatorHIDDisplayRotation) -> FBSimulatorHIDNativeEdge {
    switch (rotation, self) {
    case (.rot0, .top), (.rot90, .right), (.rot180, .bottom), (.rot270, .left): return .top
    case (.rot0, .left), (.rot90, .top), (.rot180, .right), (.rot270, .bottom): return .left
    case (.rot0, .bottom), (.rot90, .left), (.rot180, .top), (.rot270, .right): return .bottom
    case (.rot0, .right), (.rot90, .bottom), (.rot180, .left), (.rot270, .top): return .right
    }
  }
}
