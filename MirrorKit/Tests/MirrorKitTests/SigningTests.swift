import CryptoKit
import Foundation
import MirrorCore
import MirrorProtocol
import Testing

// The owner's signing key, kept on this device and handed to the Macs it is paired with. Every
// key here is made for the test and is no one's.
@Suite("Signing: a key kept on the device for its Macs")
@MainActor
struct SigningTests {
    private static let issuer = "57246542-96fe-1a63-e053-0824d011072a"
    private static let signs = MirrorHello(product: .axe, version: "2.5.0", features: [.buildOffers, .signing])

    private func key(_ id: String = "2X9R4HXF34") throws -> MirrorSigningKey {
        try MirrorSigningKey(keyID: id, issuerID: Self.issuer, privateKey: P256.Signing.PrivateKey().pemRepresentation)
    }

    /// A model with two paired Macs and somewhere to keep a key, for as long as `work` runs.
    private func withModel(_ work: (MirrorModel) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("signing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"[{"id":"aa11","name":"Grok agent","homeRelay":"","relays":[],"paired":"2026-12-13T19:33:25Z"},{"id":"bb22","name":"Studio","homeRelay":"","relays":[],"paired":"2026-12-13T19:33:25Z"}]"#.utf8)
            .write(to: folder.appendingPathComponent("hosts.json"))
        let before = MirrorPlatform.current
        defer { MirrorPlatform.current = before }
        MirrorPlatform.current.storage = { folder }
        MirrorPlatform.current.identity = { Data(repeating: 7, count: 32) }
        MirrorPlatform.current.signingKeys = MemorySigningKeyBox()
        let model = MirrorModel()
        model.heard(Self.signs, from: "aa11")
        model.heard(Self.signs, from: "bb22")
        try work(model)
    }

    @Test("A key is checked wherever it comes from, the other side included")
    func checked() throws {
        let good = try key()
        let sent = try JSONEncoder().encode(good)
        #expect(try JSONDecoder().decode(MirrorSigningKey.self, from: sent) == good)
        let forged = try JSONSerialization.data(withJSONObject: ["keyID": "2X9R4HXF34", "issuerID": Self.issuer, "privateKey": "not a key"])
        #expect(throws: MirrorSigningProblem.self) { try JSONDecoder().decode(MirrorSigningKey.self, from: forged) }
        #expect(throws: MirrorSigningProblem.self) { try MirrorSigningKey(keyID: "../etc", issuerID: Self.issuer, privateKey: good.privateKey) }
        #expect(MirrorSigningKey.keyID(fromFileNamed: "AuthKey_2X9R4HXF34.p8") == "2X9R4HXF34")
        #expect(MirrorSigningKey.keyID(fromFileNamed: "notes.txt") == nil)
        #expect(MirrorSigningKey.short("2X9R4HXF34") == "2X9R••••34")
    }

    @Test("What a Mac is sent follows from what it has and what it should have")
    func steps() {
        let none = MirrorSigningState(), mine = MirrorSigningState(keyID: "MINE123456"), other = MirrorSigningState(keyID: "OTHER12345")
        // A key kept and wanted: sent unless the Mac has it, replacing one it was given another way.
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: true, sent: nil, mac: none) == .send)
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: true, sent: nil, mac: other) == .send)
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: true, sent: "MINE123456", mac: mine) == .none)
        // Not sent twice to a Mac that did not keep it.
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: true, sent: nil, mac: none, tried: true) == .none)
        // Switched off, or no longer kept here: what this device sent is taken back, and nothing else is.
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: false, sent: "MINE123456", mac: mine) == .takeBack("MINE123456"))
        #expect(MirrorSigningStep.decide(kept: nil, wanted: true, sent: "MINE123456", mac: mine) == .takeBack("MINE123456"))
        #expect(MirrorSigningStep.decide(kept: nil, wanted: true, sent: "MINE123456", mac: other) == .none)
        #expect(MirrorSigningStep.decide(kept: nil, wanted: true, sent: nil, mac: other) == .none)
        #expect(MirrorSigningStep.decide(kept: "MINE123456", wanted: false, sent: nil, mac: other) == .none)
    }

    @Test("An app says it has Signing only where it keeps a key")
    func hello() {
        var phone = MirrorPlatform()
        #expect(!phone.hello.has(.signing))
        phone.signingKeys = MemorySigningKeyBox()
        #expect(phone.hello.has(.signing))
    }

    @Test("A key added on the device reaches each Mac when it connects, with no pairing again")
    func sendsOnConnecting() throws {
        try withModel { model in
            #expect(model.signingStanding(for: "aa11") == .noKey)
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)

            let revision = model.signingRevision
            let key = try key()
            try model.addSigningKey(key)
            // The screen that has the Mac's connection asks the Mac again when this moves.
            #expect(model.signingRevision == revision + 1)
            #expect(model.signingStanding(for: "aa11") == .settingUp)
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .ready)
            #expect(model.hosts.first { $0.id == "aa11" }?.sentKeyID == key.keyID)
            // The other Mac was paired before the key was added: it is sent it too, when it connects.
            #expect(model.heardSigning(MirrorSigningState(), from: "bb22") == .key(key))
        }
    }

    @Test("A Mac that does not keep the key is not sent it again on that connection, and says why")
    func problem() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(problem: "The key could not be saved on the Mac."), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .failed("The key could not be saved on the Mac."))
            #expect(model.signingStanding(for: "aa11").words == "Needs attention")
            // Connected again, it is tried again.
            model.leftSigning("aa11")
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
        }
    }

    @Test("A Mac's switch is about that Mac alone, and off takes back what this device sent")
    func switchOff() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            let has = MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID)
            #expect(model.heardSigning(has, from: "aa11") == nil)
            #expect(model.heardSigning(has, from: "bb22") == nil)

            model.setSigns(false, for: "aa11")
            #expect(model.signingStanding(for: "aa11") == .off)
            #expect(model.signingStanding(for: "bb22") == .ready)
            #expect(model.heardSigning(has, from: "aa11") == .removal(MirrorSigningRemoval(keyID: key.keyID)))
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            #expect(model.hosts.first { $0.id == "aa11" }?.sentKeyID == nil)
            #expect(model.heardSigning(has, from: "bb22") == nil)

            model.setSigns(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
        }
    }

    @Test("Removing the key takes it back from each Mac it was sent to, and leaves a Mac's own key alone")
    func remove() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            let has = MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID)
            #expect(model.heardSigning(has, from: "aa11") == nil)
            model.leftSigning("aa11")

            model.removeSigningKey()
            #expect(model.signingKey == nil)
            #expect(MirrorPlatform.current.signingKeys?.load() == nil)
            // Days later, on connecting: the Mac still has what it was sent.
            #expect(model.heardSigning(has, from: "aa11") == .removal(MirrorSigningRemoval(keyID: key.keyID)))
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            // A Mac given a key another way keeps it, and its row says so.
            let own = MirrorSigningState(keyID: "OTHER12345", issuerID: Self.issuer)
            #expect(model.heardSigning(own, from: "bb22") == nil)
            #expect(model.signingStanding(for: "bb22") == .macHasOwn("OTHER12345"))
        }
    }

    @Test("A Mac whose AXe has no Signing is said to be older, in words with no version it would need")
    func olderMac() throws {
        try withModel { model in
            try model.addSigningKey(try key())
            model.heard(MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers]), from: "aa11")
            let standing = model.signingStanding(for: "aa11")
            #expect(standing == .unavailable("Grok agent runs AXe 2.4.0, which has no Signing.", needsUpdate: true))
            #expect(standing.words == "Older AXe. Update it there.")
        }
    }

    @Test("The key is kept between runs, and nothing but its IDs is read to show it")
    func keptBetweenRuns() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            let again = MirrorModel()
            #expect(again.signingKey?.keyID == key.keyID)
            #expect(again.signingKey?.issuerID == Self.issuer)
        }
    }
}
