import Foundation
import Security

/// A key AXe holds, without its private part: what can be shown and listed.
struct SigningKeySummary: Codable, Equatable, Sendable {
    var keyID: String
    var issuerID: String
    /// When AXe was given it.
    var added: Date?
}

/// Where the owner's signing key is kept between the day it is added and each time it is packed
/// for an agent. One key is kept: adding another replaces it.
protocol SigningKeyKeeping: Sendable {
    /// Where it is kept, as the owner knows the place: "your Keychain".
    var place: String { get }
    func save(_ key: SigningKey) throws
    /// The key that is kept, without reading its private part.
    func summary() throws -> SigningKeySummary?
    func load() throws -> SigningKey?
    /// False when there was none to remove.
    func remove() throws -> Bool
}

enum SigningKeys {
    /// The owner's login Keychain. A copy of AXe given a folder of its own (`AXE_REMOTE_HOME`: a
    /// test, or a second copy of the app) keeps the key in that folder instead and never touches
    /// the user's Keychain.
    static var kept: any SigningKeyKeeping {
        if let home = RemoteHome.override { return FileSigningKeys(folder: home.appending(path: "signing-kept")) }
        return KeychainSigningKeys()
    }
}

/// The login Keychain, as a generic password. The key's two IDs are attributes, which are read
/// without the private part and so without macOS asking; the private part is the password.
struct KeychainSigningKeys: SigningKeyKeeping {
    var service = "com.cameroncooke.axe.signing-key"
    var place: String { "your Keychain" }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    func save(_ key: SigningKey) throws {
        _ = try remove()
        var item = query
        item[kSecAttrAccount as String] = key.keyID
        item[kSecAttrComment as String] = key.issuerID
        item[kSecAttrLabel as String] = "AXe signing key \(key.keyID)"
        item[kSecAttrDescription as String] = "App Store Connect API key"
        item[kSecValueData as String] = Data(key.privateKey.utf8)
        try check(SecItemAdd(item as CFDictionary, nil), doing: "save the key in")
    }

    func summary() throws -> SigningKeySummary? {
        var wanted = query
        wanted[kSecReturnAttributes as String] = true
        wanted[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(wanted as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        try check(status, doing: "read")
        guard let attributes = found as? [String: Any], let keyID = attributes[kSecAttrAccount as String] as? String,
              let issuerID = attributes[kSecAttrComment as String] as? String else { return nil }
        return SigningKeySummary(keyID: keyID, issuerID: issuerID, added: attributes[kSecAttrCreationDate as String] as? Date)
    }

    func load() throws -> SigningKey? {
        guard let summary = try summary() else { return nil }
        var wanted = query
        wanted[kSecAttrAccount as String] = summary.keyID
        wanted[kSecReturnData as String] = true
        wanted[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        try check(SecItemCopyMatching(wanted as CFDictionary, &found), doing: "read the key from")
        guard let data = found as? Data else { return nil }
        return try SigningKey(keyID: summary.keyID, issuerID: summary.issuerID, privateKey: String(decoding: data, as: UTF8.self))
    }

    func remove() throws -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return false }
        try check(status, doing: "remove the key from")
        return true
    }

    private func check(_ status: OSStatus, doing what: String) throws {
        guard status != errSecSuccess else { return }
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            throw SigningProblem("macOS did not let axe \(what) your Keychain. Allow it when macOS asks, and run the command again.")
        case errSecInteractionNotAllowed, errSecNoDefaultKeychain, errSecNotAvailable:
            throw SigningProblem("axe could not \(what) your Keychain: it is locked or there is none in this session. Unlock it, or run the command at the Mac itself.")
        default:
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw SigningProblem("axe could not \(what) your Keychain: \(reason).")
        }
    }
}

/// A folder only its owner can read, for a copy of AXe that keeps everything in a folder of its own.
struct FileSigningKeys: SigningKeyKeeping {
    let folder: URL
    var place: String { "this copy of AXe's own folder" }

    private struct Record: Codable {
        var keyID: String
        var issuerID: String
        var added: Date
        var privateKey: String
    }

    private var file: URL { folder.appending(path: "key.json") }

    private func record() throws -> Record? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Record.self, from: data)
    }

    func save(_ key: SigningKey) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Record(keyID: key.keyID, issuerID: key.issuerID, added: Date(), privateKey: key.privateKey))
        try PrivateFiles.write(data, to: file)
    }

    func summary() throws -> SigningKeySummary? {
        try record().map { SigningKeySummary(keyID: $0.keyID, issuerID: $0.issuerID, added: $0.added) }
    }

    func load() throws -> SigningKey? {
        try record().map { try SigningKey(keyID: $0.keyID, issuerID: $0.issuerID, privateKey: $0.privateKey) }
    }

    func remove() throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        try FileManager.default.removeItem(at: file)
        return true
    }
}

/// Files with a secret in them: made readable by their owner alone before anything is written.
enum PrivateFiles {
    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    static func write(_ data: Data, to file: URL) throws {
        try makeFolder(file.deletingLastPathComponent())
        let manager = FileManager.default
        try? manager.removeItem(at: file)
        guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SigningProblem("Could not write \(file.path).")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }
}
