import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AXe

@Suite("Video Frame Utilities Tests")
struct VideoFrameUtilitiesTests {
    @Test("Compressed stream scaling uses pixel dimensions")
    func compressedStreamScalingUsesPixelDimensions() async throws {
        let source = try makePNG(from: makeImage(width: 1206, height: 2622))

        let scaled = try await VideoFrameUtilities.processJPEGData(source, scale: 0.5, quality: 75)
        let image = try #require(VideoFrameUtilities.makeCGImage(from: scaled))

        #expect(image.width == 603)
        #expect(image.height == 1311)
    }

    @Test(arguments: [1.0, 0.5, 0.1], [30, 80, 95])
    func directEncodingMatchesPNGRoundTrip(scale: Double, quality: Int) async throws {
        let image = try makeImage(width: 319, height: 641)
        let png = try makePNG(from: image)
        let direct = try VideoFrameUtilities.encodeJPEG(image, scale: scale, quality: quality)
        let roundTrip = try await VideoFrameUtilities.processJPEGData(png, scale: scale, quality: quality)
        #expect(direct == roundTrip)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width / 3, height: height / 2))
        return try #require(context.makeImage())
    }

    private func makePNG(from image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
