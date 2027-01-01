import ArgumentParser
import Foundation

/// `axe signing`: lets a Mac that has no Apple account in Xcode, such as a cloud agent's, sign a
/// build for the owner's devices.
///
/// The owner gives AXe an App Store Connect API key once (`add`), which goes into their Keychain,
/// and makes a payload from it whenever an agent needs one (`payload`). The agent's Mac asks the
/// owner's paired device for the key (`request`) or takes a payload in (`import`), and gets the
/// flags its `xcodebuild` needs (`xcodebuild-flags`).
/// AXe for Mac's Signing settings run these same commands.
struct SigningCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "signing",
        abstract: "Let a cloud agent's Mac sign builds for your devices.",
        discussion: """
        A Mac in the cloud has none of your certificates. Give AXe an App Store Connect API key once and it makes a payload you hand to your agent; xcodebuild on the agent's Mac then signs in to Apple with the key and makes the certificate and profile itself.

        On your Mac:
          axe signing add --key AuthKey_2X9R4HXF34.p8 --issuer-id <issuer id>
          axe signing payload --to ~/Desktop
          axe signing status
          axe signing remove

        On the agent's Mac, when it is paired with your iPhone, iPad or Mac:
          axe signing request --note "Install Notes on your iPhone"
          xcodebuild ... $(axe signing xcodebuild-flags) build

        On an agent's Mac that is not paired:
          axe signing import axe-signing.zip
          xcodebuild ... $(axe signing xcodebuild-flags) build

        For a saved cloud environment, which starts every new agent from the same set-up: store the line from axe signing payload --secret as the secret AXE_SIGNING_PAYLOAD, and run axe signing import with no file when a machine starts.

        The key is made in App Store Connect under Users and Access, Integrations, Team Keys. Anyone with the payload can sign as your team: revoke the key there when the agent is finished.
        """,
        subcommands: [Add.self, Status.self, Payload.self, Remove.self, Import.self, Request.self, XcodebuildFlags.self]
    )

    struct Request: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "On the agent's Mac: ask the owner for their signing key, and wait for the answer.",
            discussion: """
            The owner is asked in AXe Mirror on their iPhone or iPad, or in AXe for Mac, whichever is paired with this Mac and connected to it: they see this Mac's name and what the key is wanted for, and allow it or not. When they allow it, the key arrives over that connection and this command ends. Nothing is copied by hand.

            A Mac that already has a key is not asked about again: the command says so and ends at once, so it is safe to run before every build.

            It ends with status 0 only when this Mac has a key. --json prints one object: "outcome" is "ready", "declined" (the owner said not now: do not ask again unless they tell you to), "timedOut" or "noHost" (axe remote is not running here); "key" is the key's ID as a screen shows it; "shown" lists the devices that were shown the question; "message" says what to do next.

            The owner's device has to be connected to this Mac to be shown the question. With the Developer VPN on, it is told with a notification even while the app is closed.
            """
        )

        @Option(help: ArgumentHelp("What the key is wanted for, in a few words the owner will read, such as \"Install Notes on your iPhone\".", valueName: "text")) var note: String?
        @Option(help: ArgumentHelp("How long to wait for an answer, from 5 to 3600.", valueName: "seconds")) var wait = 90
        @Flag(help: "Print the result as one JSON object.") var json = false

        func validate() throws {
            guard (5...3600).contains(wait) else { throw ValidationError("--wait takes a number of seconds from 5 to 3600.") }
        }

        func run() throws {
            let result = Self.ask(note: note, wait: wait, say: json ? { _ in } : { print($0, to: &standardError) })
            if json {
                print(String(decoding: try RemoteServices.encoder.encode(result), as: UTF8.self))
            } else if result.outcome == .ready {
                CLIOutput.message(result.message)
            }
            guard result.outcome == .ready else {
                if json { throw ExitCode.failure }
                throw SigningProblem(result.message)
            }
        }

        /// Asks, and waits for a key, a no, or the time to run out. `say` is told how it is going.
        static func ask(note: String?, wait: Int, keys: SigningImport = .standard, requests: SigningRequests = .standard,
                        hostGrace: TimeInterval = 5, say: (String) -> Void = { _ in }) -> SigningRequestResult {
            if let have = keys.current() { return .ready(have.summary.keyID, already: true) }
            let request = MirrorSigningRequest(note: note)
            // Stopped part way, the request is taken back, so that nobody is asked for a command that has gone.
            let stops = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    requests.withdraw()
                    Darwin.exit(130)
                }
                source.resume()
                return source
            }
            defer {
                stops.forEach { $0.cancel() }
                [SIGINT, SIGTERM].forEach { signal($0, SIG_DFL) }
                requests.withdraw()
            }
            let started = Date()
            var written = Date.distantPast
            var shown: [String] = []
            var unasked: [SigningRequests.Unasked] = []
            var saidWaiting = false
            while Date().timeIntervalSince(started) < TimeInterval(wait) {
                if Date().timeIntervalSince(written) >= SigningRequests.beat {
                    do { try requests.ask(request) } catch {
                        return SigningRequestResult(outcome: .noHost, message: "The request could not be written on this Mac: \(error.localizedDescription)")
                    }
                    written = Date()
                }
                if let have = keys.current() { return .ready(have.summary.keyID, already: false) }
                if let progress = requests.progress(of: request.id) {
                    if progress.declinedBy != nil || progress.shown != shown {
                        shown = progress.shown
                        if let device = progress.declinedBy { return .declined(by: device, shown: shown) }
                        say("Asked on \(SigningRequestResult.listed(shown)). Waiting for the owner to allow it there.")
                    } else if shown.isEmpty, let older = progress.unasked, !older.isEmpty, older != unasked {
                        unasked = older
                        say("\(SigningRequestResult.why(older)) The owner is asked as soon as an up-to-date app connects to this Mac.")
                    } else if shown.isEmpty, unasked.isEmpty, !saidWaiting {
                        say("No paired device is connected to this Mac yet. The owner is asked as soon as one connects: tell them to open AXe Mirror, or AXe for Mac, and choose this Mac.")
                    }
                    saidWaiting = true
                } else if Date().timeIntervalSince(started) >= hostGrace {
                    // A host looks every second. One that has said nothing by now is not there.
                    return .noHost
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            return .timedOut(shown: shown, unasked: shown.isEmpty ? unasked : [], after: wait)
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Keep an App Store Connect API key in your Keychain.",
            discussion: "One key is kept. Adding another replaces it. The downloaded .p8 file is left where it is: once it is added you can delete it or keep it somewhere safe."
        )

        @Option(help: ArgumentHelp("The AuthKey .p8 file downloaded from App Store Connect.", valueName: "file")) var key: String
        @Option(help: "The issuer ID shown above the list of team keys in App Store Connect.") var issuerID: String
        @Option(help: "The key's ID. Read from the file's name when it is AuthKey_<id>.p8.") var keyID: String?
        @Flag(help: "Print the result as one JSON object.") var json = false

        func run() throws {
            let file = URL(fileURLWithPath: (key as NSString).expandingTildeInPath)
            let added = try SigningKey(file: file, keyID: keyID, issuerID: issuerID)
            let kept = SigningKeys.kept
            try kept.save(added)
            let status = try SigningStatus.read()
            if json { return try status.printJSON() }
            CLIOutput.message("Key \(SigningStatus.shown(added.keyID)) is in \(kept.place).")
            CLIOutput.message("Make a payload for your agent with: axe signing payload")
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show which signing key this Mac has. Nothing secret is printed.",
            discussion: """
            --json prints one object: "kept" is the key in your Keychain, with its "keyID", "issuerID", when it was "added", the ID as it is "shown" and the "place" it is kept; "imported" is a key an agent's Mac took in from a payload, with the same fields and the "path" of its file. Either is left out when there is none.
            """
        )

        @Flag(help: "Print the result as one JSON object.") var json = false

        func run() throws {
            let status = try SigningStatus.read()
            if json { return try status.printJSON() }
            if let kept = status.kept { CLIOutput.message("Key \(kept.shown) is in \(kept.place ?? "your Keychain").") }
            if let imported = status.imported { CLIOutput.message("Key \(imported.shown) was imported, for builds on this Mac: \(imported.path ?? "")") }
            if status.kept == nil, status.imported == nil {
                CLIOutput.message("No signing key on this Mac. Add yours with axe signing add, or take in a payload with axe signing import.")
            }
        }
    }

    struct Payload: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write the zip you hand to your agent, from the key in your Keychain.",
            discussion: """
            The zip holds the key and instructions an agent follows, with or without axe on its Mac. Attach it to your agent's chat with the message this prints. Anyone with the zip can sign as your team, so send it to nobody else, and revoke the key in App Store Connect when the agent is finished.

            --secret prints the payload as one line instead of writing a zip, for a saved cloud environment: store it there as the secret \(SigningPayload.secretName), and axe signing import with no file takes it in on every machine the environment starts. Nothing but the line goes to standard output, so it can be piped: axe signing payload --secret | pbcopy

            --json prints the "path" of the zip and the "message" to send with it, or with --secret the secret's "name" and "value".
            """
        )

        @Option(help: ArgumentHelp("A folder to put axe-signing.zip in, or the .zip file to write. Defaults to this folder.", valueName: "path")) var to: String?
        @Flag(help: "Print the payload as one line to store as a secret, and write no zip.") var secret = false
        @Flag(help: "Print the result as one JSON object.") var json = false

        func validate() throws {
            if secret, to != nil { throw ValidationError("--secret prints the payload and writes no file: leave out --to.") }
        }

        func run() throws {
            guard let key = try SigningKeys.kept.load() else {
                throw SigningProblem("There is no signing key to make a payload from. Add one first: axe signing add --key <AuthKey .p8> --issuer-id <issuer id>")
            }
            if secret {
                let made = SecretMade(name: SigningPayload.secretName, value: try SigningPayload.secret(for: key))
                if json { return print(String(decoding: try RemoteServices.encoder.encode(made), as: UTF8.self)) }
                CLIOutput.message(made.value)
                print("Store that line as the secret \(made.name) in your agent's environment. Anyone with it can sign as your team.", to: &standardError)
                return
            }
            let written = try SigningPayload.write(key, to: SigningPayload.destination(for: to))
            let made = PayloadMade(path: written.standardizedFileURL.path, message: SigningPayload.message)
            if json { return print(String(decoding: try RemoteServices.encoder.encode(made), as: UTF8.self)) }
            CLIOutput.message("Wrote \(made.path)")
            CLIOutput.message("Attach it to your agent's chat with this message:")
            CLIOutput.message("  " + made.message)
            CLIOutput.message("Anyone with this file can sign as your team. Revoke the key in App Store Connect when the agent is finished.")
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove the signing key from this Mac.",
            discussion: "Removes the key from your Keychain, and a key imported from a payload. The key itself goes on working until it is revoked in App Store Connect, and so does any payload made from it."
        )

        @Flag(help: "Print the result as one JSON object.") var json = false

        func run() throws {
            let kept = SigningKeys.kept
            let wasKept = try kept.remove()
            let wasImported = try SigningImport.standard.remove()
            if json { return try SigningStatus.read().printJSON() }
            if wasKept { CLIOutput.message("Removed the key from \(kept.place).") }
            if wasImported { CLIOutput.message("Removed the imported key from this Mac.") }
            if !wasKept, !wasImported { CLIOutput.message("There was no signing key on this Mac.") }
            if wasKept || wasImported { CLIOutput.message("It still works until it is revoked in App Store Connect.") }
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "On the agent's Mac: take the key in from a payload, and delete the payload.",
            discussion: """
            The key goes into a folder only this user can read, as a file, which is how xcodebuild takes it. A Mac in the cloud often has no unlocked keychain to keep it in.

            With no file, the payload is read from the environment variable \(SigningPayload.secretName), which is how a saved cloud environment gives a secret to each machine it starts. Put axe signing import in what the environment runs at start.
            """
        )

        @Argument(help: ArgumentHelp("The axe-signing.zip made by axe signing payload or AXe for Mac. Without it, \(SigningPayload.secretName) is read.", valueName: "zip")) var payload: String?
        @Flag(help: "Leave the payload's zip where it is.") var keep = false

        func run() throws {
            guard let payload else {
                let key = try Self.key(in: ProcessInfo.processInfo.environment)
                try SigningImport.standard.save(key)
                CLIOutput.message("Key \(SigningStatus.shown(key.keyID)) is in place, from \(SigningPayload.secretName).")
                CLIOutput.message("Add these to the build: $(axe signing xcodebuild-flags)")
                return
            }
            let zip = URL(fileURLWithPath: (payload as NSString).expandingTildeInPath)
            let key = try SigningPayload.read(zip)
            let place = SigningImport.standard
            try place.save(key)
            let deleted = !keep && (try? FileManager.default.removeItem(at: zip)) != nil
            CLIOutput.message("Key \(SigningStatus.shown(key.keyID)) is in place.")
            CLIOutput.message(deleted ? "Deleted \(zip.lastPathComponent)." : "\(zip.lastPathComponent) still holds the key: delete it, and never commit it.")
            CLIOutput.message("Add these to the build: $(axe signing xcodebuild-flags)")
        }

        /// The key a saved environment handed over as a secret.
        static func key(in environment: [String: String]) throws -> SigningKey {
            guard let text = environment[SigningPayload.secretName]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw SigningProblem("Give the payload's zip, or set \(SigningPayload.secretName) to the line from axe signing payload --secret.")
            }
            return try SigningPayload.read(secret: text)
        }
    }

    struct XcodebuildFlags: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "xcodebuild-flags",
            abstract: "On the agent's Mac: print what xcodebuild needs to sign with the imported key.",
            discussion: """
            One line, to put before the build action:
              xcodebuild -project App.xcodeproj -scheme App -destination "id=<device id>" $(axe signing xcodebuild-flags) build

            xcodebuild signs in to Apple with the key, makes the development certificate and the profile, and registers the device if it is new. The key's team is among the flags as DEVELOPMENT_TEAM: AXe asks Apple for it with the key the first time and remembers it, so a project needs no team of its own and the owner is not asked for one. --json prints the flags as a list, "flags", and the team as "team".
            """
        )

        @Flag(help: "Print the flags as a JSON list.") var json = false

        func run() throws {
            guard let imported = SigningImport.standard.current() else {
                throw SigningProblem("This Mac has no signing key. Ask the owner for theirs: axe signing request. Or take one in from a payload: axe signing import <axe-signing.zip>, or axe signing import alone when \(SigningPayload.secretName) is set.")
            }
            // The key's team goes in with it, so a project with no team in it builds, and nobody
            // is asked for an ID Apple can give. Without it the rest still stands.
            var team: String?
            do {
                team = try SigningImport.standard.team()
                if team == nil {
                    print("The team has no certificate or App ID yet, so its ID could not be read from Apple. Add DEVELOPMENT_TEAM=<the ten-character team ID> to the build: ask the owner for it.", to: &standardError)
                }
            } catch {
                print("The team's ID could not be read from Apple: \(error.localizedDescription) Add DEVELOPMENT_TEAM=<the ten-character team ID> to the build if the project has none: ask the owner for it.", to: &standardError)
            }
            let flags = SigningImport.xcodebuildFlags(keyID: imported.summary.keyID, issuerID: imported.summary.issuerID,
                                                      keyPath: imported.file.path, team: team)
            if json { return print(String(decoding: try RemoteServices.encoder.encode(FlagList(flags: flags, team: team)), as: UTF8.self)) }
            // $(…) splits on spaces and does nothing with quotes, so a path with a space cannot go through it.
            guard !imported.file.path.contains(where: \.isWhitespace) else {
                throw SigningProblem("The key's path has a space in it, which a command line cannot take this way. Use axe signing xcodebuild-flags --json and pass each flag as its own argument.")
            }
            CLIOutput.message(flags.joined(separator: " "))
        }
    }

    struct PayloadMade: Codable, Equatable {
        var path: String
        var message: String
    }

    struct SecretMade: Codable, Equatable {
        var name: String
        var value: String
    }

    struct FlagList: Codable, Equatable {
        var flags: [String]
        /// The key's team, when Apple gave it: it is among the flags as DEVELOPMENT_TEAM.
        var team: String?
    }
}

/// What `axe signing status --json` prints, and what AXe for Mac's Signing settings read.
struct SigningStatus: Codable, Equatable {
    static let schema = 1

    struct Key: Codable, Equatable {
        var keyID: String
        var issuerID: String
        var added: Date?
        /// The key ID as a screen shows it, most of it hidden.
        var shown: String
        /// Where it is kept, for the one in the Keychain.
        var place: String?
        /// Its file, for one imported from a payload.
        var path: String?
        /// The developer team it belongs to, for an imported one, once Apple has been asked.
        var team: String?
    }

    var schema = SigningStatus.schema
    var kept: Key?
    var imported: Key?

    static func shown(_ keyID: String) -> String { MirrorSigningKey.short(keyID) }

    static func read(kept store: any SigningKeyKeeping = SigningKeys.kept, imported place: SigningImport = .standard) throws -> SigningStatus {
        var status = SigningStatus()
        if let kept = try store.summary() {
            status.kept = Key(keyID: kept.keyID, issuerID: kept.issuerID, added: kept.added, shown: shown(kept.keyID), place: store.place)
        }
        if let imported = place.current() {
            let key = imported.summary
            status.imported = Key(keyID: key.keyID, issuerID: key.issuerID, added: key.added, shown: shown(key.keyID), path: imported.file.path,
                                  team: place.knownTeam)
        }
        return status
    }

    func printJSON() throws {
        print(String(decoding: try RemoteServices.encoder.encode(self), as: UTF8.self))
    }
}
