/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 * This source code is licensed under the MIT license found in the LICENSE file.
 */

@_implementationOnly @preconcurrency import CoreSimDeviceIO
@preconcurrency import CoreSimulator
import Foundation

/// Named here, outside any async function: inside one the compiler takes the name for a call it
/// would rather see awaited. It is only asked whether the adapter responds to it.
private let enumerateScreensSelector = #selector(SimScreenAdapter.enumerateScreens(withCompletionQueue:completionHandler:))

/// One host screen-properties snapshot. This does not identify the active panel.
public struct FBSimulatorDisplayInfo: Sendable {
  public let screenID: UInt32
  public let uniqueID: String?
  public let name: String?
  public let deviceName: String?
  /// The size the display is drawn at, in pixels: its panel's own size on every device but the
  /// iPhone 12 mini and 13 mini (see `FBSimulatorRenderCanvas`). Divided by `scale` it is the
  /// display's size in points.
  public let nativePixelSize: CGSize
  public let scale: Double
  public let propertiesSeed: UInt32
  public let rawScreenType: UInt64
  /// Host UI orientation. It is not a guest CADisplay rotation value.
  public let rawUIOrientation: UInt32
  public let rawPowerState: Int32
  public let rawBacklightState: Int32?
  public let backlightBrightnessFactor: Double?
}

/// A runtime before iOS 27 has one built-in display. The host names it "PurpleMain" where later
/// runtimes give every display a UUID, and the guest display report gives it no uniqueId at all
/// (measured on iOS 26.5 with Xcode 27 and CoreDevice 689.2). Both sides take this fixed UUID for
/// that one display, so the same identity checks apply to it as to any other panel.
public enum FBSimulatorLegacyDisplay {
  public static let hostName = "PurpleMain"
  public static let uuid = UUID(uuidString: "5E1F0B6A-26D5-4C0E-9A7B-3D2C1F0E9A26")!
  /// The host screen ID and guest display ID of that display.
  public static let screenID: UInt32 = 1
  /// CoreSimulator product family IDs of iPhone (1) and iPad (2), the families with that display.
  static let productFamilyIDs: Set<Int32> = [1, 2]
  /// The guest report has no backlight state to give for this display; "unknown" is all it says.
  public static let backlightState = "notReported"
}

extension FBSimulatorDisplayInfo {
  /// The display's UUID, or the fixed one for the legacy built-in display.
  var panelUUID: UUID? {
    guard let uniqueID else { return nil }
    return UUID(uuidString: uniqueID) ?? (uniqueID == FBSimulatorLegacyDisplay.hostName ? FBSimulatorLegacyDisplay.uuid : nil)
  }
}

/// Reads fresh runtime data. It does not infer a panel from its ID, size or hinge angle.
public enum FBSimulatorDisplayDiscovery {
  public static func displays(for simulator: FBSimulator) async throws -> [FBSimulatorDisplayInfo] {
    try await displays(for: simulator, timeout: 3)
  }

  public static func displays(for simulator: FBSimulator, timeout: TimeInterval) async throws -> [FBSimulatorDisplayInfo] {
    guard timeout.isFinite, timeout > 0, timeout <= 30 else {
      throw FBSimulatorError.describe("Display discovery timeout must be in (0, 30] seconds").build()
    }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    try Task.checkCancellation()
    guard let io = simulator.device.io, let ports = io.ioPorts() else {
      throw FBSimulatorError.describe("Simulator IO ports are unavailable").build()
    }
    var result: [FBSimulatorDisplayInfo] = []
    var foundAdapter = false
    for port in ports {
      guard let adapter = port.descriptor as? any SimScreenAdapter else { continue }
      guard adapter.responds(to: enumerateScreensSelector) else {
        throw FBSimulatorError.describe("Screen adapter does not support enumeration").build()
      }
      foundAdapter = true
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw FBSimulatorError.describe("Display discovery timed out").build() }
      let snapshots = try await snapshots(from: adapter, canvases: FBSimulatorRenderCanvas.sizes(for: simulator), timeout: remaining)
      result.append(contentsOf: snapshots)
    }
    guard foundAdapter else {
      throw FBSimulatorError.describe("No runtime screen adapter is available").build()
    }
    var identifiers = Set<UInt32>()
    for display in result {
      guard identifiers.insert(display.screenID).inserted else {
        throw FBSimulatorError.describe("Screen ID \(display.screenID) is ambiguous across runtime adapters").build()
      }
    }
    return result.sorted { $0.screenID < $1.screenID }
  }

  public static func display(for simulator: FBSimulator, screenID: UInt32) async throws -> FBSimulatorDisplayInfo {
    let available = try await displays(for: simulator)
    guard let selected = available.first(where: { $0.screenID == screenID }) else {
      throw FBSimulatorError.describe("Screen ID \(screenID) was not found in the current runtime").build()
    }
    return selected
  }

  /// The host UI orientation of one screen, or nil when the runtime reports no such screen or no
  /// properties for it. It reads that one value and makes none of the checks a full snapshot makes.
  /// Enumeration registers no screen callbacks, so nothing stays behind in the simulator's render
  /// server when the caller exits. `SimulatorKit.SimDeviceScreen` registers callbacks it never
  /// removes, and the render server of Xcode 27.2 and earlier calls them on every frame (#106).
  public static func rawUIOrientation(for simulator: FBSimulator, screenID: UInt32,
                                      timeout: TimeInterval = 3) async throws -> UInt32? {
    guard timeout.isFinite, timeout > 0, timeout <= 30 else {
      throw FBSimulatorError.describe("Screen orientation timeout must be in (0, 30] seconds").build()
    }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    try Task.checkCancellation()
    guard let io = simulator.device.io, let ports = io.ioPorts() else {
      throw FBSimulatorError.describe("Simulator IO ports are unavailable").build()
    }
    for port in ports {
      guard let adapter = port.descriptor as? any SimScreenAdapter,
        adapter.responds(to: enumerateScreensSelector)
      else { continue }
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw FBSimulatorError.describe("Screen orientation read timed out").build() }
      let result = FBSimulatorBoundedResult<UInt32?>()
      let orientation = try await result.value(timeout: remaining, operation: "Screen orientation read") { finish in
        adapter.enumerateScreens(withCompletionQueue: DispatchQueue.global(qos: .userInitiated)) { screens, error in
          if let error { finish(.failure(error)); return }
          for screen in screens ?? [] where screen.responds(to: #selector(getter: SimScreen.screenProperties)) {
            guard let properties = screen.screenProperties, properties.screenID == screenID else { continue }
            finish(.success(properties.uiOrientation))
            return
          }
          finish(.success(nil))
        }
      }
      if let orientation { return orientation }
    }
    return nil
  }

  private static func snapshots(from adapter: any SimScreenAdapter, canvases: [UInt32: FBSimulatorRenderCanvas.Sizes],
                                timeout: TimeInterval) async throws -> [FBSimulatorDisplayInfo] {
    let result = FBSimulatorBoundedResult<[FBSimulatorDisplayInfo]>()
    return try await result.value(timeout: timeout, operation: "Display enumeration") { finish in
      adapter.enumerateScreens(withCompletionQueue: DispatchQueue.global(qos: .userInitiated)) { screens, error in
        if let error { finish(.failure(error)); return }
        guard let screens else {
          finish(.failure(FBSimulatorError.describe("Screen enumeration returned no result").build()))
          return
        }
        do { finish(.success(try screens.map { try snapshot(of: $0, canvases: canvases) })) }
        catch { finish(.failure(error)) }
      }
    }
  }

  static func snapshot(of screen: any SimScreen, canvases: [UInt32: FBSimulatorRenderCanvas.Sizes]) throws -> FBSimulatorDisplayInfo {
    guard screen.responds(to: #selector(getter: SimScreen.screenProperties)),
      let properties = screen.screenProperties
    else {
      throw FBSimulatorError.describe("Runtime screen properties or mode are unavailable").build()
    }
    return try snapshot(properties: properties, canvases: canvases)
  }

  /// `canvases` is `FBSimulatorRenderCanvas.sizes(for:)` of the simulator the screen belongs to.
  static func snapshot(properties: any SimScreenProperties,
                       canvases: [UInt32: FBSimulatorRenderCanvas.Sizes]) throws -> FBSimulatorDisplayInfo {
    guard let mode = properties.currentMode else {
      throw FBSimulatorError.describe("Runtime screen mode is unavailable").build()
    }
    let pixelSize = properties.pixelSize
    let scale = mode.preferredUIScale
    guard pixelSize.width.isFinite, pixelSize.height.isFinite,
      pixelSize.width > 0, pixelSize.height > 0, scale.isFinite, scale > 0
    else {
      throw FBSimulatorError.describe("Runtime screen has invalid pixel dimensions or scale").build()
    }
    let backlight = properties.backlight
    return FBSimulatorDisplayInfo(
      screenID: properties.screenID,
      uniqueID: properties.uniqueId,
      name: properties.name,
      // CoreSimulator 1051 (Xcode 26) has no deviceName; calling it raises an exception (#101).
      deviceName: properties.responds(to: #selector(getter: SimScreenProperties.deviceName)) ? properties.deviceName : nil,
      nativePixelSize: FBSimulatorRenderCanvas.drawn(pixelSize, screenID: properties.screenID, in: canvases),
      scale: scale,
      propertiesSeed: properties.seed,
      rawScreenType: properties.screenType,
      rawUIOrientation: properties.uiOrientation,
      rawPowerState: properties.powerState,
      rawBacklightState: backlight?.state,
      backlightBrightnessFactor: backlight?.brightnessFactor)
  }
}

/// Owns the one continuation shared by callback, timeout, and caller cancellation.
/// A late Apple callback is ignored. Enumeration has no verified cancellation API.
final class FBSimulatorBoundedResult<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Result<Value, Error>?
  private var continuation: CheckedContinuation<Value, Error>?

  func finish(_ result: Result<Value, Error>) {
    lock.lock()
    guard self.result == nil else { lock.unlock(); return }
    self.result = result
    let pending = continuation
    continuation = nil
    lock.unlock()
    pending?.resume(with: result)
  }

  private func install(_ pending: CheckedContinuation<Value, Error>) -> Bool {
    lock.lock()
    if let result { lock.unlock(); pending.resume(with: result); return false }
    continuation = pending
    lock.unlock()
    return true
  }

  func value(timeout: TimeInterval, operation: String,
             timeoutError: (@Sendable () -> Error)? = nil,
             start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Void) async throws -> Value {
    try await withTaskCancellationHandler(operation: {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { pending in
        guard install(pending) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
          self.finish(.failure(timeoutError?() ?? FBSimulatorError.describe("\(operation) timed out").build()))
        }
        start { self.finish($0) }
      }
    }, onCancel: { self.finish(.failure(CancellationError())) })
  }
}
