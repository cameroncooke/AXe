import ArgumentParser
import CryptoKit
import Foundation
import os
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
        let request = try #require(try Axe.parseAsRoot(["signing", "request", "--note", "Install Notes", "--wait", "30", "--json"]) as? SigningCommand.Request)
        #expect(request.note == "Install Notes" && request.wait == 30 && request.json)
        #expect(throws: (any Error).self) { try Axe.parseAsRoot(["signing", "request", "--wait", "2"]) }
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

    // MARK: Asking the owner for the key

    /// Plays `axe remote` on the same Mac: takes up the request it finds, and does `then` with it.
    private func host(_ requests: SigningRequests, then: @escaping @Sendable (MirrorSigningRequest) -> Void) -> Thread {
        let thread = Thread {
            for _ in 0..<200 {
                if let request = requests.pending() {
                    requests.report(.init(id: request.id))
                    then(request)
                    return
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        thread.start()
        return thread
    }

    @Test("A Mac that has a key asks nobody")
    func requestWithKey() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            let key = try key()
            try store.save(key)
            let result = SigningCommand.Request.ask(note: nil, wait: 5, keys: store, requests: requests)
            #expect(result == .ready(key.keyID, already: true))
            #expect(requests.pending() == nil)
        }
    }

    @Test("With no host running on the Mac, the command says so soon and leaves no request behind")
    func requestWithNoHost() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            let started = Date()
            let result = SigningCommand.Request.ask(note: "Install Notes", wait: 30, keys: store, requests: requests, hostGrace: 0.6)
            #expect(result.outcome == .noHost)
            #expect(Date().timeIntervalSince(started) < 5)
            #expect(requests.pending() == nil)
            #expect(!FileManager.default.fileExists(atPath: requests.folder.path))
        }
    }

    @Test("The request reaches the host with its note, and the command ends when the key arrives")
    func requestAllowed() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            let key = try key()
            let seen = OSAllocatedUnfairLock<MirrorSigningRequest?>(initialState: nil)
            _ = host(requests) { request in
                seen.withLock { $0 = request }
                requests.report(.init(id: request.id, shown: ["Sam's iPhone"]))
                Thread.sleep(forTimeInterval: 0.6)
                // Allowed: the device sends the key, and the host keeps it where axe signing reads it.
                try? store.save(key)
            }
            var said: [String] = []
            let result = SigningCommand.Request.ask(note: "Install Notes\non your iPhone", wait: 20, keys: store, requests: requests) { said.append($0) }
            #expect(result == .ready(key.keyID, already: false))
            #expect(seen.withLock { $0 }?.note == "Install Notes on your iPhone")
            #expect(said.contains("Asked on Sam's iPhone. Waiting for the owner to allow it there."))
            #expect(requests.pending() == nil)
            // The key is not the request's to remove.
            #expect(store.current()?.summary.keyID == key.keyID)
        }
    }

    @Test("A connected device whose app is too old to be asked is named, and the user is told to update it")
    func requestMeetsOlderApp() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            // As the host says it of an App Store copy from before Signing.
            let older = MirrorHello(product: .mirror, version: "1.3", features: [.buildOffers, .developerVPN])
            let gap = try #require(MirrorGap.find(.signing, in: older, of: "Sam's iPhone", expected: .mirror))
            _ = host(requests) { request in
                requests.report(.init(id: request.id, unasked: [.init(name: "Sam's iPhone", why: gap.text)]))
            }
            let result = SigningCommand.Request.ask(note: nil, wait: 5, keys: store, requests: requests)
            #expect(result.outcome == .timedOut)
            #expect(result.shown == [])
            #expect(result.tooOld == ["Sam's iPhone"])
            #expect(result.message == "Signing requires AXe Mirror 1.3.1 or later. Sam's iPhone runs AXe Mirror 1.3. Tell the user to update the app there, then run axe signing request again.")
            // A device that was asked is what matters: the older one beside it is not the reason.
            #expect(SigningRequestResult.timedOut(shown: ["Sam's iPad"], unasked: [.init(name: "Sam's iPhone", why: gap.text)], after: 60).message.hasPrefix("Sam's iPad was asked"))
        }
    }

    @Test("Not now ends the command, with word not to ask again")
    func requestDeclined() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            _ = host(requests) { request in
                requests.report(.init(id: request.id, shown: ["Sam's iPhone"], declinedBy: "Sam's iPhone"))
            }
            let result = SigningCommand.Request.ask(note: nil, wait: 20, keys: store, requests: requests)
            #expect(result.outcome == .declined)
            #expect(result.message == "The owner said not now on Sam's iPhone. Do not ask again unless they tell you to.")
            #expect(store.current() == nil)
        }
    }

    @Test("A request left by a command that has gone stops standing, and progress is only of the one that stands")
    func requestGoesStale() throws {
        try withFolder { folder in
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            let request = MirrorSigningRequest(note: "Archive Notes")
            try requests.ask(request)
            #expect(requests.pending() == request)
            #expect(requests.pending(at: Date().addingTimeInterval(SigningRequests.stale + 1)) == nil)
            #expect(requests.progress(of: request.id) == nil)
            requests.report(.init(id: "another"))
            #expect(requests.progress(of: "another") == nil)
            requests.report(.init(id: request.id, shown: ["iPad"]))
            #expect(requests.progress(of: request.id)?.shown == ["iPad"])
            let mode = try FileManager.default.attributesOfItem(atPath: SigningRequestFile.file(in: requests.folder).path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test("The Developer VPN tells the device only of a request the host has taken up")
    func noticeForTakenRequest() throws {
        try withFolder { folder in
            let requests = SigningRequests(folder: folder.appending(path: "signing-request"))
            #expect(SigningRequestFile.pendingID(in: requests.folder) == nil)
            let request = MirrorSigningRequest()
            try requests.ask(request)
            // Nothing is running to pass it on: opening the app would answer nothing.
            #expect(SigningRequestFile.pendingID(in: requests.folder) == nil)
            requests.report(.init(id: request.id))
            #expect(SigningRequestFile.pendingID(in: requests.folder) == request.id)
            #expect(SigningRequestFile.pendingID(in: requests.folder, at: Date().addingTimeInterval(SigningRequestFile.stale + 1)) == nil)
            requests.withdraw()
            #expect(SigningRequestFile.pendingID(in: requests.folder) == nil)
        }
        // Both programs on the Mac look in the same place, a copy with a folder of its own included.
        #expect(SigningRequestFile.folder(environment: ["AXE_REMOTE_HOME": "/tmp/own"], home: "/Users/sam").path == "/tmp/own/signing-request")
        #expect(SigningRequestFile.folder(environment: [:], home: "/Users/sam").path == "/Users/sam/.axe/signing-request")
        #expect(SigningRequests.standard.folder.path == SigningRequestFile.folder().path)
        #expect(SigningRequests.standard.folder.deletingLastPathComponent().path == SigningImport.standard.folder.deletingLastPathComponent().path)
    }

    @Test("What the Mac tells the device over the VPN is read back as it was said, and nothing else is taken for it")
    func notice() {
        let id = "6EB06F40-9FE7-4B26-BC00-45E8B446DADF"
        #expect(SigningNotice(datagram: SigningNotice.asking(id: id, mac: "Sam's Mac mini").datagram) == .asking(id: id, mac: "Sam's Mac mini"))
        #expect(SigningNotice(datagram: SigningNotice.asking(id: id, mac: nil).datagram) == .asking(id: id, mac: nil))
        #expect(SigningNotice(datagram: SigningNotice.over(id: id).datagram) == .over(id: id))
        // A name is one line, and short enough for one datagram.
        let long = SigningNotice.asking(id: id, mac: String(repeating: "Mac\n", count: 60)).datagram
        #expect(long.count <= SigningNotice.maximumLength)
        guard case .asking(_, let name)? = SigningNotice(datagram: long) else {
            Issue.record("A long name was not read back")
            return
        }
        #expect(name?.contains("\n") == false)
        // The Mac's keepalive, another message, and what is not well formed.
        #expect(SigningNotice(datagram: Data([0])) == nil)
        #expect(SigningNotice(datagram: Data("axe-service/1 path wifi".utf8)) == nil)
        #expect(SigningNotice(datagram: Data("axe-notice/1 signing ../x Mac".utf8)) == nil)
        #expect(SigningNotice(datagram: Data("axe-notice/1 signing-over \(id) extra".utf8)) == nil)
        #expect(SigningNotice(datagram: Data("axe-notice/1 other \(id)".utf8)) == nil)
        #expect(SigningNotice(datagram: Data(repeating: 65, count: 400)) == nil)
        // In front, the app has iOS show it unless the Mac's question is already on screen.
        #expect(SigningNotice.bannerInFront(identifier: SigningNotice.noticeIdentifier, questionOnScreen: false))
        #expect(!SigningNotice.bannerInFront(identifier: SigningNotice.noticeIdentifier, questionOnScreen: true))
        #expect(!SigningNotice.bannerInFront(identifier: "another", questionOnScreen: false))
    }

    @Test("A host says it takes a signing key only when it is one that does")
    func hostHello() {
        #expect(MirrorHello.host(developerVPN: false, signing: true).has(.signing))
        #expect(!MirrorHello.host(developerVPN: true).has(.signing))
    }

    // MARK: The key's team

    /// A certificate made for this test, with a team of TEAM123456 in its subject as Apple puts it.
    private static let certificate = "MIICRzCCAe2gAwIBAgITLpcsciXOpH4AmysGfPSRBM/Z8TAKBggqhkjOPQQDAjCBiTEaMBgGCgmSJomT8ixkAQEMClRFQU0xMjM0NTYxODA2BgNVBAMML0FwcGxlIERldmVsb3BtZW50OiBNYWRlIEZvciBBIFRlc3QgKEFCQ0RFMTIzNDUpMRMwEQYDVQQLDApURUFNMTIzNDU2MQ8wDQYDVQQKDAZBIFRlc3QxCzAJBgNVBAYTAkdCMB4XDTI2MTIzMTE2MTM1MVoXDTM2MTIyODE2MTM1MVowgYkxGjAYBgoJkiaJk/IsZAEBDApURUFNMTIzNDU2MTgwNgYDVQQDDC9BcHBsZSBEZXZlbG9wbWVudDogTWFkZSBGb3IgQSBUZXN0IChBQkNERTEyMzQ1KTETMBEGA1UECwwKVEVBTTEyMzQ1NjEPMA0GA1UECgwGQSBUZXN0MQswCQYDVQQGEwJHQjBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABLv9L8YKGXXV9e6G9tch3ZEpNkDoubxd7f1mcTBeNmJlVjWDad7wGnPyxYRyE4tcfhz8x5GCnwg057w5woiBLv+jMjAwMB0GA1UdDgQWBBSc+GijULP9FIjAStct4tDof4dy4zAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIQCWq1Ftp4/UbMtm5iW7mmI8PoY0j+79QjLGszJ2DtprKwIgWEt3RhMRprH0JwxDWxrX54Lt+AcOjml8lH/THRofthU="

    private func listing(_ attributes: [String: String]...) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": attributes.map { ["attributes": $0] }])
    }

    @Test("The token Apple is asked with names the key and its issuer, and is signed by the key")
    func teamToken() throws {
        let signer = P256.Signing.PrivateKey()
        let key = try SigningKey(keyID: "2X9R4HXF34", issuerID: Self.issuer, privateKey: signer.pemRepresentation)
        let token = try SigningTeam.token(for: key, at: Date(timeIntervalSince1970: 1_800_000_000))
        let parts = token.split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        func decoded(_ part: String) throws -> [String: Any] {
            var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while text.count % 4 != 0 { text += "=" }
            let data = try #require(Data(base64Encoded: text))
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return try #require(object)
        }
        let head = try decoded(parts[0]), body = try decoded(parts[1])
        #expect(head["alg"] as? String == "ES256")
        #expect(head["kid"] as? String == "2X9R4HXF34")
        #expect(body["iss"] as? String == Self.issuer)
        #expect(body["aud"] as? String == "appstoreconnect-v1")
        #expect(body["iat"] as? Int == 1_800_000_000)
        #expect(body["exp"] as? Int == 1_800_000_300)
        var raw = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while raw.count % 4 != 0 { raw += "=" }
        let signed = try #require(Data(base64Encoded: raw))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: signed)
        #expect(signer.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test("The team is read from a certificate, or failing that from an App ID, and from nothing else")
    func teamFound() throws {
        let key = try key()
        let certificates = try listing(["certificateContent": Self.certificate])
        let appIDs = try listing(["seedId": "APPID98765"])
        #expect(SigningTeam.teamID(inCertificates: certificates) == "TEAM123456")
        #expect(SigningTeam.teamID(inAppIDs: appIDs) == "APPID98765")
        #expect(SigningTeam.teamID(inCertificates: try listing(["certificateContent": "bm90IGEgY2VydGlmaWNhdGU="])) == nil)
        #expect(SigningTeam.teamID(inAppIDs: try listing(["seedId": "not a team"])) == nil)

        var asked: [String] = []
        let both: SigningTeam.Fetch = { path, token in
            asked.append(path)
            #expect(token.split(separator: ".").count == 3)
            return path.contains("certificates") ? certificates : appIDs
        }
        #expect(try SigningTeam.find(for: key, fetch: both) == "TEAM123456")
        #expect(asked.count == 1)

        // A team with no certificate yet, and a key that may not list them, are both asked for an App ID.
        #expect(try SigningTeam.find(for: key) { path, _ in path.contains("certificates") ? try self.listing() : appIDs } == "APPID98765")
        #expect(try SigningTeam.find(for: key) { path, _ in
            if path.contains("certificates") { throw SigningProblem("no") }
            return appIDs
        } == "APPID98765")
        #expect(try SigningTeam.find(for: key) { _, _ in try self.listing() } == nil)
        #expect(throws: SigningProblem.self) { try SigningTeam.find(for: key) { _, _ in throw SigningProblem("Apple could not be reached.") } }
    }

    @Test("The team is asked for once, kept beside the key, put in the flags, and dropped with the key")
    func teamKept() throws {
        try withFolder { folder in
            let store = SigningImport(folder: folder.appending(path: "signing"))
            #expect(try store.team { _ in Issue.record("asked with no key"); return nil } == nil)
            try store.save(try key())
            var asked = 0
            let find: (SigningKey) throws -> String? = { key in
                asked += 1
                #expect(key.keyID == "2X9R4HXF34")
                return "TEAM123456"
            }
            #expect(store.knownTeam == nil)
            #expect(try store.team(find: find) == "TEAM123456")
            #expect(try store.team(find: find) == "TEAM123456")
            #expect(asked == 1)
            #expect(store.knownTeam == "TEAM123456")
            #expect(try SigningStatus.read(kept: FileSigningKeys(folder: folder.appending(path: "kept")), imported: store).imported?.team == "TEAM123456")
            let current = try #require(store.current())
            let flags = SigningImport.xcodebuildFlags(keyID: current.summary.keyID, issuerID: current.summary.issuerID,
                                                      keyPath: current.file.path, team: store.knownTeam)
            #expect(flags.last == "DEVELOPMENT_TEAM=TEAM123456")
            #expect(!SigningImport.xcodebuildFlags(keyID: "A", issuerID: "B", keyPath: "/k").contains { $0.hasPrefix("DEVELOPMENT_TEAM") })

            // Another key is another team's until Apple says otherwise.
            try store.save(try key("7QK2M9ZP41"))
            #expect(store.knownTeam == nil)
            // A team that could not be found is asked for again the next time.
            #expect(try store.team { _ in nil } == nil)
            #expect(try store.team { _ in "OTHER54321" } == "OTHER54321")
        }
    }
}
