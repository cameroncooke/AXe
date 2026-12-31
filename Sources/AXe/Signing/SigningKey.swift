import Foundation

/// An App Store Connect API key: what `xcodebuild` signs in to Apple with, so a Mac that has no
/// Apple account in Xcode, such as a cloud agent's, can sign a build for the owner's devices.
///
/// AXe keeps one for its owner and hands it to an agent's Mac as a payload (`SigningPayload`).
/// Whoever holds it can manage the team's signing, so nothing here prints the private part.
struct SigningKey: Equatable, Sendable {
    /// The ten letters and digits App Store Connect lists the key by, as in `AuthKey_<id>.p8`.
    var keyID: String
    /// The team's issuer ID, a UUID shown above the list of keys in App Store Connect.
    var issuerID: String
    /// The text of the `.p8` file Apple lets its owner download once.
    var privateKey: String

    /// The name App Store Connect gives the file, which `xcodebuild` does not need but people know.
    var fileName: String { "AuthKey_\(keyID).p8" }

    init(keyID: String, issuerID: String, privateKey: String) throws {
        self.keyID = try Self.checked(keyID: keyID)
        self.issuerID = try Self.checked(issuerID: issuerID)
        self.privateKey = try Self.checked(privateKey: privateKey)
    }

    /// Reads a downloaded key. The key ID is taken from the file's name when none is given.
    init(file: URL, keyID: String?, issuerID: String) throws {
        // A .p8 is a few hundred bytes: anything large is some other file.
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw SigningProblem("There is no file at \(file.path).")
        }
        guard size <= MirrorSigningKey.largestFile, let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw SigningProblem("\(file.lastPathComponent) is not an App Store Connect key. Use the AuthKey .p8 file downloaded from App Store Connect.")
        }
        guard let id = keyID ?? Self.keyID(fromFileNamed: file.lastPathComponent) else {
            throw SigningProblem("The key's ID is not in the file's name. Give the key ID as App Store Connect lists it.")
        }
        try self.init(keyID: id, issuerID: issuerID, privateKey: text)
    }

    /// The rules for the three parts are the ones a paired device checks a key by before it
    /// sends one (`MirrorSigningKey`), so a key either side takes is one the other would.
    static func keyID(fromFileNamed name: String) -> String? { MirrorSigningKey.keyID(fromFileNamed: name) }

    static func checked(keyID: String) throws -> String { try told { try MirrorSigningKey.checked(keyID: keyID) } }
    static func checked(issuerID: String) throws -> String { try told { try MirrorSigningKey.checked(issuerID: issuerID) } }
    static func checked(privateKey: String) throws -> String { try told { try MirrorSigningKey.checked(privateKey: privateKey) } }

    private static func told(_ check: () throws -> String) throws -> String {
        do { return try check() } catch let problem as MirrorSigningProblem { throw SigningProblem(problem.message) }
    }

    /// A key a paired device sent, which has been checked already.
    init(_ key: MirrorSigningKey) {
        keyID = key.keyID
        issuerID = key.issuerID
        privateKey = key.privateKey
    }
}

/// What went wrong with a signing key, in words for the person who asked.
struct SigningProblem: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
