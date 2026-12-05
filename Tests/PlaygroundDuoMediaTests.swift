import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import Testing

/// The checks that share a display share one media-pattern launch at it; every check still compares the
/// display and the app process with the launch's own reads. The layout changes run in one more launch,
/// each from the display the change before it left.
enum PlaygroundMediaPosition: String, CaseIterable {
    case outer90, outer270, inner270, inner90
    var inner: Bool { rawValue.hasPrefix("inner") }
    var rotation: Int { rawValue.hasSuffix("270") ? 270 : 90 }
}

@Suite("Playground Duo Media E2E", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoMediaTests {
    @Test("Screenshots, streams and recordings at one display, with their refusals", arguments: PlaygroundMediaPosition.allCases)
    func mediaAtDisplay(_ position: PlaygroundMediaPosition) async throws {
        let session = try MediaPlaygroundSession(name: "media-" + position.rawValue)
        let before = try await session.open(inner: position.inner, rotation: position.rotation)
        switch position {
        case .outer90:
            for format in ["raw", "mjpeg", "ffmpeg", "bgra"] {
                try await controlsCheck("selected \(format) stream stopped by SIGINT") {
                    try await selectedStream(session, before: before, format: format, signal: SIGINT)
                }
            }
            try await controlsCheck("stream refusals") { try await streamRefusals(session, before: before) }
            try await controlsCheck("fixed-display recording stopped by SIGTERM") {
                try await fixedRecording(session, before: before, signal: SIGTERM)
            }
            try await controlsCheck("plain recording") { try await plainRecording(session, before: before) }
        case .outer270:
            try await controlsCheck("plain and selected PNG") { try await plainScreenshot(session, before: before) }
        case .inner270:
            for format in ["raw", "mjpeg", "ffmpeg", "bgra"] {
                try await controlsCheck("selected \(format) stream stopped by SIGTERM") {
                    try await selectedStream(session, before: before, format: format, signal: SIGTERM)
                }
            }
        case .inner90:
            try await controlsCheck("plain and selected PNG") { try await plainScreenshot(session, before: before) }
            try await controlsCheck("PNG refusals") { try await screenshotRefusals(session, before: before) }
            try await controlsCheck("fixed-display recording stopped by SIGINT") {
                try await fixedRecording(session, before: before, signal: SIGINT)
            }
            try await controlsCheck("plain recording") { try await plainRecording(session, before: before) }
        }
    }

    /// One launch at inner90: a fixed recording stopped by a turn, then one stopped by a fold, then a
    /// follow-active recording across an opening and two turns, then one across a fold.
    @Test("Fixed recordings stop on layout changes; follow-active recordings follow them")
    func layoutChanges() async throws {
        let session = try MediaPlaygroundSession(name: "media-layout-changes")
        let launched = try await session.open(inner: true, rotation: 90)
        var before = launched
        for change in ["rotate", "fold"] {
            try await controlsCheck("fixed recording stopped by " + change) {
                before = MediaPrepared(catalogue: try await fixedRecordingTransition(session, before: before, change: change),
                    pid: launched.pid)
            }
        }
        // The opening case starts from outer portrait; the fold may have left the outer panel turned.
        var outer = before.catalogue
        for _ in 0..<3 {
            if try outer.activePanel.rotationDegrees() == 0 { break }
            outer = try await session.device.rotateRight(catalogue: outer)
        }
        try #require(try outer.activePanel.rotationDegrees() == 0)
        before = MediaPrepared(catalogue: outer, pid: launched.pid)
        try await controlsCheck("follow-active recording across an opening and two turns") {
            before = MediaPrepared(catalogue: try await followActive(session, before: before, opening: true), pid: launched.pid)
        }
        // The closing case starts at inner90, as it did alone: folding from there brings up the outer panel
        // upright, a different shape from the canvas, so the movie must show black bars. Folding from
        // inner270 brings up outer270, the canvas's own shape, and no bars at all.
        var inner = before.catalogue
        for _ in 0..<3 {
            if try inner.activePanel.rotationDegrees() == 90 { break }
            inner = try await session.device.rotateRight(catalogue: inner)
        }
        try #require(try inner.activePanel.rotationDegrees() == 90)
        before = MediaPrepared(catalogue: inner, pid: launched.pid)
        try await controlsCheck("follow-active recording across a fold") {
            _ = try await followActive(session, before: before, opening: false)
        }
    }

    /// The selected PNG and the plain one, each with all four upright markers, are the same size.
    private func plainScreenshot(_ session: MediaPlaygroundSession, before: MediaPrepared) async throws {
        let selectedURL = session.directory.appendingPathComponent("selected-\(UUID().uuidString).png")
        let plainURL = session.directory.appendingPathComponent("plain-\(UUID().uuidString).png")
        try await session.command(["screenshot", "--output", selectedURL.path] + session.selection(before.catalogue))
        try await session.command(["screenshot", "--output", plainURL.path])
        let selected = try PlaygroundMediaAssertions.image(Data(contentsOf: selectedURL), type: "public.png")
        let plain = try PlaygroundMediaAssertions.image(Data(contentsOf: plainURL), type: "public.png")
        try #require(selected.width > 100 && selected.height > 100)
        try #require(plain.width == selected.width && plain.height == selected.height)
        try await session.requireUnchanged(before)
    }

    private func screenshotRefusals(_ session: MediaPlaygroundSession, before: MediaPrepared) async throws {
        let inactive = try #require(before.catalogue.panels.first { $0.identity != before.catalogue.activePanel.identity })
        let invalid = [
            ["--screen-id", String(before.catalogue.activePanel.identity.displayID)],
            ["--screen-id", String(inactive.identity.displayID), "--screen-uuid", inactive.identity.uniqueID.uuidString],
            Array(session.selection(before.catalogue).dropLast(2)) + ["--expected-boot", "1:1:1"],
        ]
        for (index, options) in invalid.enumerated() {
            let output = session.directory.appendingPathComponent("refused-\(index).png")
            let result = try await session.command(["screenshot", "--output", output.path] + options, allowFailure: true)
            try #require(result.exitCode != 0 && !FileManager.default.fileExists(atPath: output.path))
        }
        let existing = session.directory.appendingPathComponent("keep.png")
        let sentinel = Data("preserve existing output".utf8)
        try sentinel.write(to: existing, options: .withoutOverwriting)
        let result = try await session.command(["screenshot", "--output", existing.path] + session.selection(before.catalogue), allowFailure: true)
        try #require(result.exitCode != 0)
        let retained = try Data(contentsOf: existing)
        try #require(retained == sentinel)
        try await session.requireUnchanged(before)
    }

    /// Two upright frames in the format, then a clean stop on the signal.
    private func selectedStream(_ session: MediaPlaygroundSession, before: MediaPrepared, format: String,
                                signal: Int32) async throws {
        let name = "stream-" + format
        let process = try session.start(["stream-video", "--format", format, "--fps", "2", "--quality", "90", "--scale", "0.25"]
            + session.selection(before.catalogue), name: name)
        do {
            try await session.waitForFrames(process, name: name, prefix: "Selected stream completed frames: ", minimum: 2)
            try process.signal(signal)
            try await process.wait(timeout: 15)
            _ = try PlaygroundMediaProcess.requireClean(directory: session.directory, name: name)
            let stopDiagnostics = try session.stderr(name)
            try #require(process.exitCode == 0, "Stream stop failed: \(stopDiagnostics)")
            let text = try session.stderr(name)
            let records = text.split(separator: "\n").compactMap { line -> StreamRecord? in
                try? JSONDecoder().decode(StreamRecord.self, from: Data(line.utf8))
            }
            let metadata = try #require(records.first { $0.event == "selectedStreamMetadata" })
            let summary = try #require(records.first { $0.event == "selectedStreamComplete" })
            let width = try #require(metadata.width), height = try #require(metadata.height)
            try #require(metadata.format == format && summary.format == format && summary.stopReason == "signal")
            let data = try Data(contentsOf: session.directory.appendingPathComponent(name + ".stdout"))
            let frames = try PlaygroundMediaAssertions.streamFrames(data, format: format, width: width, height: height, complete: true)
            try #require(frames.count >= 2 && summary.completedFrames == frames.count)
            for frame in frames {
                if format == "bgra" {
                    try #require(metadata.bytesPerRow == width * 4 && metadata.pixelLayout == "BGRA-premultiplied-top-to-bottom-packed")
                    _ = try PlaygroundMediaAssertions.markers(frame, width: width, height: height, bytesPerRow: width * 4)
                } else {
                    let decoded = try PlaygroundMediaAssertions.image(frame, type: "public.jpeg")
                    try #require(decoded.width == width && decoded.height == height)
                }
            }
            try await session.requireUnchanged(before)
        } catch { await process.finish(); throw error }
        await process.finish()
    }

    private func streamRefusals(_ session: MediaPlaygroundSession, before: MediaPrepared) async throws {
        let options = [
            ["--screen-id", "1"], Array(session.selection(before.catalogue).dropLast(2)) + ["--expected-boot", "1:1:1"],
            session.selection(before.catalogue) + ["--fps", "0"],
            session.selection(before.catalogue) + ["--scale", "0.01"],
            session.selection(before.catalogue) + ["--quality", "101"],
        ]
        for (index, flags) in options.enumerated() {
            let name = "stream-refusal-\(index)"
            let process = try session.start(["stream-video"] + flags, name: name)
            do {
                try await process.wait(timeout: 15)
                _ = try PlaygroundMediaProcess.requireClean(directory: session.directory, name: name)
                try #require(process.exitCode != 0)
                let bytes = try Data(contentsOf: session.directory.appendingPathComponent(name + ".stdout"))
                try #require(bytes.isEmpty, "Refused stream wrote media bytes.")
            } catch { await process.finish(); throw error }
            await process.finish()
        }
        try await session.requireUnchanged(before)
    }

    private func fixedRecording(_ session: MediaPlaygroundSession, before: MediaPrepared, signal: Int32) async throws {
        let name = "fixed-record"
        let file = session.directory.appendingPathComponent("fixed.mp4")
        let process = try session.start(["record-video", "--verbose", "--output", file.path, "--fps", "2", "--scale", "0.25"]
            + session.selection(before.catalogue), name: name)
        do {
            try await session.waitForFrames(process, name: name, prefix: "Selected recording accepted frames: ", minimum: 2)
            try process.signal(signal)
            try await process.wait(timeout: 20)
            _ = try PlaygroundMediaProcess.requireClean(directory: session.directory, name: name)
            let stopDiagnostics = try session.stderr(name)
            try #require(process.exitCode == 0, "Recording stop failed: \(stopDiagnostics)")
            let receipt: MovieReceipt = try process.receipt(MovieReceipt.self)
            try #require(receipt.output == file.path && receipt.acceptedFrames >= 2)
            try await PlaygroundMediaAssertions.movie(file, width: receipt.width, height: receipt.height, expectedFrames: receipt.acceptedFrames)
            try await session.requireUnchanged(before)
        } catch { await process.finish(); throw error }
        await process.finish()
    }

    /// A plain recording is the lit screen, upright, and input goes through meanwhile.
    private func plainRecording(_ session: MediaPlaygroundSession, before: MediaPrepared) async throws {
        let name = "plain-record"
        let inner = before.catalogue.activePanel.identity.displayID == 3
        let file = session.directory.appendingPathComponent("plain.mp4")
        let process = try session.start(["record-video", "--output", file.path, "--fps", "10", "--scale", "0.25"], name: name)
        do {
            // Plain progress: "Captured 10 frames (9.8 FPS actual)".
            let deadline = ProcessInfo.processInfo.systemUptime + 30
            var progress = try session.stderr(name)
            while !progress.contains("Captured ") {
                try #require(process.isRunning, "Recording ended early: \(progress)")
                try #require(ProcessInfo.processInfo.systemUptime < deadline, "No recorded frames: \(progress)")
                try await Task.sleep(nanoseconds: 50_000_000)
                progress = try session.stderr(name)
            }
            // The recording holds no input lease: a key that changes nothing on this page is accepted.
            try await session.command(["key", "225"])
            try process.signal(SIGINT)
            try await process.wait(timeout: 20)
            let stopDiagnostics = try session.stderr(name)
            try #require(process.exitCode == 0, "Recording stop failed: \(stopDiagnostics)")

            // The movie is the active screen's shape, a quarter of its size, with every frame upright.
            let asset = AVURLAsset(url: file)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let size = try await track.load(.naturalSize)
            let panel = before.catalogue.activePanel
            let upright = (width: panel.nativePixelHeight, height: panel.nativePixelWidth)
            #expect(abs(size.width - upright.width / 4) <= 2 && abs(size.height - upright.height / 4) <= 2,
                "The movie is \(size), not a quarter of the \(inner ? "inner" : "outer") screen turned upright.")
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            try #require(reader.startReading())
            var frames = 0
            while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
            try #require(frames >= 10)
            try await PlaygroundMediaAssertions.movie(file, width: Int(size.width), height: Int(size.height), expectedFrames: frames)
            try await session.requireUnchanged(before)
        } catch { await process.finish(); throw error }
        await process.finish()
    }

    /// Returns the display after the change.
    private func fixedRecordingTransition(_ session: MediaPlaygroundSession, before: MediaPrepared,
                                          change: String) async throws -> DuoCatalogue {
        let name = "fixed-record-" + change
        let file = session.directory.appendingPathComponent("must-not-publish-\(change).mp4")
        let process = try session.start(["record-video", "--output", file.path, "--fps", "2", "--scale", "0.25"]
            + session.selection(before.catalogue), name: name)
        do {
            try await session.waitForFrames(process, name: name, prefix: "Selected recording accepted frames: ", minimum: 1)
            try await session.external(change, before: before.catalogue)
            try await process.wait(timeout: 20)
            _ = try PlaygroundMediaProcess.requireClean(directory: session.directory, name: name)
            try #require(process.exitCode != 0 && !FileManager.default.fileExists(atPath: file.path))
            let after = try await session.device.catalogue(boot: before.catalogue.bootIdentity)
            let fresh = session.directory.appendingPathComponent("fresh-\(change).png")
            try await session.command(["screenshot", "--output", fresh.path] + session.selection(after))
            _ = try PlaygroundMediaAssertions.image(Data(contentsOf: fresh), type: "public.png")
            try await session.requireSameApp(before.pid)
            await process.finish()
            return after
        } catch { await process.finish(); throw error }
    }

    /// Returns the display the recording ends on.
    private func followActive(_ session: MediaPlaygroundSession, before: MediaPrepared,
                              opening: Bool) async throws -> DuoCatalogue {
        let name = opening ? "follow-open" : "follow-close"
        var layouts = [try await session.markerLayout(catalogue: before.catalogue, pid: before.pid)]
        let file = session.directory.appendingPathComponent(name + ".mp4")
        let process = try session.start(["record-video", "--verbose", "--follow-active-display", "--expected-boot", before.catalogue.bootIdentity,
            "--output", file.path, "--fps", "2", "--scale", "0.25"], name: name)
        do {
            try await session.waitForFrames(process, name: name, prefix: "Follow-active recording accepted frames: ", minimum: 2)
            try await session.external(opening ? "open" : "fold", before: before.catalogue)
            var after = try await session.device.catalogue(boot: before.catalogue.bootIdentity)
            layouts.append(try await session.markerLayout(catalogue: after, pid: before.pid))
            try await session.waitForFrames(process, name: name, prefix: "Follow-active recording accepted frames: ", minimum: 4)
            if opening {
                for _ in 0..<2 {
                    try await session.external("rotate", before: after)
                    after = try await session.device.catalogue(boot: before.catalogue.bootIdentity)
                    layouts.append(try await session.markerLayout(catalogue: after, pid: before.pid))
                    let count = try session.acceptedFrames(name, prefix: "Follow-active recording accepted frames: ")
                    try await session.waitForFrames(process, name: name, prefix: "Follow-active recording accepted frames: ", minimum: count + 1)
                }
            }
            try process.signal(SIGINT)
            try await process.wait(timeout: 20)
            _ = try PlaygroundMediaProcess.requireClean(directory: session.directory, name: name)
            let stopDiagnostics = try session.stderr(name)
            try #require(process.exitCode == 0, "Recording stop failed: \(stopDiagnostics)")
            let receipt: MovieReceipt = try process.receipt(MovieReceipt.self)
            try #require((receipt.observedContextChanges ?? 0) > 0)
            try await PlaygroundMediaAssertions.movie(file, width: receipt.width, height: receipt.height,
                expectedFrames: receipt.acceptedFrames, layouts: layouts)
            try await session.requireSameApp(before.pid)
            await process.finish()
            return after
        } catch { await process.finish(); throw error }
    }
}

struct MediaPlaygroundSession {
    let app: CorePlaygroundSession
    let device: DuoPlaygroundSession
    let udid: String
    let cli: String
    let directory: URL

    init(name: String) throws {
        app = try CorePlaygroundSession(); device = try DuoPlaygroundSession()
        udid = try TestHelpers.requireSimulatorUDID(); cli = try TestHelpers.getAxePath()
        let root = try #require(ProcessInfo.processInfo.environment["AXE_E2E_ARTIFACT_DIR"])
        directory = URL(fileURLWithPath: root).appendingPathComponent(name + "-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func open(inner: Bool, rotation: Int) async throws -> MediaPrepared {
        let original = try await device.catalogue()
        let current = try await device.position(inner ? .open : .closed, rotation: rotation, boot: original.bootIdentity)
        let target = DuoPlaygroundLaunchTarget(bootIdentity: current.bootIdentity, panel: current.activePanel)
        let pid = try await DuoPlaygroundLaunchTarget.$current.withValue(target) {
            let pid = try await device.launch(screen: "media-pattern")
            _ = try await app.waitFor("visible capture markers") { app.value("media-pattern-phase", in: $0) == "0" }
            _ = try await DuoPlaygroundLaunchTarget.prepareIfNeeded()
            return pid
        }
        return MediaPrepared(catalogue: try await device.catalogue(boot: original.bootIdentity), pid: pid)
    }

    func markerLayout(catalogue: DuoCatalogue, pid: Int32) async throws -> PlaygroundMediaLayout {
        // The legacy read does not compete for the recording's selected input lease.
        let state = try await requireSameApp(pid)
        let panel = catalogue.activePanel
        let rotation = try panel.rotationDegrees()
        try #require(panel.pointScale > 0 && panel.nativePixelWidth.isFinite && panel.nativePixelHeight.isFinite
            && panel.nativePixelWidth > 0 && panel.nativePixelHeight > 0)
        let scale = Double(panel.pointScale), sideways = rotation == 90 || rotation == 270
        let width = (sideways ? panel.nativePixelHeight : panel.nativePixelWidth) / scale
        let height = (sideways ? panel.nativePixelWidth : panel.nativePixelHeight) / scale
        var cells: [CGRect] = []
        for index in 0..<4 {
            let cell = try app.element("media-pattern-cell-\(index)", in: state)
            let frame = try app.frame(of: cell)
            try #require(cell.value == String(index) && frame.x >= 0 && frame.y >= 0
                && frame.x + frame.width <= width && frame.y + frame.height <= height)
            cells.append(CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))
        }
        let fresh = try await device.catalogue(boot: catalogue.bootIdentity)
        try #require(fresh.activePanel == catalogue.activePanel)
        let name = "display\(panel.identity.displayID)-rot\(rotation)"
        print("Visible media layout \(name): source=\(width)x\(height), cells=\(cells)")
        return PlaygroundMediaLayout(name: name, width: width, height: height, cells: cells)
    }

    func selection(_ value: DuoCatalogue) -> [String] {
        ["--screen-id", String(value.activePanel.identity.displayID), "--screen-uuid", value.activePanel.identity.uniqueID.uuidString,
         "--expected-boot", value.bootIdentity]
    }

    func start(_ arguments: [String], name: String, phase: String? = nil) throws -> PlaygroundTestProcess {
        try PlaygroundMediaProcess.start(cli: cli, arguments: arguments + ["--udid", udid],
                                         directory: directory, name: name, phase: phase)
    }

    @discardableResult
    func command(_ arguments: [String], allowFailure: Bool = false) async throws -> CommandOutput {
        let name = "capture-" + UUID().uuidString
        let process = try start(arguments, name: name)
        do {
            try await process.wait(timeout: 35)
            _ = try PlaygroundMediaProcess.requireClean(directory: directory, name: name)
            let output = try process.diagnostics()
            let result = CommandOutput(output: output, exitCode: process.exitCode)
            if !allowFailure { try #require(result.exitCode == 0, "Media command failed: \(output)") }
            await process.finish()
            return result
        } catch { await process.finish(); throw error }
    }

    func stderr(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name + ".stderr"), encoding: .utf8)
    }

    func acceptedFrames(_ name: String, prefix: String) throws -> Int {
        try stderr(name).split(separator: "\n").compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }.max() ?? 0
    }

    func waitForFrames(_ process: PlaygroundTestProcess, name: String, prefix: String, minimum: Int) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        repeat {
            let diagnostics = try stderr(name)
            try #require(process.isRunning, "Capture ended before the required frames: \(diagnostics)")
            if try acceptedFrames(name, prefix: prefix) >= minimum { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("No \(minimum) accepted frames: \(try stderr(name))")
    }

    func requireUnchanged(_ before: MediaPrepared) async throws {
        let after = try await device.catalogue(boot: before.catalogue.bootIdentity)
        try #require(after.activePanel == before.catalogue.activePanel)
        try await requireSameApp(before.pid)
    }

    @discardableResult
    func requireSameApp(_ pid: Int32) async throws -> UIElement {
        let result = try await CommandRunner.run(["xcrun", "simctl", "spawn", udid, "launchctl", "list"].map(shellQuote).joined(separator: " "), timeout: 10)
        let rows = result.output.split(separator: "\n").filter { $0.contains("com.cameroncooke.AxePlayground") }
        try #require(rows.count == 1 && rows[0].split(whereSeparator: \.isWhitespace).first == Substring(String(pid)))
        let state = try await app.state()
        try #require(app.value("media-pattern-phase", in: state) == "0")
        return state
    }

    func external(_ change: String, before: DuoCatalogue) async throws {
        let tool = try #require(ProcessInfo.processInfo.environment["AXE_DUO_STATE_CHANGE_PATH"])
        let panel = before.activePanel.identity
        let args = [change == "open" ? "fold" : change, before.bootIdentity, String(panel.displayID), panel.uniqueID.uuidString, change == "open" ? "180" : "0",
            directory.appendingPathComponent("change-" + UUID().uuidString + ".json").path, udid]
        let result = try await CommandRunner.run(([tool] + args).map(shellQuote).joined(separator: " "), timeout: 20)
        try #require(result.exitCode == 0)
    }
}

struct MediaPrepared { let catalogue: DuoCatalogue; let pid: Int32 }
private struct StreamRecord: Decodable {
    let event: String
    let format: String
    let width: Int?
    let height: Int?
    let bytesPerRow: Int?
    let pixelLayout: String?
    let completedFrames: Int?
    let stopReason: String?
}
/// The `--verbose` recording receipt.
private struct MovieReceipt: Decodable {
    let output: String
    let width: Int
    let height: Int
    let acceptedFrames: Int
    let observedContextChanges: Int?
}
