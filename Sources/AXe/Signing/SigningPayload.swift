import Foundation

/// The key on a Mac that builds with it: a file, because `xcodebuild` takes the key as a path.
/// On an agent's Mac this is where `axe signing import` puts what the owner's payload carried.
struct SigningImport: Sendable {
    let folder: URL

    /// `~/.axe/signing`: a path with no space in it, so the flags can be pasted into a command
    /// line as they are. A copy of AXe with a folder of its own uses that folder.
    static var standard: SigningImport {
        if let home = RemoteHome.override { return SigningImport(folder: home.appending(path: "signing")) }
        return SigningImport(folder: URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".axe/signing"))
    }

    /// The same place, as the payload's own `setup.sh` writes it for a Mac that has no `axe`.
    static let shellFolder = "$HOME/.axe/signing"

    private var record: URL { folder.appending(path: SigningPayload.recordName) }

    func save(_ key: SigningKey) throws {
        try remove()
        try PrivateFiles.write(Data(key.privateKey.utf8), to: folder.appending(path: key.fileName))
        try PrivateFiles.write(try SigningPayload.encodedRecord(of: key), to: record)
    }

    /// The key that is here, and where its file is; nil when none has been imported.
    func current() -> (summary: SigningKeySummary, file: URL)? {
        guard let data = try? Data(contentsOf: record), let found = try? SigningPayload.decodedRecord(data) else { return nil }
        let file = folder.appending(path: "AuthKey_\(found.keyID).p8")
        guard FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return (SigningKeySummary(keyID: found.keyID, issuerID: found.issuerID, added: found.made), file)
    }

    private var teamFile: URL { folder.appending(path: "team") }

    /// The team's ID as it was found before, without asking anybody.
    var knownTeam: String? {
        guard let saved = try? String(contentsOf: teamFile, encoding: .utf8), SigningTeam.isTeamID(saved) else { return nil }
        return saved
    }

    /// The team the key here belongs to: asked of Apple with the key the first time, and kept
    /// beside the key from then on. Nil when there is no key, or the team has nothing yet that
    /// names it. A new key starts again, since `save` empties the folder.
    func team(find: (SigningKey) throws -> String? = { try SigningTeam.find(for: $0) }) throws -> String? {
        if let knownTeam { return knownTeam }
        guard let have = current(), let text = try? String(contentsOf: have.file, encoding: .utf8) else { return nil }
        guard let found = try find(try SigningKey(keyID: have.summary.keyID, issuerID: have.summary.issuerID, privateKey: text)) else { return nil }
        try? PrivateFiles.write(Data(found.utf8), to: teamFile)
        return found
    }

    @discardableResult
    func remove() throws -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        try FileManager.default.removeItem(at: folder)
        return true
    }

    /// What `xcodebuild` is given to sign with the key: it signs in to Apple with it, and makes
    /// the certificate and the profile the build needs, registering the device if it is new.
    static func xcodebuildFlags(keyID: String, issuerID: String, keyPath: String, team: String? = nil) -> [String] {
        ["-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
         "-authenticationKeyPath", keyPath, "-authenticationKeyID", keyID, "-authenticationKeyIssuerID", issuerID,
         "CODE_SIGN_STYLE=Automatic"] + (team.map { ["DEVELOPMENT_TEAM=\($0)"] } ?? [])
    }
}

/// What the owner hands a cloud agent. As a zip it holds the key and what to do with it in words
/// an agent follows, and works on a Mac with `axe` (`axe signing import`) and on one without
/// (`setup.sh`). As one line it is the same key for a saved environment's secret.
enum SigningPayload {
    static let folderName = "axe-signing"
    static let fileName = "axe-signing.zip"
    static let recordName = "key.json"
    /// What the owner sends with the zip.
    static let message = "Unzip the attached \(fileName) and follow INSTRUCTIONS.md inside it, starting with section 0."

    /// What a payload says it carries. `kind` is there so a later payload can carry something
    /// other than the key itself, and an `axe` that does not know that kind can say so.
    struct Record: Codable, Equatable, Sendable {
        static let schema = 1
        static let appStoreConnectKey = "appStoreConnectKey"

        var schema = Record.schema
        var kind = Record.appStoreConnectKey
        var keyID: String
        var issuerID: String
        var made: Date
    }

    static func encodedRecord(of key: SigningKey, at date: Date = Date()) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Record(keyID: key.keyID, issuerID: key.issuerID, made: date))
    }

    static func decodedRecord(_ data: Data) throws -> Record {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Record.self, from: data)
    }

    /// Where a payload asked for at `output` goes: the file itself when it names a zip, the usual
    /// name inside it when it names a folder, and the folder the command was run in when nothing is named.
    static func destination(for output: String?) -> URL {
        guard let output, !output.isEmpty else { return URL(fileURLWithPath: fileName) }
        let url = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
        return url.pathExtension.lowercased() == "zip" ? url : url.appending(path: fileName)
    }

    /// Writes the payload and returns where it is. A zip already there is replaced.
    @discardableResult
    static func write(_ key: SigningKey, to destination: URL) throws -> URL {
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appending(path: "axe-signing-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: work) }
        let folder = work.appending(path: folderName)
        try PrivateFiles.write(Data(key.privateKey.utf8), to: folder.appending(path: key.fileName))
        try PrivateFiles.write(try encodedRecord(of: key), to: folder.appending(path: recordName))
        try PrivateFiles.write(Data(setupScript(for: key).utf8), to: folder.appending(path: "setup.sh"))
        try PrivateFiles.write(Data(instructions(for: key).utf8), to: folder.appending(path: "INSTRUCTIONS.md"))

        let zip = work.appending(path: fileName)
        try run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--keepParent", folder.path, zip.path])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zip.path)
        let parent = destination.deletingLastPathComponent()
        guard manager.fileExists(atPath: parent.path) else {
            throw SigningProblem("There is no folder at \(parent.path).")
        }
        try? manager.removeItem(at: destination)
        do { try manager.moveItem(at: zip, to: destination) } catch {
            throw SigningProblem("Could not write \(destination.path).")
        }
        return destination
    }

    /// Reads the key out of a payload. Only the two files a payload names are taken out of the
    /// zip, by name and into a folder of their own, and only ordinary small files are read:
    /// nothing in a zip from elsewhere is run, followed or written anywhere else.
    static func read(_ zip: URL) throws -> SigningKey {
        let manager = FileManager.default
        guard manager.isReadableFile(atPath: zip.path) else { throw SigningProblem("There is no file at \(zip.path).") }
        let notPayload = SigningProblem("\(zip.lastPathComponent) is not a signing payload made by axe signing payload or AXe for Mac.")
        // A payload is a few kilobytes.
        guard let size = try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024 else { throw notPayload }
        let work = manager.temporaryDirectory.appending(path: "axe-signing-\(UUID().uuidString)")
        try PrivateFiles.makeFolder(work)
        defer { try? manager.removeItem(at: work) }
        do {
            try run("/usr/bin/unzip", ["-j", "-o", "-qq", zip.path, "\(folderName)/\(recordName)", "\(folderName)/AuthKey_*.p8", "-d", work.path])
        } catch { throw notPayload }
        func ordinary(_ file: URL) -> Data? {
            guard (try? manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType) == .typeRegular,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 else { return nil }
            return try? Data(contentsOf: file)
        }
        guard let data = ordinary(work.appending(path: recordName)), let record = try? decodedRecord(data) else { throw notPayload }
        guard record.schema <= Record.schema, record.kind == Record.appStoreConnectKey else {
            throw SigningProblem("\(zip.lastPathComponent) was made by a newer AXe than the axe on this Mac. Update axe here and import it again.")
        }
        guard (try? SigningKey.checked(keyID: record.keyID)) != nil,
              let text = ordinary(work.appending(path: "AuthKey_\(record.keyID).p8")) else { throw notPayload }
        return try SigningKey(keyID: record.keyID, issuerID: record.issuerID, privateKey: String(decoding: text, as: UTF8.self))
    }

    // MARK: As one line

    /// The environment variable a saved cloud environment hands the payload over in. Such an
    /// environment keeps secrets as single lines and gives them to every new machine it starts,
    /// which a zip attached to one chat cannot do.
    static let secretName = "AXE_SIGNING_PAYLOAD"

    /// A payload's record with the key itself in it.
    private struct Secret: Codable {
        var schema = Record.schema
        var kind = Record.appStoreConnectKey
        var keyID: String
        var issuerID: String
        var made: Date
        var privateKey: String
    }

    private struct SecretKind: Codable {
        var schema: Int
        var kind: String
    }

    /// The payload as one line of base64, to store as a secret.
    static func secret(for key: SigningKey, at date: Date = Date()) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Secret(keyID: key.keyID, issuerID: key.issuerID, made: date, privateKey: key.privateKey)).base64EncodedString()
    }

    /// Reads the key out of that line. A dashboard may have wrapped it or added a line end.
    static func read(secret text: String) throws -> SigningKey {
        let notPayload = SigningProblem("\(secretName) is not a signing payload. Make it with axe signing payload --secret, or Copy as Secret in AXe for Mac.")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard text.utf8.count <= 16 * 1024,
              let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), !data.isEmpty,
              let kind = try? decoder.decode(SecretKind.self, from: data) else { throw notPayload }
        guard kind.schema <= Record.schema, kind.kind == Record.appStoreConnectKey else {
            throw SigningProblem("\(secretName) was made by a newer AXe than the axe on this Mac. Update axe here and import it again.")
        }
        guard let secret = try? decoder.decode(Secret.self, from: data) else { throw notPayload }
        return try SigningKey(keyID: secret.keyID, issuerID: secret.issuerID, privateKey: secret.privateKey)
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SigningProblem("The payload could not be packed or unpacked.") }
    }

    /// For a Mac with no `axe`: puts the key where `axe signing import` would.
    static func setupScript(for key: SigningKey) -> String {
        """
        #!/bin/sh
        # Puts the App Store Connect key where the build finds it. Prints nothing secret.
        set -eu
        here="$(cd "$(dirname "$0")" && pwd)"
        mkdir -p "\(SigningImport.shellFolder)"
        chmod 700 "\(SigningImport.shellFolder)"
        cp "$here/\(key.fileName)" "$here/\(recordName)" "\(SigningImport.shellFolder)/"
        chmod 600 "\(SigningImport.shellFolder)/\(key.fileName)" "\(SigningImport.shellFolder)/\(recordName)"
        echo KEY-IN-PLACE

        """
    }

    /// What the agent reads. The steps and the build command are the ones proven on a cloud Mac
    /// that had no Apple account and no certificates.
    static func instructions(for key: SigningKey) -> String {
        let flags = SigningImport.xcodebuildFlags(keyID: key.keyID, issuerID: key.issuerID,
                                                  keyPath: "\"\(SigningImport.shellFolder)/\(key.fileName)\"")
        let build = stride(from: 0, to: flags.count, by: 2).map { flags[$0..<min($0 + 2, flags.count)].joined(separator: " ") }
        return """
        # Build, sign and install on my device from this Mac

        This folder holds an App Store Connect API key. Treat it as a secret: never print its
        contents, never commit it, and never copy it anywhere except where the steps below put it.

        ## 0. Put the key in place first

        If `axe signing --help` works on this Mac, run this with the path of the zip this folder
        came from. It puts the key in place and deletes the zip:

            axe signing import <path to \(fileName)>

        Otherwise run `sh setup.sh` from this folder. It prints `KEY-IN-PLACE`.

        Either way, then delete this unzipped folder, and the zip if it is still there. If either
        is inside a git repository, make sure it is not staged or committed.

        ## 1. Build, sign and install

        Build this repository's iOS app, signed for my physical device, and install it there.

        1. Run `xcrun devicectl list devices` and find my device. If it is not listed as
           connected, stop and tell me; do not continue.
        2. Find the app's project or workspace, its scheme, and its DEVELOPMENT_TEAM. If no team
           is set in the project and this Mac has `axe`, `axe signing xcodebuild-flags` prints the
           flags below with DEVELOPMENT_TEAM added: use those. Otherwise stop and ask me for the
           team ID.
        3. Build for the device with automatic signing:

               xcodebuild -project <project> -scheme <scheme> -destination "id=<device id>" -derivedDataPath build \\
        \(build.map { "         \($0)" }.joined(separator: " \\\n")) build

           Use `-workspace` instead of `-project` if there is a workspace.
        4. If signing fails with `errSecInternalComponent`, the keychain is locked. Create and
           unlock a build keychain, make it the default, and retry step 3 once:

               security create-keychain -p "" build.keychain
               security default-keychain -s build.keychain
               security unlock-keychain -p "" build.keychain
               security set-keychain-settings build.keychain

        5. Install and launch the built app from `build/Build/Products/Debug-iphoneos/`:

               xcrun devicectl device install app --device <device id> <path to .app>
               xcrun devicectl device process launch --device <device id> <bundle id>

        6. Report: whether the build signed, the name of the signing certificate used, the
           install and launch results, and the exact error text of anything that failed.
           Do not try other signing methods if this one fails.

        """
    }
}
