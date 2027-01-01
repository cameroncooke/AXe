import Foundation
import IrohLib
import Testing
@testable import AXe

// What each side tells the other it is and can do, and what is said when one cannot.
// Peers from before the hello existed are the cases that matter: they send nothing.
@Suite("Mirror hello")
struct MirrorHelloTests {
    private let decoder = JSONDecoder()

    // MARK: Older peers

    @Test("A pairing request from an app that sends no hello still decodes")
    func oldRequest() throws {
        let old = #"{"v":1,"requestId":"r","code":"ABCD-EFGH","name":"iPhone"}"#
        let request = try decoder.decode(MirrorPairRequest.self, from: Data(old.utf8))
        #expect(request.hello == nil)
        #expect(request.name == "iPhone")
    }

    @Test("A pairing reply from an axe that sends no hello still decodes")
    func oldReply() throws {
        let old = #"{"v":1,"requestId":"r","hostId":"h","name":"Mac","homeRelay":"","relays":[],"mode":"paired"}"#
        let reply = try decoder.decode(MirrorPairReply.self, from: Data(old.utf8))
        #expect(reply.hello == nil)
    }

    @Test("A list of paired devices written before the hello still reads, and keeps what was there")
    func oldViewersFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hello-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewers = MirrorViewers(url: folder.appendingPathComponent("viewers.json"))
        try viewers.add(id: "aa11", name: "iPhone", vpnDeviceID: "bb22")
        #expect(try viewers.all().first?.hello == nil)

        let hello = MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers, .developerVPN])
        viewers.heard(hello, from: "aa11")
        let after = try #require(try viewers.all().first)
        #expect(after.hello == hello)
        #expect(after.vpnDeviceID == "bb22")
        #expect(after.name == "iPhone")
    }

    @Test("A device paired before its app had the Developer VPN gives the VPN's identity when it connects, with no pairing again")
    func vpnIdentityOnConnect() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hello-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewers = MirrorViewers(url: folder.appendingPathComponent("viewers.json"))
        try viewers.add(id: "aa11", name: "iPhone")
        let hello = MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers, .developerVPN])
        viewers.heard(hello, vpnDeviceID: "bb22", from: "aa11")
        var after = try #require(try viewers.all().first)
        #expect(after.vpnDeviceID == "bb22")
        #expect(after.hello == hello)
        #expect(after.name == "iPhone")

        // A connection that gives none leaves the one that is there.
        viewers.heard(hello, from: "aa11")
        viewers.heard(nil, from: "aa11")
        after = try #require(try viewers.all().first)
        #expect(after.vpnDeviceID == "bb22")
        #expect(after.hello == hello)
        // A stranger's is not kept.
        viewers.heard(nil, vpnDeviceID: "cc33", from: "zz99")
        #expect(try viewers.all().count == 1)
    }

    @Test("What a Mac sends on connecting reads as a hello to an app that looks no further, and carries the VPN's identity only when given")
    func greeting() throws {
        let hello = MirrorHello.host(developerVPN: true)
        let with = try JSONEncoder().encode(MirrorGreeting(hello, vpnHostID: "dd44"))
        #expect(try JSONDecoder().decode(MirrorHello.self, from: with) == hello)
        #expect(try JSONDecoder().decode(MirrorGreeting.self, from: with).vpnHostID == "dd44")
        let without = try JSONEncoder().encode(MirrorGreeting(hello))
        #expect(!String(decoding: without, as: UTF8.self).contains("vpnHostID"))
        // What 2.4 sent before this: a bare hello.
        #expect(try JSONDecoder().decode(MirrorGreeting.self, from: JSONEncoder().encode(hello)).vpnHostID == nil)
    }

    @Test("An app says which model it runs on; a hello from before that reads as before")
    func deviceModel() throws {
        let hello = MirrorHello(product: .mirror, version: "1.3", features: [.developerVPN], device: "iPhone19,4")
        #expect(try JSONDecoder().decode(MirrorHello.self, from: JSONEncoder().encode(hello)).device == "iPhone19,4")
        let before = Data(#"{"product":"AXe Mirror","version":"1.3","features":["developerVPN"]}"#.utf8)
        #expect(try JSONDecoder().decode(MirrorHello.self, from: before).device == nil)
        // A Mac says none, and what it sends has no word of it.
        #expect(!String(decoding: try JSONEncoder().encode(MirrorHello.host(developerVPN: true)), as: UTF8.self).contains(#""device":"#))
        #expect(RemoteServices.Entry("ready").isRunning && RemoteServices.Entry("starting").isRunning)
        #expect(!RemoteServices.Entry("stopped").isRunning && !RemoteServices.Entry("failed").isRunning)
        // What an app from before the steps were said reads: whether it runs, and no more.
        let said = try JSONEncoder().encode(MirrorBridgeState(running: true, state: "waiting", step: "leaveNetwork"))
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: said).step == "leaveNetwork")
        // A bridge that runs for another device says which, and a host from before it did says nothing.
        let other = try JSONEncoder().encode(MirrorBridgeState(running: true, other: "iPad"))
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: other) == MirrorBridgeState(running: true, other: "iPad"))
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: Data(#"{"running":true}"#.utf8)).other == nil)
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: Data(#"{"running":false}"#.utf8)) == MirrorBridgeState(running: false))
    }

    @Test("A Developer VPN identity must be an endpoint ID, and not the one Mirror connects with")
    func vpnIdentity() throws {
        let mirror = try SecretKey.fromBytes(bytes: Data(repeating: 1, count: 32)).public().description
        let vpn = try SecretKey.fromBytes(bytes: Data(repeating: 2, count: 32)).public().description
        #expect(MirrorVPNIdentity.isValid(vpn, besides: mirror))
        #expect(!MirrorVPNIdentity.isValid(mirror, besides: mirror))
        #expect(!MirrorVPNIdentity.isValid("bb22", besides: mirror))
        #expect(!MirrorVPNIdentity.isValid("", besides: mirror))
    }

    @Test("A device that is not paired is not added by what it says")
    func strangerIsNotAdded() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hello-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewers = MirrorViewers(url: folder.appendingPathComponent("viewers.json"))
        viewers.heard(MirrorHello(product: .mirror, version: "1.3", features: []), from: "zz99")
        #expect(try viewers.all().isEmpty)
    }

    // MARK: Newer peers

    @Test("A feature this version has never heard of is kept, and changes nothing else")
    func unknownFeature() throws {
        let future = #"{"product":"AXe Mirror","version":"2.0","features":["developerVPN","teleport"],"extra":1}"#
        let hello = try decoder.decode(MirrorHello.self, from: Data(future.utf8))
        #expect(hello.has(.developerVPN))
        #expect(!hello.has(.buildOffers))
        #expect(hello.features.contains("teleport"))
    }

    @Test("A product this version has never heard of is named as it names itself")
    func unknownProduct() throws {
        let hello = try decoder.decode(MirrorHello.self, from: Data(#"{"product":"AXe for Vision","version":"1.0","features":[]}"#.utf8))
        #expect(hello.title == "AXe for Vision 1.0")
        let gap = try #require(MirrorGap.find(.developerVPN, in: hello, of: "Headset", expected: .mirror))
        #expect(gap.text == "Headset runs AXe for Vision 1.0, which has no Developer VPN.")
    }

    // MARK: Versions

    @Test("Versions compare by their numbers, whatever follows them", arguments: [
        ("2.4.0", "2.4", true), ("v2.4.0", "2.4", true), ("2.4.0-beta.1", "2.4", true), ("2.3.0-5-g003d0becb-dirty", "2.4", false),
        ("2.10", "2.4", true), ("1.2", "1.3", false), ("1.3", "1.3", true), ("3", "2.4", true), ("", "1.0", false),
    ])
    func versions(have: String, need: String, enough: Bool) {
        #expect(MirrorHello.version(have, isAtLeast: need) == enough)
    }

    @Test("axe gives its own version without the v")
    func hostHello() {
        let hello = MirrorHello.host(developerVPN: false)
        #expect(hello.product == "axe")
        #expect(!hello.version.hasPrefix("v"))
        #expect(hello.has(.buildOffers))
        #expect(!hello.has(.developerVPN))
        #expect(MirrorHello.host(developerVPN: true).has(.developerVPN))
        // With the bridge a Mac finds a device from the record it sends over the VPN. It offers
        // a first-time pairing with Xcode only when it has the helper for it, and never without
        // the bridge.
        #expect(MirrorHello.host(developerVPN: true).has(.deviceDiscovery))
        #expect(!MirrorHello.host(developerVPN: true).has(.pairingRelay))
        #expect(MirrorHello.host(developerVPN: true, firstPairing: true).has(.pairingRelay))
        #expect(!MirrorHello.host(developerVPN: false, firstPairing: true).has(.pairingRelay))
        #expect(!MirrorHello.host(developerVPN: false, firstPairing: true).has(.deviceDiscovery))
    }

    @Test("The code of a pairing under way goes to the device being paired, and an app from before it reads the rest")
    func bridgeStatePairingCode() throws {
        let said = try JSONEncoder().encode(MirrorBridgeState(running: true, state: "waiting", step: "pairXcode", pairingCode: "012345"))
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: said).pairingCode == "012345")
        let plain = try JSONEncoder().encode(MirrorBridgeState(running: true, state: "ready"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("pairingCode"))
        let before = Data(#"{"running":true,"state":"waiting","step":"xcode"}"#.utf8)
        #expect(try JSONDecoder().decode(MirrorBridgeState.self, from: before).pairingCode == nil)
    }

    // MARK: What is said

    @Test("A peer that says nothing is older than any version with the feature")
    func silentPeer() throws {
        let mac = try #require(MirrorGap.find(.developerVPN, in: nil, of: "Studio", expected: .axe))
        #expect(mac.text == "Developer VPN requires AXe 2.4 or later. Studio runs an older version.")
        #expect(mac.short == "Requires AXe 2.4 or later")
        #expect(mac.textAndFix == "Developer VPN requires AXe 2.4 or later. Studio runs an older version. Update AXe on that Mac.")
        #expect(mac.needsUpdate)
        let phone = try #require(MirrorGap.find(.developerVPN, in: nil, of: "iPhone", expected: .mirror))
        #expect(phone.text == "Developer VPN requires AXe Mirror 1.3 or later. iPhone runs an older version.")
        #expect(phone.fix == "Update AXe Mirror on that device.")
        // One that says what it runs is named by it.
        let old = MirrorHello(product: .axe, version: "2.3.1-beta.2", features: [])
        #expect(MirrorGap.find(.developerVPN, in: old, of: "Studio", expected: .axe)?.text == "Developer VPN requires AXe 2.4 or later. Studio runs AXe 2.3.1-beta.2.")
    }

    @Test("Every too-old side is told the same way: what the feature requires, what it runs, what to do", arguments: MirrorFeature.allCases)
    func oneWording(feature: MirrorFeature) {
        let said: [MirrorHello?] = [nil, MirrorHello(product: .axe, version: "2.0.0", features: []), MirrorHello(product: .mirror, version: "1.0", features: [])]
        for hello in said {
            for expected in [MirrorProduct.axe, .mirror] {
                let product = hello.flatMap { MirrorProduct(rawValue: $0.product) } ?? expected
                guard let since = feature.since(product), let gap = MirrorGap.find(feature, in: hello, of: "Studio", expected: expected) else { continue }
                #expect(gap.text.hasPrefix("\(feature.title) requires \(product.title) \(since) or later. Studio runs "), "\(gap.text)")
                #expect(gap.short == "Requires \(product.title) \(since) or later")
                #expect(gap.needsUpdate && gap.fix?.hasPrefix("Update \(product.title) on that ") == true)
            }
        }
    }

    @Test("A peer that has the feature leaves nothing to say")
    func noGap() {
        let hello = MirrorHello(product: .axe, version: "2.4.0", features: [.developerVPN, .buildOffers])
        #expect(MirrorGap.find(.developerVPN, in: hello, of: "Studio", expected: .axe) == nil)
    }

    @Test("An axe new enough and without the bridge is not told to update")
    func axeWithoutBridge() throws {
        let hello = MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers])
        let gap = try #require(MirrorGap.find(.developerVPN, in: hello, of: "Studio", expected: .axe))
        #expect(gap.text == "Studio runs AXe 2.4.0. That copy was built without the Wireless Bridge.")
        #expect(!gap.needsUpdate)
    }

    @Test("A build from source between releases is not told to update to the release it is ahead of")
    func developmentBuild() throws {
        let hello = MirrorHello(product: .axe, version: "v2.3.0-5-g003d0becb-dirty", features: [.buildOffers])
        let gap = try #require(MirrorGap.find(.developerVPN, in: hello, of: "Studio", expected: .axe))
        #expect(gap.text == "Studio runs AXe 2.3.0-5-g003d0becb-dirty. That copy was built without the Wireless Bridge.")
        #expect(!gap.needsUpdate)
        // A prerelease is a release with a number of its own, and is compared by it.
        let beta = MirrorHello(product: .axe, version: "2.3.1-beta.2", features: [])
        #expect(MirrorGap.find(.developerVPN, in: beta, of: "Studio", expected: .axe)?.needsUpdate == true)
    }

    @Test("A Mac paired as a device is said never to have the Developer VPN")
    func macViewer() throws {
        let hello = MirrorHello(product: .mac, version: "1.0", features: [])
        let gap = try #require(MirrorGap.find(.developerVPN, in: hello, of: "MacBook", expected: .mirror))
        #expect(gap.text == "MacBook runs AXe for Mac 1.0. That copy does not include Developer VPN.")
        #expect(!gap.needsUpdate)
    }

    // MARK: The bridge's check-list

    @Test("The bridge says which AXe Mirror an iPhone runs, and to update it")
    func bridgeNamesVersions() {
        let silent = RemoteBridge.Phone(id: "aa11", name: "iPhone", bridgeID: nil)
        #expect(RemoteBridge.noDeveloperVPN(silent)
            == "iPhone has not connected to this Mac from an AXe Mirror that has the Developer VPN. Update AXe Mirror on it if there is an update, then connect to this Mac in it once.")
        let noVPN = RemoteBridge.Phone(id: "aa11", name: "iPhone", bridgeID: nil,
                                       hello: MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers]))
        #expect(RemoteBridge.noDeveloperVPN(noVPN) == "iPhone runs AXe Mirror 1.3. That copy does not include Developer VPN.")
        // Updated since it paired: it has the VPN now, and only its pairing is from before.
        let updated = RemoteBridge.Phone(id: "aa11", name: "iPhone", bridgeID: nil,
                                         hello: MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers, .developerVPN]))
        #expect(RemoteBridge.noDeveloperVPN(updated) == "iPhone has not set up its Developer VPN with this Mac. Connect to this Mac in AXe Mirror on it once.")
    }
}
