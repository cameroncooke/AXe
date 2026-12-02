import Foundation
import Testing
@testable import AXe

@Suite("H.264 access units for native device recording")
struct H264AccessUnitTests {
    private static func annexB(_ units: [[UInt8]], longStart: Bool = true) -> Data {
        var data = Data()
        for (index, unit) in units.enumerated() {
            data.append(contentsOf: longStart || index == 0 ? [0, 0, 0, 1] : [0, 0, 1])
            data.append(contentsOf: unit)
        }
        return data
    }

    @Test("A keyframe's parameter sets are taken out and its slices kept, each after its length")
    func keyframe() {
        let sps: [UInt8] = [0x67, 0x64, 0x00, 0x33], pps: [UInt8] = [0x68, 0xEE, 0x3C], slice: [UInt8] = [0x65, 0x88, 0x84, 0x00, 0x21]
        let unit = H264AccessUnit(annexB: Self.annexB([[0x09, 0xF0], sps, pps, slice]))
        #expect(unit.isKeyframe)
        #expect(unit.sps == [Data(sps)])
        #expect(unit.pps == [Data(pps)])
        #expect(unit.units == [Data(slice)])
        #expect(unit.sampleData == Data([0, 0, 0, 5] + slice))
    }

    @Test("A picture between keyframes has no parameter sets and is not a keyframe")
    func delta() {
        let first: [UInt8] = [0x41, 0x9A, 0x24], second: [UInt8] = [0x41, 0x9B, 0x01, 0x02]
        let unit = H264AccessUnit(annexB: Self.annexB([first, second], longStart: false))
        #expect(!unit.isKeyframe)
        #expect(unit.sps.isEmpty && unit.pps.isEmpty)
        #expect(unit.units == [Data(first), Data(second)])
        #expect(unit.sampleData == Data([0, 0, 0, 3] + first + [0, 0, 0, 4] + second))
    }

    @Test("Zero bytes inside a unit stay; the zeros before the next start code do not")
    func zeros() {
        // A slice that contains 00 00 03 (an escaped zero run) and ends before a four-byte start code.
        let slice: [UInt8] = [0x65, 0x00, 0x00, 0x03, 0x01, 0x7F]
        let unit = H264AccessUnit(annexB: Self.annexB([slice, [0x41, 0x01]]))
        #expect(unit.units == [Data(slice), Data([0x41, 0x01])])
    }

    @Test("Bytes with no start code hold no units")
    func empty() {
        let unit = H264AccessUnit(annexB: Data([0x65, 0x88, 0x84]))
        #expect(unit.units.isEmpty && !unit.isKeyframe)
        #expect(unit.sampleData.isEmpty)
    }

    @Test("A physical device records its own stream unless a screenshot option is given")
    func route() throws {
        let device = "00008160-001844641E280036"
        #expect(try !RecordVideo.parse(["--udid", device]).recordsFromScreenshots)
        #expect(try !RecordVideo.parse(["--udid", device, "--native"]).recordsFromScreenshots)
        for option in [["--fps", "3"], ["--quality", "60"], ["--scale", "0.5"]] {
            #expect(try RecordVideo.parse(["--udid", device] + option).recordsFromScreenshots)
            // The flag from before the stream was the default names the other route.
            #expect(throws: (any Error).self) { try RecordVideo.parse(["--udid", device, "--native"] + option) }
        }
        // A simulator has no such stream.
        #expect(throws: (any Error).self) {
            try RecordVideo.parse(["--udid", "48FD3C41-2F4F-4A47-AFF1-FCB6A966B154", "--native"])
        }
    }
}
