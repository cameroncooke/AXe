import Foundation
import MirrorProtocol
import PairingFeature
import Testing

@Suite("Nearby Macs: found on the network, asked, never paired by it")
struct NearbyTests {
    @Test("A name from the network is cut to one short plain line")
    func names() {
        #expect(MirrorNearby.tidy("  Cam's\niPhone\u{07}  15  ") == "Cam's iPhone 15")
        #expect(MirrorNearby.tidy(String(repeating: "a", count: 200)).count == MirrorNearby.longestName)
        #expect(MirrorNearby.knock(in: MirrorNearby.line(MirrorNearby.Knock(name: "iPad\r\nPro"))) == MirrorNearby.Knock(name: "iPad Pro"))
    }

    @Test("What is not a knock is not taken for one")
    func junk() {
        #expect(MirrorNearby.knock(in: Data("GET / HTTP/1.1\r\n".utf8)) == nil)
        #expect(MirrorNearby.knock(in: MirrorNearby.line(MirrorNearby.Knock(name: " \n "))) == nil, "No name left")
        #expect(MirrorNearby.knock(in: Data(repeating: 0x41, count: MirrorNearby.longestMessage + 1)) == nil)
        #expect(MirrorNearby.answer(in: Data("{}\n".utf8)) == nil)
    }

    /// The whole of it on this Mac: an advert goes up, a browser finds it, and asking it reaches
    /// whoever shows the code. This Mac must be allowed its own local network, as a terminal is.
    @Test("A Mac with the app open is found, and asking it reaches the app")
    @MainActor
    func foundAndAsked() async throws {
        let name = "AXe Test Mac \(UInt32.random(in: 1000...9999))"
        let asked = Asked()
        let advert = MirrorNearbyAdvert(name: name) { asked.take($0); return true }
        advert.start()
        defer { advert.stop() }

        let nearby = NearbyMacs()
        nearby.start(excluding: "Some Other Mac")
        defer { nearby.stop() }
        let mac = try #require(await eventually { nearby.macs.first { $0.name == name } }, "The advert was not found")
        #expect(await nearby.ask(mac, as: "Test\niPhone") == true)
        #expect(asked.names == ["Test iPhone"])
        // Asking twice in a moment shows one code, not two.
        #expect(await nearby.ask(mac, as: "Test iPhone") == true)
        #expect(asked.names == ["Test iPhone"])
    }

    @Test("A Mac that runs axe alone is found, and says it shows nothing")
    @MainActor
    func headless() async throws {
        let name = "AXe Test Server \(UInt32.random(in: 1000...9999))"
        let advert = MirrorNearbyAdvert(name: name)
        advert.start()
        defer { advert.stop() }
        let nearby = NearbyMacs()
        nearby.start()
        defer { nearby.stop() }
        let mac = try #require(await eventually { nearby.macs.first { $0.name == name } }, "The advert was not found")
        #expect(await nearby.ask(mac, as: "Test iPhone") == false)
    }

    @Test("This Mac's own advert is left out of its own list")
    @MainActor
    func leavesOutItself() async throws {
        let own = "AXe Test Own \(UInt32.random(in: 1000...9999))", other = "AXe Test Other \(UInt32.random(in: 1000...9999))"
        let adverts = [MirrorNearbyAdvert(name: own), MirrorNearbyAdvert(name: other)]
        adverts.forEach { $0.start() }
        defer { adverts.forEach { $0.stop() } }
        let nearby = NearbyMacs()
        nearby.start(excluding: own)
        defer { nearby.stop() }
        _ = try #require(await eventually { nearby.macs.first { $0.name == other } })
        #expect(!nearby.macs.contains { $0.name == own })
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var taken: [String] = []
    func take(_ name: String) { lock.withLock { taken.append(name) } }
    var names: [String] { lock.withLock { taken } }
}

/// Waits up to ten seconds for something to be there.
@MainActor
private func eventually<Value>(_ look: () -> Value?) async -> Value? {
    for _ in 0..<100 {
        if let value = look() { return value }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
}
