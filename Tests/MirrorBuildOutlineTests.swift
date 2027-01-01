#if AXE_MIRROR
import Foundation
import Testing
@testable import AXe

/// An app's builds as a Mac window lays them out, and a build passed on from a Mac to the devices
/// that can install it.
@Suite("Mirror: builds in a Mac window")
struct MirrorBuildOutlineTests {
    private func build(_ id: String, _ group: String? = nil, published: Double? = nil, page: String? = nil) -> MirrorBuild {
        MirrorBuild(id: id, name: "Example", bundleID: "com.example.app", version: "1.0", build: id, published: published ?? Double(id), group: group, page: page)
    }

    @Test("The group with the newest build starts open, and builds in one group or none have no group to open")
    func opensFirst() {
        let groups = MirrorBuildGroup.groups(of: [build("9", "Downloads"), build("8", "Release"), build("7"), build("6", "Downloads")], order: .name)
        // Whatever order the groups are listed in, the newest build decides.
        #expect(groups.map(\.name) == ["Downloads", "Release", nil])
        #expect(MirrorBuildOutline.opensFirst(groups) == "group.Downloads")
        #expect(MirrorBuildOutline.opensFirst(MirrorBuildGroup.groups(of: [build("3", "Release"), build("5")])) == "none")
        #expect(MirrorBuildOutline.opensFirst(MirrorBuildGroup.groups(of: [build("2"), build("1")])) == nil)
        #expect(MirrorBuildOutline.opensFirst([]) == nil)
    }

    @Test("A group lists its eight newest builds, and the rest wait behind one row")
    func rows() {
        func group(_ count: Int) -> MirrorBuildGroup {
            MirrorBuildGroup(name: "Release", description: nil, builds: (1...count).reversed().map { build(String($0), "Release") })
        }
        let long = MirrorBuildOutline.rows(of: group(11), whole: false)
        #expect(long.listed.map(\.id) == ["11", "10", "9", "8", "7", "6", "5", "4"] && long.waiting == 3)
        // A row that hid one build would be no shorter than the build.
        let nine = MirrorBuildOutline.rows(of: group(9), whole: false)
        #expect(nine.listed.count == 9 && nine.waiting == 0)
        let whole = MirrorBuildOutline.rows(of: group(11), whole: true)
        #expect(whole.listed.count == 11 && whole.waiting == 0)
        // The build picked stays in the list when it is an older one.
        let picked = MirrorBuildOutline.rows(of: group(11), whole: false, picked: "2")
        #expect(picked.listed.map(\.id).last == "2" && picked.listed.count == 9 && picked.waiting == 2)
    }

    @Test("An app's builds are counted with their groups, and a build says how long it can still be installed")
    func counts() {
        #expect(MirrorBuildOutline.count(of: [build("3", "A"), build("2", "B"), build("1")]) == "3 builds in 3 groups")
        #expect(MirrorBuildOutline.count(of: [build("2", "A"), build("1", "A")]) == "2 builds")
        #expect(MirrorBuildOutline.count(of: [build("1")]) == "1 build")
        let day = 86_400.0
        #expect(MirrorBuildOutline.timeLeft(expires: 89.2 * day, now: 0) == "90 days")
        #expect(MirrorBuildOutline.timeLeft(expires: 0.4 * day, now: 0) == "1 day")
        #expect(MirrorBuildOutline.timeLeft(expires: 5, now: 10) == "Expired")
        #expect(MirrorBuildOutline.timeLeft(expires: nil, now: 10) == "")
    }

    @Test("A device whose app is from before builds could be sent to it is not told, and the sender hears why")
    func passedOnToAnOlderApp() {
        let new = MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers])
        let old = MirrorHello(product: .mirror, version: "1.3", features: [])
        #expect(MirrorOfferAnswer.of(new, name: "Duo") == .told("Duo"))
        #expect(MirrorOfferAnswer.of(nil, name: "iPad") == .cannot("Send to iPhone requires AXe Mirror 1.3 or later. iPad runs an older version."))
        #expect(MirrorOfferAnswer.of(old, name: "iPad") == .cannot("iPad runs AXe Mirror 1.3. That copy does not include Send to iPhone."))

        // Only an older app is connected: that is the reason, and not that nothing is there.
        let onlyOld = MirrorBuildOfferResult(id: "a", answers: [.of(nil, name: "iPad")])
        #expect(onlyOld.devices.isEmpty)
        #expect(onlyOld.summary(build: "Example", mac: "Studio")
                == "Send to iPhone requires AXe Mirror 1.3 or later. iPad runs an older version. Update the app there and send again.")
        // One that can be told was: it is named, and the older one is no problem.
        let both = MirrorBuildOfferResult(id: "a", answers: [.of(nil, name: "iPad"), .of(new, name: "Duo")])
        #expect(both.summary(build: "Example", mac: "Studio") == "Example is offered on Duo.")
        #expect(MirrorBuildOfferResult(id: "a", answers: []).summary(build: "Example", mac: "Studio")
                == "No iPhone or iPad has AXe Mirror open on Studio right now. Open it there and send again.")
    }

    @Test("Passing a build on says which devices were offered it, or that none is connected")
    func passedOn() throws {
        #expect(MirrorBuildOfferResult(id: "a", devices: []).summary(build: "Example 1.0 (7)", mac: "Studio")
                == "No iPhone or iPad has AXe Mirror open on Studio right now. Open it there and send again.")
        #expect(MirrorBuildOfferResult(id: "a", devices: ["Duo"]).summary(build: "Example 1.0 (7)", mac: "Studio") == "Example 1.0 (7) is offered on Duo.")
        #expect(MirrorBuildOfferResult(id: "a", devices: ["Duo", "iPad", "Mini"]).summary(build: "Example", mac: "Studio") == "Example is offered on Duo, iPad and Mini.")
        #expect(MirrorBuildOfferResult(id: "a", devices: [], problem: "This Mac no longer has that build.").summary(build: "Example", mac: "Studio")
                == "This Mac no longer has that build.")
        let sent = try JSONEncoder().encode(MirrorBuildOffer(id: "a", from: "Desk Mac"))
        #expect(try JSONDecoder().decode(MirrorBuildOffer.self, from: sent) == MirrorBuildOffer(id: "a", from: "Desk Mac"))
        // The three messages are new numbers: an older host or viewer passes them over.
        #expect(Set([MirrorMessage.offerBuild, MirrorMessage.buildOffered, MirrorMessage.offerResult]) == [56, 57, 58])
    }

    @Test("A build carries its web page's address only while a host serves the store's pages over HTTPS")
    func page() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("axe-outline-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("com.example.app/76b42eb3")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fields: [String: Any] = ["build_id": "76b42eb3", "bundle_id": "com.example.app", "name": "Example", "version": "1.2", "build_number": "7",
                                     "expires_at": "2099-01-01T00:00:00Z", "published_at": "2026-11-21T13:56:52Z"]
        try JSONSerialization.data(withJSONObject: fields).write(to: folder.appendingPathComponent("metadata.json"))
        try Data("ipa".utf8).write(to: folder.appendingPathComponent("app.ipa"))
        let store = MirrorBuildStore(root: root), catalogue = MirrorBuildCatalogue(folder: root)
        #expect(catalogue.read().map(\.page) == [nil])
        // This Mac alone can open a page at its own address: that is no use to a phone's camera.
        try MirrorBuildPages.write(.init(origin: nil, port: 8443, pid: getpid()), in: store)
        #expect(catalogue.read().map(\.page) == [nil])
        try MirrorBuildPages.write(.init(origin: "https://studio.example.net/axe", port: 8443, pid: getpid()), in: store)
        #expect(catalogue.read().map(\.page) == ["https://studio.example.net/axe/apps/com.example.app/76b42eb3/"])
        // A viewer from before the address was sent reads the build without it, and an old host sends none.
        let build = try #require(catalogue.read().first)
        let sent = try JSONEncoder().encode(build)
        #expect(try JSONDecoder().decode(MirrorBuild.self, from: sent).page == build.page)
        var old = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        old["page"] = nil
        #expect(try JSONDecoder().decode(MirrorBuild.self, from: JSONSerialization.data(withJSONObject: old)).page == nil)
    }
}
#endif
