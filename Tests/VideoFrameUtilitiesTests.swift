import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AXe

@Suite("Video Frame Utilities Tests")
struct VideoFrameUtilitiesTests {
    @Test("Compressed stream scaling uses pixel dimensions")
    func compressedStreamScalingUsesPixelDimensions() async throws {
        let source = try makePNG(width: 1206, height: 2622)

        let scaled = try await VideoFrameUtilities.processJPEGData(source, scale: 0.5, quality: 75)
        let image = try #require(VideoFrameUtilities.makeCGImage(from: scaled))

        #expect(image.width == 603)
        #expect(image.height == 1311)
    }

    private func makePNG(width: Int, height: Int) throws -> Data {
        let image = try Self.makeImage(width: width, height: height)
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

    @Test("Direct JPEG encoding preserves full and half pixel dimensions")
    func directJPEGDimensions() throws {
        let image = try Self.makeImage(width: 1206, height: 2622)
        for (scale, width, height) in [(0.5, 603, 1311), (1.0, 1206, 2622)] {
            let data = try VideoFrameUtilities.encodeJPEG(image, scale: scale, quality: 75)
            let decoded = try #require(VideoFrameUtilities.makeCGImage(from: data))
            #expect(decoded.width == width)
            #expect(decoded.height == height)
        }
    }

    @Test("Direct JPEG frames are complete and respect compression quality")
    func directJPEGQuality() throws {
        let image = try Self.makeImage(width: 320, height: 480)
        let low = try VideoFrameUtilities.encodeJPEG(image, scale: 1, quality: 25)
        let high = try VideoFrameUtilities.encodeJPEG(image, scale: 1, quality: 95)
        #expect(low.count < high.count)
        for data in [low, high] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
            #expect(CGImageSourceGetStatus(source) == .statusComplete)
            #expect(CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete)
            #expect(data.suffix(2).elementsEqual([0xff, 0xd9]))
        }
    }

    // phys_footprint is process-wide. Isolate each loop from concurrent tests.
    @Test("Direct JPEG encoding releases frame temporaries")
    func directJPEGFootprint() async {
        await #expect(processExitsWith: .success) {
            try VideoFrameUtilitiesTests.checkJPEGFootprint()
        }
    }

    @Test("Direct JPEG encoding releases frame temporaries on the main actor")
    func directJPEGMainActorFootprint() async {
        await #expect(processExitsWith: .success) {
            try await MainActor.run { try VideoFrameUtilitiesTests.checkJPEGFootprint() }
        }
    }

    private static func checkJPEGFootprint() throws {
        let image = try makeImage(width: 1206, height: 2622)
        var baseline: Int64 = 0
        for frame in 1...300 {
            _ = try VideoFrameUtilities.encodeJPEG(image, scale: 0.5, quality: 75)
            if frame == 20 { baseline = try physicalFootprintBytes() }
        }
        let final = try physicalFootprintBytes()
        try #require(final - baseline < 32 * 1024 * 1024)
    }

    private static func physicalFootprintBytes() throws -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        try #require(result == KERN_SUCCESS)
        return Int64(info.phys_footprint)
    }

    private static func makeImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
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
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        for y in stride(from: 0, to: height, by: 13) {
            context.fill(CGRect(x: 0, y: y, width: width, height: 3))
        }
        return try #require(context.makeImage())
    }
}
