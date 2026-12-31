import ArgumentParser
import CryptoKit
import Foundation
import Testing
@testable import AXe

/// `axe signing`: an App Store Connect key kept for its owner and handed to a cloud agent's Mac
/// as a payload. Every key here is made for the test and is no one's.
@Suite("Signing: a key for a cloud agent")
struct SigningTests {
    private static let issuer = "57246542-96fe-1a63-e053-0824d011072a"

    /// A folder for one test, removed when the test's work is done.
    private func withFolder<T>(_ work: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "axe-signing-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try work(folder)
    }

    private func key(_ id: String = "2X9R4HXF34") throws -> SigningKey {
        try SigningKey(keyID: id, issuerID: Self.issuer, privateKey: P256.Signing.PrivateKey().pemRepresentation)
    }

    private func run(_ tool: String, _ arguments: [String], in folder: URL, environment: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(tool) \(arguments.joined(separator: " "))")
        return String(decoding: printed, as: UTF8.self)
    }

    @Test("A downloaded key is read with its ID from the file's name, and anything else is refused in words")
    func readsDownloadedKey() throws {
        try withFolder { folder in
            let pem = P256.Signing.PrivateKey().pemRepresentation
            let named = folder.appending(path: "AuthKey_2X9R4HXF34.p8")
            try pem.write(to: named, atomically: true, encoding: .utf8)
            let read = try SigningKey(file: named, keyID: nil, issuerID: Self.issuer.uppercased() + " ")
            #expect(read.keyID == "2X9R4HXF34" && read.issuerID == Self.issuer && read.fileName == "AuthKey_2X9R4HXF34.p8")

            // Renamed: the ID has to be given, and is used when it is.
            let renamed = folder.appending(path: "key.p8")
            try pem.write(to: renamed, atomically: true, encoding: .utf8)
            #expect(throws: SigningProblem.self) { try SigningKey(file: renamed, keyID: nil, issuerID: Self.issuer) }
            #expect(try SigningKey(file: renamed, keyID: "ABC123DEFG", issuerID: Self.issuer).keyID == "ABC123DEFG")

            let other = folder.appending(path: "AuthKey_ABC123DEFG.p8")
            try "not a key".write(to: other, atomically: true, encoding: .utf8)
            #expect(throws: SigningProblem.self) { try SigningKey(file: other, keyID: nil, issuerID: Self.issuer) }
            #expect(throws: SigningProblem.self) { try SigningKey(file: named, keyID: nil, issuerID: "not an issuer") }
            // An ID is never something that could leave the folder it names a file in.
            #expect(throws: SigningProblem.self) { try SigningKey(file: named, keyID: "../../x", issuerID: Self.issuer) }
            #expect(throws: SigningProblem.self) { try SigningKey(file: folder.appending(path: "missing.p8"), keyID: nil, issuerID: Self.issuer) }
        }
    }

    @Test("A kept key is listed without its private part, read back whole, and gone once removed")
    func keepsKey() throws {
        try withFolder { folder in
            let store = FileSigningKeys(folder: folder.appending(path: "kept"))
            #expect(try store.summary() == nil)
            #expect(try store.load() == nil)
            #expect(try store.remove() == false)
            let first = try key("AAAA111111"), second = try key("BBBB222222")
            try store.save(first)
            try store.save(second)
            // One key is kept: the second replaced the first.
            #expect(try store.summary()?.keyID == "BBBB222222")
            #expect(try store.load() == second)
            let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "kept/key.json").path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
            #expect(try store.remove())
            #expect(try store.summary() == nil)
        }
    }

    @Test("A payload carries the key to another Mac, where the flags point xcodebuild at it")
    func payloadRoundTrip() throws {
        try withFolder { folder in
            let made = try key()
            let zip = try SigningPayload.write(made, to: folder.appending(path: SigningPayload.fileName))
            let mode = try FileManager.default.attributesOfItem(atPath: zip.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)

            // What an agent sees when it unzips it.
            let listing = try run("/usr/bin/unzip", ["-Z1", zip.path], in: folder).split(separator: "\n").map(String.init).sorted()
            #expect(listing == ["axe-signing/", "axe-signing/AuthKey_2X9R4HXF34.p8", "axe-signing/INSTRUCTIONS.md", "axe-signing/key.json", "axe-signing/setup.sh"])

            let read = try SigningPayload.read(zip)
            #expect(read == made)

            let place = SigningImport(folder: folder.appending(path: "agent/signing"))
            #expect(place.current() == nil)
            try place.save(read)
            let current = try #require(place.current())
            #expect(current.summary.keyID == made.keyID && current.summary.issuerID == made.issuerID)
            #expect(try String(contentsOf: current.file, encoding: .utf8) == made.privateKey)
            let flags = SigningImport.xcodebuildFlags(keyID: current.summary.keyID, issuerID: current.summary.issuerID, keyPath: current.file.path)
            #expect(flags == ["-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "-authenticationKeyPath", current.file.path,
                              "-authenticationKeyID", "2X9R4HXF34", "-authenticationKeyIssuerID", Self.issuer, "CODE_SIGN_STYLE=Automatic"])
            #expect(try place.remove())
            #expect(place.current() == nil)
        }
    }

    @Test("The payload as one line carries the key through a saved environment's secret")
    func secretRoundTrip() throws {
        let made = try key()
        let line = try SigningPayload.secret(for: made)
        #expect(!line.contains(where: \.isWhitespace) && Data(base64Encoded: line) != nil)
        #expect(try SigningPayload.read(secret: line) == made)
        // A dashboard that wraps the line or ends it with a newline changes nothing.
        let wrapped = String(line.prefix(64)) + "\n" + String(line.dropFirst(64)) + "\n"
        #expect(try SigningCommand.Import.key(in: [SigningPayload.secretName: wrapped]) == made)

        func problem(_ environment: [String: String]) -> String {
            do { _ = try SigningCommand.Import.key(in: environment); return "" } catch { return error.localizedDescription }
        }
        #expect(problem([:]).hasPrefix("Give the payload's zip, or set AXE_SIGNING_PAYLOAD"))
        #expect(problem([SigningPayload.secretName: "  "]).hasPrefix("Give the payload's zip"))
        #expect(problem([SigningPayload.secretName: "not base64 at all!"]).hasPrefix("AXE_SIGNING_PAYLOAD is not a signing payload"))
        #expect(problem([SigningPayload.secretName: Data("{}".utf8).base64EncodedString()]).hasPrefix("AXE_SIGNING_PAYLOAD is not a signing payload"))
        let newer = Data(#"{"schema":9,"kind":"appStoreConnectKey","token":"x"}"#.utf8).base64EncodedString()
        #expect(problem([SigningPayload.secretName: newer]) == "AXE_SIGNING_PAYLOAD was made by a newer AXe than the axe on this Mac. Update axe here and import it again.")
        let other = Data(#"{"schema":1,"kind":"somethingElse"}"#.utf8).base64EncodedString()
        #expect(problem([SigningPayload.secretName: other]).contains("newer AXe"))
        // A key that is not one is refused in the same words as a file's.
        let bad = Data(#"{"schema":1,"kind":"appStoreConnectKey","keyID":"2X9R4HXF34","issuerID":"\#(Self.issuer)","made":"2026-12-28T10:00:00Z","privateKey":"nope"}"#.utf8).base64EncodedString()
        #expect(!problem([SigningPayload.secretName: bad]).isEmpty)
    }

    @Test("On a Mac without axe, the payload's own script puts the key where its instructions say")
    func payloadWithoutAxe() throws {
        try withFolder { folder in
            let made = try key()
            let zip = try SigningPayload.write(made, to: folder.appending(path: "out.zip"))
            _ = try run("/usr/bin/unzip", ["-q", zip.path], in: folder)
            let home = folder.appending(path: "home")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let said = try run("/bin/sh", ["axe-signing/setup.sh"], in: folder, environment: ["HOME": home.path])
            #expect(said == "KEY-IN-PLACE\n")

            // The same place `axe signing import` uses, so either way the instructions' command holds.
            let place = SigningImport(folder: home.appending(path: ".axe/signing"))
            let current = try #require(place.current())
            #expect(try String(contentsOf: current.file, encoding: .utf8) == made.privateKey)

            let instructions = SigningPayload.instructions(for: made)
            #expect(instructions.contains(#"-authenticationKeyPath "$HOME/.axe/signing/AuthKey_2X9R4HXF34.p8""#))
            #expect(instructions.contains("-authenticationKeyID 2X9R4HXF34") && instructions.contains("-authenticationKeyIssuerID \(Self.issuer)"))
            #expect(instructions.contains("axe signing import"))
            // The key's private part is in its own file and nowhere in the words around it.
            let secret = made.privateKey.split(separator: "\n")[1]
            #expect(!instructions.contains(secret) && !SigningPayload.setupScript(for: made).contains(secret))
        }
    }

    @Test("A zip that is not a payload, or is from a newer AXe, or points outside itself, is refused")
    func refusesOtherZips() throws {
        try withFolder { folder in
            let made = try key()
            let notZip = folder.appending(path: "not.zip")
            try "hello".write(to: notZip, atomically: true, encoding: .utf8)
            #expect(throws: SigningProblem.self) { try SigningPayload.read(notZip) }
            #expect(throws: SigningProblem.self) { try SigningPayload.read(folder.appending(path: "missing.zip")) }

            func zip(_ name: String, record: String, key write: (URL) throws -> Void) throws -> URL {
                let stage = folder.appending(path: name + "/axe-signing")
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                try record.write(to: stage.appending(path: "key.json"), atomically: true, encoding: .utf8)
                try write(stage.appending(path: made.fileName))
                _ = try run("/usr/bin/zip", ["-q", "-r", "-y", "../\(name).zip", "axe-signing"], in: folder.appending(path: name))
                return folder.appending(path: name + ".zip")
            }
            let record = String(decoding: try SigningPayload.encodedRecord(of: made), as: UTF8.self)

            // A later kind of payload: this axe says to update, and takes nothing in.
            let newer = try zip("newer", record: record.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2")) {
                try made.privateKey.write(to: $0, atomically: true, encoding: .utf8)
            }
            do {
                _ = try SigningPayload.read(newer)
                Issue.record("A newer payload was read.")
            } catch let problem as SigningProblem {
                #expect(problem.message.contains("newer AXe") && problem.message.contains("Update axe"))
            }

            // A key that is a link to a file elsewhere on the Mac is not followed.
            let elsewhere = folder.appending(path: "elsewhere.p8")
            try made.privateKey.write(to: elsewhere, atomically: true, encoding: .utf8)
            let linked = try zip("linked", record: record) {
                try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: elsewhere)
            }
            #expect(throws: SigningProblem.self) { try SigningPayload.read(linked) }

            // And the plain one, made the same way, is read: the two above failed for their reasons.
            let plain = try zip("plain", record: record) { try made.privateKey.write(to: $0, atomically: true, encoding: .utf8) }
            #expect(try SigningPayload.read(plain) == made)
        }
    }

    @Test("The status the Mac app reads names the key and where it is, with most of its ID hidden")
    func status() throws {
        try withFolder { folder in
            let store = FileSigningKeys(folder: folder.appending(path: "kept"))
            let place = SigningImport(folder: folder.appending(path: "signing"))
            #expect(try SigningStatus.read(kept: store, imported: place) == SigningStatus())
            try store.save(try key())
            try place.save(try key("ZZZZ999999"))
            let status = try SigningStatus.read(kept: store, imported: place)
            #expect(status.kept?.shown == "2X9R••••34" && status.kept?.place == store.place)
            #expect(status.imported?.keyID == "ZZZZ999999" && status.imported?.path?.hasSuffix("signing/AuthKey_ZZZZ999999.p8") == true)

            // The names AXe for Mac decodes (RemoteCore's SigningStatus).
            let json = try JSONDecoder().decode(CLIOutputValue.self, from: RemoteServices.encoder.encode(status))
            #expect(json["schema"]?.scalarText == "1")
            for field in ["keyID", "issuerID", "added", "shown", "place"] { #expect(json["kept"]?[field] != nil, "\(field)") }
            #expect(!String(decoding: try RemoteServices.encoder.encode(status), as: UTF8.self).contains("PRIVATE KEY"))
        }
    }

    @Test("The commands parse as documented, and a payload goes where it is pointed")
    func commands() throws {
        let add = try #require(try Axe.parseAsRoot(["signing", "add", "--key", "AuthKey_X.p8", "--issuer-id", Self.issuer, "--json"]) as? SigningCommand.Add)
        #expect(add.key == "AuthKey_X.p8" && add.issuerID == Self.issuer && add.keyID == nil && add.json)
        let payload = try #require(try Axe.parseAsRoot(["signing", "payload", "--to", "/tmp/out"]) as? SigningCommand.Payload)
        #expect(payload.to == "/tmp/out")
        #expect(try Axe.parseAsRoot(["signing", "status", "--json"]) is SigningCommand.Status)
        #expect(try Axe.parseAsRoot(["signing", "remove"]) is SigningCommand.Remove)
        #expect(try Axe.parseAsRoot(["signing", "import", "axe-signing.zip", "--keep"]) is SigningCommand.Import)
        let fromSecret = try #require(try Axe.parseAsRoot(["signing", "import"]) as? SigningCommand.Import)
        #expect(fromSecret.payload == nil)
        let asSecret = try #require(try Axe.parseAsRoot(["signing", "payload", "--secret", "--json"]) as? SigningCommand.Payload)
        #expect(asSecret.secret && asSecret.json)
        #expect(throws: (any Error).self) { try Axe.parseAsRoot(["signing", "payload", "--secret", "--to", "/tmp/out"]) }
        #expect(try Axe.parseAsRoot(["signing", "xcodebuild-flags"]) is SigningCommand.XcodebuildFlags)
        #expect(throws: (any Error).self) { try Axe.parseAsRoot(["signing", "add", "--key", "AuthKey_X.p8"]) }
        #expect(Axe.helpMessage(for: Axe.self).contains("\n  signing "))

        #expect(SigningPayload.destination(for: nil).lastPathComponent == "axe-signing.zip")
        #expect(SigningPayload.destination(for: "/tmp/out").path == "/tmp/out/axe-signing.zip")
        #expect(SigningPayload.destination(for: "/tmp/out/mine.ZIP").path == "/tmp/out/mine.ZIP")
        #expect(SigningStatus.shown("ABC") == "ABC")
    }

    // MARK: A key from a paired device

    private func sent(_ key: SigningKey) throws -> Data {
        try JSONEncoder().encode(try MirrorSigningKey(keyID: key.keyID, issuerID: key.issuerID, privateKey: key.privateKey))
    }

    @Test("A paired device's key is kept where axe signing reads it, and the answer never carries the key")
    func keyFromDevice() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            #expect(MirrorHostSigning.answer(MirrorMessage.signingAsk, Data(), in: store) == MirrorSigningState())

            let key = try key()
            var notes: [String] = []
            let state = MirrorHostSigning.answer(MirrorMessage.signingKey, try sent(key), in: store) { notes.append($0) }
            #expect(state == MirrorSigningState(keyID: key.keyID, issuerID: key.issuerID))
            #expect(store.current()?.summary.keyID == key.keyID)
            #expect(try String(contentsOf: store.current()!.file, encoding: .utf8) == key.privateKey)
            // The files are the owner's alone, as an imported payload's are.
            let mode = try FileManager.default.attributesOfItem(atPath: store.current()!.file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
            let answer = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
            #expect(!answer.contains("PRIVATE KEY") && !notes.joined().contains("PRIVATE KEY"))
            #expect(notes == ["key \(MirrorSigningKey.short(key.keyID)) kept from a paired device"])
            #expect(MirrorHostSigning.answer(MirrorMessage.signingAsk, Data(), in: store) == state)
        }
    }

    @Test("What is not a key is refused, and the key the Mac had stays")
    func badKeyFromDevice() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let key = try key()
            try store.save(key)
            let forged = try JSONSerialization.data(withJSONObject: ["keyID": "../../x", "issuerID": Self.issuer, "privateKey": key.privateKey])
            let state = MirrorHostSigning.answer(MirrorMessage.signingKey, forged, in: store)
            #expect(state.problem != nil)
            #expect(state.keyID == key.keyID)
            #expect(MirrorHostSigning.answer(MirrorMessage.signingKey, Data("{}".utf8), in: store).problem == "That is not a signing key.")
            #expect(store.current()?.summary.keyID == key.keyID)
        }
    }

    @Test("A device takes back only the key it names")
    func takeBack() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let key = try key()
            try store.save(key)
            let other = try JSONEncoder().encode(MirrorSigningRemoval(keyID: "OTHER12345"))
            #expect(MirrorHostSigning.answer(MirrorMessage.signingRemove, other, in: store).keyID == key.keyID)
            let mine = try JSONEncoder().encode(MirrorSigningRemoval(keyID: key.keyID))
            #expect(MirrorHostSigning.answer(MirrorMessage.signingRemove, mine, in: store) == MirrorSigningState())
            #expect(store.current() == nil)
        }
    }

    @Test("A host says it takes a signing key only when it is one that does")
    func hostHello() {
        #expect(MirrorHello.host(developerVPN: false, signing: true).has(.signing))
        #expect(!MirrorHello.host(developerVPN: true).has(.signing))
    }
}
