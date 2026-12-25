import CoreGraphics
@preconcurrency import CoreSimulator
import Foundation

/// The size a display is drawn at, where that is not its panel's own size.
///
/// The iPhone 12 mini and 13 mini have a 1080 x 2340 panel, and iOS draws them at 1125 x 2436
/// (375 x 812 points at 3x) and scales the picture down to fit. Touches, accessibility frames and
/// the guest's own display report are all in the drawn size, so that is the size a display is
/// described by here. Only a screenshot has the panel's pixels. Dividing the panel by the scale
/// gave 360 x 780 points, which put every touch 4% too far right and too low (#110).
///
/// A device type says so in its capabilities.plist, with `canvasWidth` and `canvasHeight` beside a
/// display's `width` and `height`. Every other display is drawn at its panel's size.
public enum FBSimulatorRenderCanvas {
  /// A display's panel and the size it is drawn at, both in pixels.
  public struct Sizes: Equatable, Sendable {
    public let panel: CGSize
    public let canvas: CGSize
  }

  /// The displays a device type draws at another size than their panel, by screen ID.
  static func sizes(profile: Data) -> [UInt32: Sizes] {
    guard let file = try? PropertyListDecoder().decode(File.self, from: profile) else { return [:] }
    var found: [UInt32: Sizes] = [:]
    for display in file.capabilities?.displays ?? [] {
      guard let id = display.screenID, let width = display.width, let height = display.height,
            let canvasWidth = display.canvasWidth, let canvasHeight = display.canvasHeight,
            [width, height, canvasWidth, canvasHeight].allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 65536 }),
            width != canvasWidth || height != canvasHeight else { continue }
      found[id] = Sizes(panel: CGSize(width: width, height: height), canvas: CGSize(width: canvasWidth, height: canvasHeight))
    }
    return found
  }

  /// As `sizes(profile:)`, for a simulator's device type. A device type never changes, so each is read once.
  public static func sizes(for simulator: FBSimulator) -> [UInt32: Sizes] {
    guard let type = simulator.device.deviceType, let identifier = type.identifier else { return [:] }
    lock.lock()
    defer { lock.unlock() }
    if let known = cache[identifier] { return known }
    let read = type.bundle?.url(forResource: "capabilities", withExtension: "plist")
      .flatMap { try? Data(contentsOf: $0) }.map(sizes(profile:)) ?? [:]
    cache[identifier] = read
    return read
  }

  /// The size a display with these panel pixels is drawn at: the canvas, where the device type gives
  /// one for this very panel, and the panel's own size otherwise.
  public static func drawn(_ pixels: CGSize, screenID: UInt32, in sizes: [UInt32: Sizes]) -> CGSize {
    guard let known = sizes[screenID], known.panel == pixels else { return pixels }
    return known.canvas
  }

  /// The pixels a screenshot of a display drawn at this size has: its panel's.
  public static func panel(_ drawn: CGSize, screenID: UInt32, in sizes: [UInt32: Sizes]) -> CGSize {
    guard let known = sizes[screenID], known.canvas == drawn else { return drawn }
    return known.panel
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var cache: [String: [UInt32: Sizes]] = [:]

  private struct File: Decodable {
    let capabilities: Capabilities?
    struct Capabilities: Decodable { let displays: [Display]? }
    struct Display: Decodable {
      let screenID: UInt32?
      let width: Double?
      let height: Double?
      let canvasWidth: Double?
      let canvasHeight: Double?
    }
  }
}
