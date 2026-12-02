import AVFoundation
import CoreGraphics
import CoreImage
@preconcurrency import FBControlCore
import FBSimulatorControl
import Foundation
import IOSurface

/// A plain recording of a simulator with two screens, an iPhone Duo: the lit screen, upright.
///
/// A plain recording is built from the simulator's default screenshot. On a Duo that is always the
/// inner screen, in the panel's own shape: measured on the iPhone Duo simulator (iOS 27.3), a plain
/// recording of a closed Duo showed the inner screen, which is dark, and one of an open Duo in
/// landscape lay on its side. The recordings that follow the active screen measure the simulator's
/// whole context around every frame under the input lease; they reached about 2 frames a second and an
/// input command sent meanwhile was refused as busy.
///
/// Each built-in display has a framebuffer surface of its own. This reads the lit screen's surface as
/// it is, turns it upright and writes it, with no lease and no screenshot. Which screen is lit and
/// how it is turned come from the display report, read again every `screenInterval` seconds, so a fold
/// or a turn shows in the movie within that time. The movie keeps the size of its first frame; a
/// screen of another shape is fitted inside it.
@MainActor
enum LitScreenVideoRecording {
    /// How often the lit screen is read again.
    static let screenInterval: TimeInterval = 0.25

    /// Whether a plain recording of this simulator takes this route.
    nonisolated static func applies(to simulator: FBSimulator) -> Bool {
        (try? FBSimulatorNativeContextReader.capability(for: simulator))?.hinge == .supported
    }

    static func record(simulator: FBSimulator, outputURL: URL, fps: Int, quality: Int, scale: Double,
                       cancellationFlag: CancellationFlag) async throws -> (width: Int, height: Int, frames: Int64) {
        let logger = FBControlCoreGlobalConfiguration.defaultLogger
        let framebuffers = try FBFramebuffer.builtInDisplaySurfaces(for: simulator, logger: logger)
        let queue = DispatchQueue(label: "com.cameroncooke.axe.lit-screen-recording")
        // A framebuffer keeps its surface current for as long as something is attached to it.
        let taps = framebuffers.map { _ in
            FBSurfaceImageGenerator(scale: NSDecimalNumber.one, purpose: "record", logger: logger)
        }
        for (framebuffer, tap) in zip(framebuffers, taps) { _ = framebuffer.attach(tap, on: queue) }
        defer { for (framebuffer, tap) in zip(framebuffers, taps) { framebuffer.detach(tap) } }

        let renderer = CIContext(options: nil)
        var screen: MirrorLitScreen?
        var screenRead = -Double.infinity
        /// The lit screen's picture, upright; nil while no screen is lit or its surface is not there yet.
        func frame() async -> CGImage? {
            let now = ProcessInfo.processInfo.systemUptime
            if screen == nil || now - screenRead >= screenInterval {
                if let read = await MirrorLitScreen.read(for: simulator) { screen = read }
                screenRead = now
            }
            guard let screen,
                  let surface = framebuffers.lazy.compactMap(\.currentSurface).first(where: screen.owns) else { return nil }
            let picture = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self))
            guard let image = renderer.createCGImage(picture, from: picture.extent) else { return nil }
            return Self.upright(image, rotation: screen.rotation)
        }

        // The first frame sets the movie's size; a Duo that is folding has no lit screen for a moment.
        let waitUntil = ProcessInfo.processInfo.systemUptime + 8
        var first: CGImage?
        while first == nil {
            if Task.isCancelled { throw CancellationError() }
            if await cancellationFlag.isCancelled() { break }
            first = await frame()
            if first == nil {
                guard ProcessInfo.processInfo.systemUptime < waitUntil else {
                    throw CLIError(errorDescription: "The simulator showed no lit screen to record.", code: .captureFailed)
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        guard let first else {
            throw CLIError(errorDescription: "Recording stopped before its first frame.", code: .captureFailed)
        }
        let dimensions = VideoFrameUtilities.computeDimensions(for: first, scale: scale)
        let recorder = try H264StreamRecorder(outputURL: outputURL, width: dimensions.width, height: dimensions.height,
                                              fps: fps, quality: quality)
        defer { recorder.invalidate() }
        try await recorder.appendSelected(image: first, presentationTime: .zero, aspectFit: true)

        let started = ProcessInfo.processInfo.systemUptime
        let interval = 1.0 / Double(fps)
        var frames: Int64 = 1
        var last = CMTime.zero
        var logged: Int64 = 0
        while !Task.isCancelled {
            if await cancellationFlag.isCancelled() { break }
            let frameStart = ProcessInfo.processInfo.systemUptime
            if let image = await frame() {
                var time = CMTime(seconds: ProcessInfo.processInfo.systemUptime - started, preferredTimescale: 600)
                if time <= last { time = CMTimeAdd(last, CMTime(value: 1, timescale: 600)) }
                try await recorder.appendSelected(image: image, presentationTime: time, aspectFit: true)
                last = time
                frames += 1
                if frames - logged >= Int64(fps) {
                    logged = frames
                    let rate = Double(frames) / max(ProcessInfo.processInfo.systemUptime - started, 0.0001)
                    RecordVideo.progress(String(format: "Captured %lld frames (%.1f FPS actual)", frames, rate))
                }
            }
            let rest = interval - (ProcessInfo.processInfo.systemUptime - frameStart)
            if rest > 0 { try await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
        }
        try await recorder.finish()
        return (dimensions.width, dimensions.height, frames)
    }

    /// A panel's picture turned to the way its screen is held. A screen the display reports turned by
    /// 90 degrees shows its picture a quarter turn anticlockwise, so the picture is turned clockwise.
    static func upright(_ image: CGImage, rotation: Int) -> CGImage? {
        let turn = ((rotation % 360) + 360) % 360
        guard turn != 0 else { return image }
        let quarter = turn == 90 || turn == 270
        let width = quarter ? image.height : image.width
        let height = quarter ? image.width : image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Core Graphics turns anticlockwise for a positive angle, about the centre of the new picture.
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(turn) * .pi / 180)
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage()
    }
}
