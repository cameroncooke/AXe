import CryptoKit
import Foundation
import Security

enum AgentIdentity {
    private enum IdentityError: LocalizedError {
        case invalidGroup
        case invalidKey
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalidGroup:
                return String(localized: "The shared Keychain group is missing.")
            case .invalidKey:
                return String(localized: "The saved device key is invalid.")
            case .keychain(let code):
                return String(localized: "Cannot access the device key. Keychain error \(String(code)).")
            }
        }
    }

    static func loadOrCreate() throws -> Data {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AXeKeychainGroup") as? String,
              !group.isEmpty else { throw IdentityError.invalidGroup }

        // The Security framework requires heterogeneous attributes for Keychain queries.
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "com.cameroncooke.axevpnagent",
            kSecAttrAccount as String: "device-identity"
        ]
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        var code = SecItemCopyMatching(query as CFDictionary, &result)
        if code == errSecItemNotFound {
            let secret = Curve25519.Signing.PrivateKey().rawRepresentation
            var attributes = item
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            attributes[kSecValueData as String] = secret
            code = SecItemAdd(attributes as CFDictionary, nil)
            if code == errSecSuccess { return secret }
            // The app and its tunnel can both start before the first key is saved.
            if code == errSecDuplicateItem {
                code = SecItemCopyMatching(query as CFDictionary, &result)
            }
        }
        guard code == errSecSuccess else { throw IdentityError.keychain(code) }
        guard let secret = result as? Data, secret.count == 32 else { throw IdentityError.invalidKey }
        return secret
    }
}
