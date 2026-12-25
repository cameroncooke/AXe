import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FBSimulatorControl

/// An iPhone 13 mini's panel is 1080 x 2340 and it is drawn at 1125 x 2436: 375 x 812 points at 3x (#110).
@Suite("A display drawn at another size than its panel")
struct FBSimulatorRenderCanvasTests {
  private let panel = CGSize(width: 1080, height: 2340)
  private let canvas = CGSize(width: 1125, height: 2436)

  private func profile(_ displays: [[String: Any]]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: ["capabilities": ["displays": displays]], format: .binary, options: 0)
  }

  @Test func theDeviceProfileSaysWhichDisplaysAreDrawnAtAnotherSize() throws {
    // As the iPhone 13 mini's capabilities.plist lists them: only the built-in display has a canvas.
    let mini = try profile([
      ["screenID": 1, "width": 1080, "height": 2340, "canvasWidth": 1125, "canvasHeight": 2436, "scale": 3, "displayType": "integrated", "hasDigitizer": true],
      ["screenID": 2, "width": 720, "height": 480, "scale": 1, "displayType": "tvOut", "hasDigitizer": false],
    ])
    let sizes = FBSimulatorRenderCanvas.sizes(profile: mini)
    #expect(sizes == [1: .init(panel: panel, canvas: canvas)])
    #expect(FBSimulatorRenderCanvas.drawn(panel, screenID: 1, in: sizes) == canvas)
    #expect(FBSimulatorRenderCanvas.panel(canvas, screenID: 1, in: sizes) == panel)
    // Another screen, or a size that is not this display's panel, is left as it is.
    #expect(FBSimulatorRenderCanvas.drawn(panel, screenID: 2, in: sizes) == panel)
    #expect(FBSimulatorRenderCanvas.drawn(CGSize(width: 1206, height: 2622), screenID: 1, in: sizes) == CGSize(width: 1206, height: 2622))
    #expect(FBSimulatorRenderCanvas.panel(panel, screenID: 1, in: sizes) == panel)

    // Every other device: no canvas, a canvas the same as the panel, no displays at all, or no profile.
    let plain = try profile([["screenID": 1, "width": 1206, "height": 2622, "scale": 3]])
    let same = try profile([["screenID": 1, "width": 1206, "height": 2622, "canvasWidth": 1206, "canvasHeight": 2622]])
    let none = try PropertyListSerialization.data(fromPropertyList: ["capabilities": [String: Any]()], format: .binary, options: 0)
    for data in [plain, same, none, Data("not a plist".utf8)] {
      #expect(FBSimulatorRenderCanvas.sizes(profile: data).isEmpty)
    }
  }

  @Test func pointsAndTouchesFollowTheDrawnSize() throws {
    let context = try FBSimulatorHIDDisplayContext(hidTarget: 1, nativePixelSize: canvas, scale: 3, rotation: .rot0)
    #expect(context.logicalSize == CGSize(width: 375, height: 812))
    // The reporter's row: Privacy & Security at (187.5, 778.33). From the panel it went to 778.33 / 780.
    let touch = try context.normalizedPoint(from: CGPoint(x: 187.5, y: 778.33))
    #expect(touch.x == 0.5 && abs(touch.y - 778.33 / 812) < 1e-12)
    // A point below the 780 the panel would give is on the screen.
    #expect(throws: Never.self) { _ = try context.normalizedPoint(from: CGPoint(x: 370, y: 811)) }
    let landscape = try FBSimulatorHIDDisplayContext(hidTarget: 1, nativePixelSize: canvas, scale: 3, rotation: .rot90)
    #expect(landscape.logicalSize == CGSize(width: 812, height: 375))
  }

  @Test func aScreenshotHasThePanelsPixels() throws {
    let sizes: [UInt32: FBSimulatorRenderCanvas.Sizes] = [1: .init(panel: CGSize(width: 4, height: 6), canvas: CGSize(width: 5, height: 7))]
    let observation = try FBSimulatorHIDSessionObservation(simulatorUDID: "test", bootIdentity: "boot-1", screenID: 1,
      screenUniqueID: "769ED878-389B-4346-9C56-CB0703AB3E58", axDisplayID: 1,
      displayContext: .init(hidTarget: 1, nativePixelSize: CGSize(width: 5, height: 7), scale: 1, rotation: .rot0), poseRevision: "rigid")
    let dimensions = try FBSelectedScreenshotRules.validatePNG(png(4, 6), observation: observation, canvases: sizes)
    #expect(dimensions.width == 4 && dimensions.height == 6)
    // A picture the size the screen is drawn at is not what the simulator gives, and neither is one with no profile.
    #expect(throws: (any Error).self) { _ = try FBSelectedScreenshotRules.validatePNG(png(5, 7), observation: observation, canvases: sizes) }
    #expect(throws: (any Error).self) { _ = try FBSelectedScreenshotRules.validatePNG(png(4, 6), observation: observation) }
  }

  private func png(_ width: Int, _ height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let bytes = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return bytes as Data
  }
}
