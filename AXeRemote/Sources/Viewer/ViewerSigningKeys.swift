import Foundation
import MirrorCore
import MirrorProtocol

/// The key this Mac hands to another Mac that asks to sign with it: the one `axe` keeps in this
/// Mac's Keychain, made or added in Settings, Signing. AXe for Mac keeps no key of its own.
///
/// Which key it is comes from what Settings last read (`axe signing status`), which does not
/// read the key itself. The key is read only at the moment it is sent, after its owner allowed
/// it, and by `axe`, which is what the Keychain lets read it.
final class ViewerSigningKeys: SigningKeyBox {
    /// The copy of `axe` in use: Settings can change it.
    var axe: URL
    /// Which key `axe` keeps, as last read.
    var kept: SigningKeySummary?

    init(axe: URL) {
        self.axe = axe
    }

    func summary() -> SigningKeySummary? { kept }

    func load() -> KeptSigningKey? {
        guard let kept, let key = Self.read(with: axe) else { return nil }
        return KeptSigningKey(key: key, added: kept.added)
    }

    /// The key is kept and removed in Settings, Signing, by `axe`.
    func save(_ key: KeptSigningKey) throws {}
    func remove() {}

    private struct Printed: Decodable { let value: String }
    private struct Packed: Decodable {
        let keyID: String
        let issuerID: String
        let privateKey: String
    }

    /// Asks `axe` for the key as the one line it makes for a saved cloud environment, and reads
    /// the key out of it. Nil when there is none, or `axe` is too old to say.
    static func read(with axe: URL) -> MirrorSigningKey? {
        let process = Process()
        process.executableURL = axe
        process.arguments = ["signing", "payload", "--secret", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        guard (try? process.run()) != nil else { return nil }
        let printed = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return key(inSecretPrinted: printed)
    }

    static func key(inSecretPrinted printed: Data) -> MirrorSigningKey? {
        guard let line = try? JSONDecoder().decode(Printed.self, from: printed),
              let packed = Data(base64Encoded: line.value, options: .ignoreUnknownCharacters),
              let found = try? JSONDecoder().decode(Packed.self, from: packed) else { return nil }
        return try? MirrorSigningKey(keyID: found.keyID, issuerID: found.issuerID, privateKey: found.privateKey)
    }
}
