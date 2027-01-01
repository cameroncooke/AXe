import Foundation
import MirrorCore
import MirrorProtocol
import Testing

// What the app says of itself to a Mac, and what it says about a Mac from what the Mac said.
@Suite("Hello")
@MainActor
struct HelloTests {
    private func host(_ hello: MirrorHello?, vpnHostID: String? = nil) -> PairedHost {
        PairedHost(id: "aa11", name: "Studio", homeRelay: "", relays: [], paired: Date(timeIntervalSince1970: 0), vpnHostID: vpnHostID, hello: hello)
    }

    @Test("An app lists only what this build really has")
    func appHello() {
        var phone = MirrorPlatform()
        phone.version = { "1.3" }
        #expect(phone.hello == MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers]))
        phone.vpn = StubVPN()
        #expect(phone.hello.has(.developerVPN))

        var mac = MirrorPlatform()
        mac.product = .mac
        mac.installsBuilds = false
        mac.version = { "1.0" }
        #expect(mac.hello == MirrorHello(product: .mac, version: "1.0", features: []))
    }

    @Test("A Mac paired before the hello existed still loads, with nothing said")
    func oldRecord() throws {
        let old = #"{"id":"aa11","name":"Studio","homeRelay":"","relays":[],"paired":0}"#
        let host = try JSONDecoder().decode(PairedHost.self, from: Data(old.utf8))
        #expect(host.hello == nil)
        // Nothing is known of that Mac's AXe, which may be the newest: it is not called old.
        #expect(host.developerVPNNotSetUp == "The Developer VPN is set up the next time this device reaches Studio.")
        // Paired from this app or reached by it, and the Mac still said nothing: then it is an older AXe.
        var again = host
        again.asked = true
        #expect(again.developerVPNNotSetUp
            == "Developer VPN requires AXe 2.4 or later. Studio runs an older version. Update AXe on that Mac, or install AXe for Mac. Mirror works as it is.")
    }

    @Test("A Mac paired before this app had the Developer VPN gives its VPN identity on connecting, with no pairing again")
    func vpnIdentityOnConnect() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hello-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"[{"id":"aa11","name":"Studio","homeRelay":"","relays":[],"paired":"2026-12-13T19:33:25Z"}]"#.utf8)
            .write(to: folder.appendingPathComponent("hosts.json"))
        let before = MirrorPlatform.current
        defer { MirrorPlatform.current = before }
        MirrorPlatform.current.storage = { folder }
        MirrorPlatform.current.identity = { Data(repeating: 7, count: 32) }
        MirrorPlatform.current.vpn = StubVPN()

        let model = MirrorModel()
        #expect(model.hosts.first?.vpnHostID == nil)
        #expect(await model.developerVPNID() == "bb22")
        let hello = MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers, .developerVPN])
        model.heard(hello, vpnHostID: "dd44", from: "aa11")
        for _ in 0..<200 where model.hosts.first?.vpnHostID == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.hosts.first?.vpnHostID == "dd44")
        #expect(model.hosts.first?.hello == hello)
        // Kept for the next launch, and a connection that gives none leaves it.
        #expect(MirrorModel().hosts.first?.vpnHostID == "dd44")
        model.heard(hello, from: "aa11")
        #expect(model.hosts.first?.vpnHostID == "dd44")
    }

    @Test("The Developer VPN's screen says what the Mac runs and what would fix it")
    func vpnSheet() {
        // No released AXe says this of itself today; a later feature will meet it.
        let old = MirrorHello(product: .axe, version: "2.3.0", features: [])
        #expect(host(old).developerVPNNotSetUp
            == "Developer VPN requires AXe 2.4 or later. Studio runs AXe 2.3.0. Update AXe on that Mac, or install AXe for Mac. Mirror works as it is.")
        // New enough, built without the bridge: updating would change nothing.
        let alone = MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers])
        #expect(host(alone).developerVPNNotSetUp
            == "Studio runs AXe 2.4.0. That copy was built without the Wireless Bridge. Install AXe from Homebrew, or AXe for Mac, on it. Mirror works as it is.")
        // The Mac has it and said so on connecting, and still the two did not set it up: this
        // device could not give its own VPN identity. Only then is pairing again the way out.
        let full = MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers, .developerVPN])
        #expect(host(full).developerVPNNotSetUp == "The Developer VPN could not be set up with Studio. Pair again to set it up.")
        #expect(host(full).developerVPNNeedsPairing)
        #expect(!host(alone).developerVPNNeedsPairing)
        #expect(!host(nil).developerVPNNeedsPairing)
    }
}

private final class StubVPN: MirrorVPN {
    func publicDeviceID() async throws -> String { "bb22" }
    func removeProfile(for hostID: String) async throws {}
    func makeWayForUpdate() {}
}
