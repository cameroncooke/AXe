import Foundation
import Testing
@testable import AXe

/// First-time Xcode pairing over the Developer VPN: what the Mac and the device say to each
/// other. Both sides compile the file under test, and the bridge's Python reads the same device
/// records, so the cases for those are in a file both test suites read.
@Suite("Developer pairing")
struct DeveloperPairingTests {
    private func txt(_ fields: String...) -> Data {
        fields.reduce(into: Data()) { data, field in
            data.append(UInt8(field.utf8.count))
            data.append(Data(field.utf8))
        }
    }

    private var descriptor: PairingDescriptor {
        PairingDescriptor(name: "CDEFF54D-089D-4CC8-913A-86B95EC21272",
                          txt: txt("identifier=CDEFF54D-089D-4CC8-913A-86B95EC21272", "authTag=q83vEjRWeJA=", "model=Mac17,7",
                                   "name=Studio Mac", "flags=1", "ver=26", "minVer=17"))
    }

    @Test("A Mac's advert goes to the device unchanged, and names the Mac as Settings will")
    func descriptorRoundTrip() throws {
        let framed = try descriptor.framed()
        let length = try PairingDescriptor.length(header: framed.prefix(4))
        #expect(length == framed.count - 4)
        let received = try PairingDescriptor.decode(framed.dropFirst(4))
        #expect(received == descriptor)
        #expect(received.txt == descriptor.txt)
        #expect(received.hostName == "Studio Mac")
        #expect(PairingDescriptor(name: "A", txt: txt("flags=1")).hostName == nil)
    }

    @Test("Only the pairing service's own advert can be listed on a device")
    func descriptorRefusals() {
        func refused(_ descriptor: PairingDescriptor) -> Bool {
            (try? descriptor.validate()) == nil
        }
        #expect(!refused(descriptor))
        #expect(!refused(PairingDescriptor(name: descriptor.name, type: "_remotepairing-pairable-host._tcp.", txt: descriptor.txt)))
        // Any other service type would put something else in a device's Settings, or on its network.
        #expect(refused(PairingDescriptor(name: descriptor.name, type: "_airplay._tcp", txt: descriptor.txt)))
        #expect(refused(PairingDescriptor(name: descriptor.name, type: "_remotepairing._tcp", txt: descriptor.txt)))
        #expect(refused(PairingDescriptor(name: "", txt: descriptor.txt)))
        #expect(refused(PairingDescriptor(name: String(repeating: "n", count: 64), txt: descriptor.txt)))
        #expect(refused(PairingDescriptor(name: descriptor.name, txt: Data())))
        #expect(refused(PairingDescriptor(name: descriptor.name, txt: Data([9, 65]))))
        #expect(refused(PairingDescriptor(name: descriptor.name, txt: Data(repeating: 0, count: 4097))))
    }

    @Test("A length that could not be a descriptor's is refused before anything is read")
    func descriptorLength() {
        #expect((try? PairingDescriptor.length(header: Data([0, 0, 0, 0]))) == nil)
        #expect((try? PairingDescriptor.length(header: Data([0, 0, 0x20, 1]))) == nil)
        #expect((try? PairingDescriptor.length(header: Data([0xff, 0xff, 0xff, 0xff]))) == nil)
        #expect((try? PairingDescriptor.length(header: Data([0, 0, 1]))) == nil)
        #expect((try? PairingDescriptor.length(header: Data([0, 0, 0x20, 0]))) == 8192)
        #expect((try? PairingDescriptor.decode(Data("{}".utf8))) == nil)
        #expect((try? PairingDescriptor.decode(Data(repeating: 32, count: 8193))) == nil)
    }

    @Test("The code and the outcome reach the device as lines, and nothing else is taken for one")
    func events() {
        for event in [PairingEvent.code("012345"), .paired, .failed] {
            #expect(PairingEvent(line: event.line) == event)
            #expect(event.line.utf8.count <= PairingEvent.maximumLineLength)
        }
        #expect(PairingEvent(line: "code 012345") == .code("012345"))
        for line in ["", "code", "code ", "code 12a456", "code 123", "code 1234567890123", "code 123456 ", "Paired", "paired now", "code １２３４５６"] {
            #expect(PairingEvent(line: line) == nil)
        }
        #expect(PairingEvent.spaced("012345") == "012 345")
        #expect(PairingEvent.spaced("12345678") == "12345678")
    }

    @Test("The app in front has iOS show the code's banner, unless the code is on its own screen")
    func bannerInFront() {
        #expect(PairingEvent.bannerInFront(identifier: PairingEvent.noticeIdentifier, codeOnScreen: false))
        #expect(!PairingEvent.bannerInFront(identifier: PairingEvent.noticeIdentifier, codeOnScreen: true))
        #expect(!PairingEvent.bannerInFront(identifier: "something-else", codeOnScreen: false))
    }

    @Test("What the Mac answers a device that asks has three values, and no other byte is one")
    func replies() {
        #expect(PairingOfferReply(rawValue: 0) == .notNeeded)
        #expect(PairingOfferReply(rawValue: 1) == .offered)
        #expect(PairingOfferReply(rawValue: 2) == .unavailable)
        #expect(PairingOfferReply(rawValue: 3) == nil)
    }

    private struct RecordCase: Decodable {
        let what: String
        let text: String
        let valid: Bool
    }

    /// The same cases the bridge's Python is tested with: a record one side takes and the other
    /// refuses would be found by nobody until a device could not be reached.
    @Test("A device's record is taken or refused exactly as the bridge's Python takes or refuses it")
    func deviceRecords() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "experiments/remote-device/fixtures/device-records.json")
        let cases = try JSONDecoder().decode([RecordCase].self, from: Data(contentsOf: file))
        #expect(cases.count >= 20)
        for item in cases {
            let datagram = DeviceDiscoveryRecord.prefix + Data(item.text.utf8)
            let record = try? DeviceDiscoveryRecord.decode(datagram)
            #expect((record != nil) == item.valid, "\(item.what)")
            // What was taken is sent on as it came.
            if let record { #expect((try? DeviceDiscoveryRecord.decode(record.datagram())) == record, "\(item.what)") }
        }
    }

    @Test("A record without its prefix, or too long for one datagram, is not a record")
    func deviceRecordFraming() throws {
        let name = "0F2C0603-75EE-4EB8-B0C9-A255032F6F67"
        let record = DeviceDiscoveryRecord(name: name, port: 49152, txt: txt("identifier=\(name)", "authTag=c3RhbmRpbg==", "ver=24"))
        let datagram = try record.datagram()
        #expect(datagram.starts(with: Data("axe-device/1 ".utf8)))
        #expect(datagram.count <= DeviceDiscoveryRecord.maximumDatagramLength)
        #expect((try? DeviceDiscoveryRecord.decode(datagram.dropFirst(1))) == nil)
        #expect((try? DeviceDiscoveryRecord.decode(datagram + Data(repeating: 32, count: 512))) == nil)
        // 384 bytes of TXT is allowed by itself and does not fit a datagram once encoded.
        let padding = (0..<4).map { "k\($0)=" + String(repeating: "v", count: 60) }
        let long = DeviceDiscoveryRecord(name: name, port: 49152, txt: padding.reduce(into: txt("identifier=\(name)", "authTag=c3RhbmRpbg==", "ver=24")) {
            $0.append(UInt8($1.utf8.count)); $0.append(Data($1.utf8))
        })
        #expect((try? long.validate()) != nil)
        #expect((try? long.datagram()) == nil)
    }
}
