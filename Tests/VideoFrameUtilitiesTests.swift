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
    func compressedStreamScalingUsesPixelDimensions() throws {
        let source = try makePNG(width: 1206, height: 2622)

        let scaled = try VideoFrameUtilities.processJPEGData(source, scale: 0.5, quality: 75)
        let image = try #require(VideoFrameUtilities.makeCGImage(from: scaled))

        #expect(image.width == 603)
        #expect(image.height == 1311)
    }

    @Test("JPEG frame memory stays bounded without yielding")
    func jpegFrameFootprint() async throws {
        // phys_footprint covers the whole process. Isolate the loops from parallel tests.
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let source = try VideoFrameUtilitiesTests().makePNG(width: 1206, height: 2622)
            try await Task.detached {
                try VideoFrameUtilitiesTests.checkFootprint(source, label: "nonisolated")
            }.value
            try await MainActor.run {
                try VideoFrameUtilitiesTests.checkFootprint(source, label: "MainActor")
            }
        }
        print(String(decoding: result.standardOutputContent, as: UTF8.self), terminator: "")
    }

    private static func checkFootprint(_ source: Data, label: String) throws {
        // No caller-side autorelease pool or suspension between frames.
        var warm = 0
        for frame in 1...300 {
            _ = try VideoFrameUtilities.processJPEGData(source, scale: 0.5, quality: 75)
            if frame == 20 {
                warm = try physicalFootprint()
            }
        }
        let final = try physicalFootprint()
        print("\(label) phys_footprint in bytes at frame 20 = \(warm), frame 300 = \(final)")
        try #require(final - warm < 32 * 1024 * 1024)
    }

    private static func physicalFootprint() throws -> Int {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        try #require(status == KERN_SUCCESS)
        return Int(info.phys_footprint)
    }

    @Test(arguments: [1.0, 0.5, 0.1], [30, 80, 95])
    func directEncodingMatchesPNGRoundTrip(scale: Double, quality: Int) throws {
        let image = try makeImage(width: 319, height: 641)
        let png = try makePNG(from: image)
        let direct = try VideoFrameUtilities.encodeJPEG(image, scale: scale, quality: quality)
        let roundTrip = try VideoFrameUtilities.processJPEGData(png, scale: scale, quality: quality)
        #expect(direct == roundTrip)
    }

    private func makePNG(width: Int, height: Int) throws -> Data {
        try makePNG(from: makeImage(width: width, height: height))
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
