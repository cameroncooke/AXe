import AVFoundation
import CoreMedia
import Foundation

/// One H.264 access unit as the stream carries it: its parameter sets, if any, and its picture data.
struct H264AccessUnit {
    let sps: [Data]
    let pps: [Data]
    /// The slices and other units that belong in the sample, without parameter sets or delimiters.
    let units: [Data]
    let isKeyframe: Bool

    /// Splits an Annex B access unit at its start codes, `00 00 01` with any number of zero bytes before.
    init(annexB data: Data) {
        var sps: [Data] = [], pps: [Data] = [], units: [Data] = []
        var keyframe = false
        let bytes = [UInt8](data)
        var starts: [(code: Int, payload: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append((index, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        for (position, start) in starts.enumerated() {
            var end = position + 1 < starts.count ? starts[position + 1].code : bytes.count
            // The zero bytes before the next start code belong to it, not to this unit.
            while position + 1 < starts.count, end > start.payload, bytes[end - 1] == 0 { end -= 1 }
            guard end > start.payload else { continue }
            let unit = Data(bytes[start.payload..<end])
            switch unit[unit.startIndex] & 0x1F {
            case 7: sps.append(unit)
            case 8: pps.append(unit)
            case 9: break
            case 5: keyframe = true; units.append(unit)
            default: units.append(unit)
            }
        }
        self.sps = sps
        self.pps = pps
        self.units = units
        isKeyframe = keyframe
    }

    /// The picture data as a sample holds it: each unit after its length in four big-endian bytes.
    var sampleData: Data {
        var data = Data()
        for unit in units {
            var length = UInt32(unit.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(unit)
        }
        return data
    }
}

/// Records the device's own H.264 display stream into an MP4, without encoding it again. The device
/// sends about 50 to 60 pictures a second, where a recording made from screenshots reaches one to three.
@MainActor
enum PhysicalDeviceNativeRecording {
    static func run(device: CoreDevice, output: String?, verbose: Bool) async throws {
        try await SelectedMediaCapture.run { owner in
            let destination = try SelectedVideoRecording.outputURL(output)
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".axe-device-video-" + UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: temporary) }

            let stream = try await PhysicalDeviceDisplayStream.start(for: device)
            let result: Result<Receipt, Error>
            do {
                var receipt = try await record(stream, owner: owner, to: temporary)
                try SelectedVideoRecording.publish(temporary: temporary, destination: destination)
                receipt.output = destination.path
                result = .success(receipt)
                RecordVideo.progress("Device recording saved. Waiting for the device to end its stream, up to 20 seconds.")
            } catch {
                result = .failure(error)
            }
            // The file is complete before the device is asked to end its stream, which takes up to 20 s.
            do {
                try await stream.stop()
            } catch {
                if case let .failure(captureError) = result {
                    throw CLIOutputFailure(code: "cleanupUncertain",
                        message: "\(error.localizedDescription) Capture failed: \(captureError.localizedDescription)")
                }
                throw error
            }
            let receipt = try result.get()
            if verbose {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                try CLIOutput.writeJSONData(try encoder.encode(receipt))
            } else {
                try MediaOutput(path: receipt.output, pixelWidth: receipt.width, pixelHeight: receipt.height,
                    frames: Int64(receipt.acceptedFrames)).emit()
            }
        }
    }

    private static func record(_ stream: PhysicalDeviceDisplayStream, owner: SelectedMediaCapture,
                               to file: URL) async throws -> Receipt {
        var codec = H264RTPDepacketizer(payloadType: stream.rtpPayloadType)
        let rotation = stream.nativeFrameRotation ?? 0
        let packetTimeout: Duration = .seconds(12)
        let clock = ContinuousClock()
        let firstFrameDeadline = clock.now + packetTimeout
        var packetDeadline = firstFrameDeadline
        var writer: Writer?
        var first: ContinuousClock.Instant?
        var last = CMTime.invalid
        var frames = 0

        while !owner.stopRequested {
            try Task.checkCancellation()
            let now = clock.now
            if frames == 0, now >= firstFrameDeadline {
                let failure = await stream.stallFailure()
                guard failure.code == "deviceStreamReplaced" else {
                    throw CLIOutputFailure(code: "deviceStreamUnavailable",
                        message: "The device did not send a complete H.264 keyframe.")
                }
                throw failure
            }
            if now >= packetDeadline { throw await stream.stallFailure() }
            let datagram: Data
            do {
                datagram = try await stream.receive(timeout: 1)
            } catch DeviceServiceError.timeout {
                continue
            }
            packetDeadline = clock.now + packetTimeout
            guard let frame = try codec.accept(datagram) else { continue }
            let unit = H264AccessUnit(annexB: frame)
            if writer == nil {
                // A movie starts on a keyframe that carries its parameter sets.
                guard unit.isKeyframe, let sps = unit.sps.first, let pps = unit.pps.first else { continue }
                writer = try Writer(file: file, sps: sps, pps: pps, rotation: rotation)
                first = clock.now
            }
            guard let writer, let first, !unit.units.isEmpty else { continue }
            var time = CMTime(seconds: (clock.now - first).timeInterval, preferredTimescale: 90_000)
            if last.isValid, time <= last { time = CMTimeAdd(last, CMTime(value: 1, timescale: 90_000)) }
            try await writer.append(unit, at: time)
            last = time
            frames += 1
            if frames == 1 || frames % 60 == 0 { RecordVideo.progress("Device recording accepted frames: \(frames)") }
        }
        guard let writer, frames > 0, last.isValid else {
            throw CLIOutputFailure(code: "noMediaFrames", message: "Device capture stopped before a complete frame.")
        }
        try await writer.finish()
        let turned = rotation == 90 || rotation == 270
        return Receipt(output: file.path, width: turned ? writer.height : writer.width,
            height: turned ? writer.width : writer.height, acceptedFrames: frames,
            hostCaptureSpanSeconds: last.seconds, achievedFPS: frames > 1 && last.seconds > 0 ? Double(frames - 1) / last.seconds : nil,
            rotationDegrees: rotation)
    }

    /// The `--verbose` receipt. Sizes are pixels as the movie plays, after its rotation.
    private struct Receipt: Encodable {
        let source = "coreDeviceDisplayStreamH264"
        let stopReason = "signal"
        var output: String
        let width: Int
        let height: Int
        let acceptedFrames: Int
        let hostCaptureSpanSeconds: Double
        let achievedFPS: Double?
        /// Clockwise degrees the movie's transform turns the device's pictures so that they play upright.
        let rotationDegrees: Int
    }

    private final class Writer {
        private let writer: AVAssetWriter
        private let input: AVAssetWriterInput
        private let format: CMFormatDescription
        let width: Int
        let height: Int

        init(file: URL, sps: Data, pps: Data, rotation: Int) throws {
            var description: CMFormatDescription?
            let status = sps.withUnsafeBytes { spsBytes in
                pps.withUnsafeBytes { ppsBytes in
                    let pointers = [spsBytes.bindMemory(to: UInt8.self).baseAddress!, ppsBytes.bindMemory(to: UInt8.self).baseAddress!]
                    let sizes = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                        parameterSetCount: 2, parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &description)
                }
            }
            guard status == noErr, let description else {
                throw CLIOutputFailure(code: "deviceStreamUnavailable", message: "The device's H.264 settings could not be read.")
            }
            format = description
            let size = CMVideoFormatDescriptionGetDimensions(description)
            width = Int(size.width)
            height = Int(size.height)
            writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
            input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: description)
            input.expectsMediaDataInRealTime = true
            // The pictures keep the panel's native orientation; the movie says how to turn them upright.
            switch rotation {
            case 90: input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
            case 180: input.transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(width), ty: CGFloat(height))
            case 270: input.transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(width))
            default: break
            }
            guard writer.canAdd(input) else {
                throw CLIOutputFailure(code: "outputFailed", message: "The movie file does not accept the device's H.264 stream.")
            }
            writer.add(input)
            guard writer.startWriting() else {
                throw writer.error ?? CLIOutputFailure(code: "outputFailed", message: "The movie file could not be started.")
            }
            writer.startSession(atSourceTime: .zero)
        }

        func append(_ unit: H264AccessUnit, at time: CMTime) async throws {
            let data = unit.sampleData
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: data.count,
                    flags: 0, blockBufferOut: &block) == noErr, let block,
                  data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                    offsetIntoDestination: 0, dataLength: data.count) }) == noErr else {
                throw CLIOutputFailure(code: "outputFailed", message: "A device video frame could not be stored.")
            }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
            var size = data.count
            var sample: CMSampleBuffer?
            guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                    sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                    sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else {
                throw CLIOutputFailure(code: "outputFailed", message: "A device video frame could not be stored.")
            }
            if !unit.isKeyframe,
               let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
                attachments.first?[kCMSampleAttachmentKey_NotSync] = true
            }
            // The file writer falls behind for a moment now and then; a picture waits at most half a second.
            let deadline = ContinuousClock.now + .milliseconds(500)
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < deadline else {
                    throw CLIOutputFailure(code: "outputFailed", message: "The movie file stopped accepting video.")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard input.append(sample) else {
                throw writer.error ?? CLIOutputFailure(code: "outputFailed", message: "The movie file rejected a video frame.")
            }
        }

        func finish() async throws {
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? CLIOutputFailure(code: "outputFailed", message: "The movie file could not be finished.")
            }
        }
    }
}
