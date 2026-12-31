import Foundation
import MirrorProtocol
import Security

/// The owner's App Store Connect key as this device keeps it, to hand to the Macs it is paired
/// with (`MirrorSigning.swift`).
public struct KeptSigningKey: Codable, Equatable, Sendable {
    public var key: MirrorSigningKey
    /// When this device was given it.
    public var added: Date
    /// The team it was made for, when this device made it by signing in to Apple
    /// (`AppleKeys`). Nil for a key added by hand.
    public var madeFor: String?

    public init(key: MirrorSigningKey, added: Date = Date(), madeFor: String? = nil) {
        self.key = key
        self.added = added
        self.madeFor = madeFor
    }
}

/// Where the key is kept. A platform that keeps one sets `MirrorPlatform.signingKeys`; without
/// it the app has no Signing at all, which is a Mac viewer and a test.
public protocol SigningKeyBox: AnyObject {
    func load() -> KeptSigningKey?
    func save(_ key: KeptSigningKey) throws
    func remove()
}

/// The device's Keychain: readable only while the device is unlocked, never backed up and never
/// moved to another device. The key is sent while the app is open, so that is always enough.
public final class KeychainSigningKeyBox: SigningKeyBox {
    private let query: [String: Any]

    public init(service: String = "com.cameroncooke.axemirror.signing-key") {
        query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "key"]
    }

    public func load() -> KeptSigningKey? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(KeptSigningKey.self, from: data)
    }

    public func save(_ key: KeptSigningKey) throws {
        let data = try JSONEncoder().encode(key)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw MirrorSigningProblem("The key could not be saved on this device.")
        }
    }

    public func remove() { SecItemDelete(query as CFDictionary) }
}

/// A key kept for as long as the app runs: tests, and pictures of the app with a key in it.
public final class MemorySigningKeyBox: SigningKeyBox {
    private var kept: KeptSigningKey?
    public init(_ kept: KeptSigningKey? = nil) { self.kept = kept }
    public func load() -> KeptSigningKey? { kept }
    public func save(_ key: KeptSigningKey) throws { kept = key }
    public func remove() { kept = nil }
}

/// What this device sends a Mac about signing.
public enum SigningSend: Equatable, Sendable {
    case key(MirrorSigningKey)
    case removal(MirrorSigningRemoval)
}

/// How signing stands with one Mac, for its row and its screen.
public enum SigningStanding: Equatable, Sendable {
    /// The Mac's AXe has no Signing, and why (`MirrorGap`).
    case unavailable(String, needsUpdate: Bool)
    /// This device keeps no key, and the Mac has none either.
    case noKey
    /// This device keeps no key; the Mac was given one another way.
    case macHasOwn(String)
    /// This Mac is not to sign.
    case off
    /// The key is on its way, or the Mac has not yet said what it has.
    case settingUp
    /// The Mac has this device's key.
    case ready
    /// The Mac did not keep the key, and why.
    case failed(String)

    /// A few words for a row.
    public var words: String {
        switch self {
        case .unavailable(_, let needsUpdate): needsUpdate ? "Older AXe. Update it there." : "Not available"
        case .noKey, .off: "Off"
        case .macHasOwn: "Has its own key"
        case .settingUp: "Setting up…"
        case .ready: "Ready"
        case .failed: "Needs attention"
        }
    }
}
