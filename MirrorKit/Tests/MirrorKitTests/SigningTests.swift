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

    @Test("A Mac is given nothing until it asks and its owner allows it")
    func asksFirst() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            // Connected, with a key here and nobody asking: nothing is sent.
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .off)
            #expect(model.signingRequests["aa11"] == nil)

            // Someone building on the Mac asks. Its owner is shown the question, and still nothing is sent.
            let request = MirrorSigningRequest(id: "r1", note: "Install Notes on your iPhone")
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == request)
            #expect(model.signingStanding(for: "aa11") == .asking)
            #expect(model.signingStanding(for: "aa11").words == "Asking…")
            // The other Mac asked nothing and is asked nothing.
            #expect(model.signingRequests["bb22"] == nil)

            // Allowed: the screen with the connection asks the Mac again, and the answer sends the key.
            let revision = model.signingRevision
            model.answerSigningRequest(true, for: "aa11")
            #expect(model.signingRevision == revision + 1)
            #expect(model.signingRequests["aa11"] == nil)
            #expect(model.signingStanding(for: "aa11") == .settingUp)
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .ready)
            #expect(model.hosts.first { $0.id == "aa11" }?.sentKeyID == key.keyID)
            // Still nothing for the Mac that did not ask.
            #expect(model.heardSigning(MirrorSigningState(), from: "bb22") == nil)
        }
    }

    @Test("Not now tells the Mac once, and the same request is not asked again")
    func notNow() throws {
        try withModel { model in
            try model.addSigningKey(try key())
            let request = MirrorSigningRequest(id: "r1")
            let asking = MirrorSigningState(request: request)
            #expect(model.heardSigning(asking, from: "aa11") == nil)
            model.answerSigningRequest(false, for: "aa11")
            #expect(model.signingRequests["aa11"] == nil)
            #expect(model.heardSigning(asking, from: "aa11") == .decline(MirrorSigningDecline(id: "r1")))
            #expect(model.heardSigning(asking, from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == nil)
            #expect(model.signingStanding(for: "aa11") == .off)
            // Asked again later, by a new request, the owner is asked again.
            let later = MirrorSigningRequest(id: "r2")
            #expect(model.heardSigning(MirrorSigningState(request: later), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == later)
            // A request that is withdrawn takes its question with it.
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == nil)
        }
    }

    @Test("A Mac that need not ask is given the key the moment it asks, and no sooner")
    func withoutAsking() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            model.setSignsUnasked(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r1")), from: "aa11") == .key(key))
            #expect(model.signingRequests["aa11"] == nil)
            let has = MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID)
            #expect(model.heardSigning(has, from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .ready)
            // It loses the key and asks again while still connected: given again, with nothing asked.
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r2")), from: "aa11") == .key(key))
            #expect(model.heardSigning(has, from: "aa11") == nil)
            // And the same on a later connection.
            model.leftSigning("aa11")
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r3")), from: "aa11") == .key(key))
        }
    }

    @Test("Leave to sign is for the key handed over: a Mac that loses it asks again")
    func asksEachTime() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r1")), from: "aa11") == nil)
            model.answerSigningRequest(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            // The Mac loses the key, as a new instance of it has, and someone there asks again
            // while this device is still connected.
            let again = MirrorSigningRequest(id: "r2")
            #expect(model.heardSigning(MirrorSigningState(request: again), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == again)
            #expect(model.signingStanding(for: "aa11") == .asking)
            model.answerSigningRequest(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(request: again), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            // And days later, on another connection.
            model.leftSigning("aa11")
            let later = MirrorSigningRequest(id: "r3")
            #expect(model.heardSigning(MirrorSigningState(request: later), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == later)
        }
    }

    @Test("A Mac paired again is asked about again: a copy of an allowed Mac is given nothing unasked")
    func pairedAgain() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            // Allowed once, and the Mac went away before it said it had the key.
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r1")), from: "aa11") == nil)
            model.answerSigningRequest(true, for: "aa11")
            model.leftSigning("aa11")
            // A cloud Mac started from the same saved machine is that Mac to this device: the
            // same identity, with nothing on it. It is paired with again.
            let copy = model.keep(PairedHost(id: "aa11", name: "Grok agent", homeRelay: "", relays: [], paired: Date()))
            model.heard(Self.signs, from: "aa11")
            #expect(copy.signs == nil)
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .off)
            // It asks, and its owner is asked.
            let request = MirrorSigningRequest(id: "r2")
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == request)
            model.answerSigningRequest(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == .key(key))
        }
    }

    @Test("A Mac paired again that still has the key keeps it, and one that need not ask still need not")
    func pairedAgainWithKey() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            model.setSigns(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == .key(key))
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            model.setSignsUnasked(true, for: "bb22")
            model.leftSigning("aa11")
            // The same Mac, its list of devices cleared: it has the key still.
            model.keep(PairedHost(id: "aa11", name: "Grok agent", homeRelay: "", relays: [], paired: Date()))
            model.heard(Self.signs, from: "aa11")
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .ready)
            // Off takes the key back, as before it was paired again.
            model.setSigns(false, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11")
                    == .removal(MirrorSigningRemoval(keyID: key.keyID)))
            // A Mac that need not ask is given nothing on connecting, and the key when it asks.
            model.keep(PairedHost(id: "bb22", name: "Studio", homeRelay: "", relays: [], paired: Date()))
            model.heard(Self.signs, from: "bb22")
            #expect(model.heardSigning(MirrorSigningState(), from: "bb22") == nil)
            #expect(model.heardSigning(MirrorSigningState(request: MirrorSigningRequest(id: "r3")), from: "bb22") == .key(key))
        }
    }

    @Test("A request finds no key here: its owner is told, and asked once there is one")
    func noKeyYet() throws {
        try withModel { model in
            let request = MirrorSigningRequest(id: "r1")
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == request)
            #expect(model.signingStanding(for: "aa11") == .noKey)
            let key = try key()
            try model.addSigningKey(key)
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == nil)
            #expect(model.signingStanding(for: "aa11") == .asking)
            model.answerSigningRequest(true, for: "aa11")
            #expect(model.heardSigning(MirrorSigningState(request: request), from: "aa11") == .key(key))
            // A Mac that need not ask finds the key gone: its owner is still told, and with a
            // key here again it is given it unasked.
            model.setSignsUnasked(true, for: "aa11")
            model.removeSigningKey()
            let later = MirrorSigningRequest(id: "r2")
            #expect(model.heardSigning(MirrorSigningState(request: later), from: "aa11") == nil)
            #expect(model.signingRequests["aa11"] == later)
            try model.addSigningKey(key)
            #expect(model.heardSigning(MirrorSigningState(request: later), from: "aa11") == .key(key))
            #expect(model.signingRequests["aa11"] == nil)
        }
    }

    @Test("What whoever asked says is one short line, whatever they sent")
    func note() throws {
        #expect(MirrorSigningRequest(note: "  Install\nNotes\ton your iPhone ").note == "Install Notes on your iPhone")
        #expect(MirrorSigningRequest(note: " \n ").note == nil)
        let long = MirrorSigningRequest(note: String(repeating: "word ", count: 80)).note
        #expect(long?.count == MirrorSigningRequest.longestNote)
        let sent = try JSONSerialization.data(withJSONObject: ["id": "r1", "note": "Allow\u{0007} me\nnow"])
        #expect(try JSONDecoder().decode(MirrorSigningRequest.self, from: sent).note == "Allow me now")
    }

    @Test("A Mac given the key before Macs asked for it keeps it")
    func givenBefore() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            // As an earlier build left it: sent, and nothing chosen.
            let folder = MirrorPlatform.current.storage()
            try Data(#"[{"id":"aa11","name":"Grok agent","homeRelay":"","relays":[],"paired":"2026-12-13T19:33:25Z","sentKeyID":"\#(key.keyID)"}]"#.utf8)
                .write(to: folder.appendingPathComponent("hosts.json"))
            let again = MirrorModel()
            again.heard(Self.signs, from: "aa11")
            #expect(again.heardSigning(MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID), from: "aa11") == nil)
            #expect(again.signingStanding(for: "aa11") == .ready)
            #expect(again.signs(again.hosts[0]))
        }
    }

    @Test("A key added on the device reaches a Mac that signs when it connects, with no pairing again")
    func sendsOnConnecting() throws {
        try withModel { model in
            #expect(model.signingStanding(for: "aa11") == .noKey)
            #expect(model.heardSigning(MirrorSigningState(), from: "aa11") == nil)
            model.setSigns(true, for: "aa11")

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
        }
    }

    @Test("A Mac that does not keep the key is not sent it again on that connection, and says why")
    func problem() throws {
        try withModel { model in
            let key = try key()
            try model.addSigningKey(key)
            model.setSigns(true, for: "aa11")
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
            model.setSigns(true, for: "aa11")
            model.setSigns(true, for: "bb22")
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
            model.setSigns(true, for: "aa11")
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

    @Test("A Mac whose AXe has no Signing is told what Signing requires and what it runs")
    func olderMac() throws {
        try withModel { model in
            try model.addSigningKey(try key())
            model.heard(MirrorHello(product: .axe, version: "2.4.0", features: [.buildOffers]), from: "aa11")
            let standing = model.signingStanding(for: "aa11")
            guard case .unavailable(let gap) = standing else { Issue.record("\(standing)"); return }
            #expect(gap.textAndFix == "Signing requires AXe 2.5 or later. Grok agent runs AXe 2.4.0. Update AXe on that Mac.")
            #expect(standing.words == "Requires AXe 2.5 or later")
            // Its own screen has no Signing section; once its AXe has Signing, it does.
            #expect(!model.offersSigning(for: "aa11"))
            model.heard(Self.signs, from: "aa11")
            #expect(model.offersSigning(for: "aa11"))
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
