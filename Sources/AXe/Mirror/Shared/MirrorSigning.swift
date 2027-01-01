import CryptoKit
import Foundation
// Shared with the AXe Mirror app: this file is compiled into the Mac's `axe` and into the viewer.

// Signing for a Mac that has no Apple account in Xcode, such as a cloud agent's. Its owner may
// have nothing but a phone, so the phone keeps their App Store Connect API key and hands it to
// each Mac it is paired with: `xcodebuild` on that Mac then signs in to Apple with it and signs
// builds for the owner's devices (`axe signing xcodebuild-flags`).
//
// The key travels on the control stream, which is encrypted to the paired Mac and to nothing
// between, a relay included. The viewer asks what the Mac has (`signingAsk`), and sends the key
// (`signingKey`) or takes back one it sent before (`signingRemove`); the Mac answers each with
// what it then has (`signingState`), never with the key itself.
//
// A Mac never gets the key unasked. Whoever builds on it asks for it (`axe signing request`), the
// Mac says so in its state (`MirrorSigningState.request`), which it also sends unasked the moment
// a request is made, and the device's owner is shown who is asking and allows it or does not
// (`signingDecline`). The owner can say of one Mac that it need not ask.

extension MirrorMessage {
    /// Viewer to host: which signing key does this Mac have? No payload.
    public static let signingAsk: UInt8 = 62
    /// Host to viewer: the answer, and the answer to each of the two below, a `MirrorSigningState` (JSON).
    public static let signingState: UInt8 = 63
    /// Viewer to host: sign with this key, a `MirrorSigningKey` (JSON). It replaces one the Mac has.
    public static let signingKey: UInt8 = 64
    /// Viewer to host: stop signing with the key of this ID, a `MirrorSigningRemoval` (JSON). A Mac
    /// that has another key, or none, keeps what it has.
    public static let signingRemove: UInt8 = 65
    /// Viewer to host: its owner will not hand the key over for this request, a
    /// `MirrorSigningDecline` (JSON). Whoever asked on the Mac is told, and stops waiting.
    public static let signingDecline: UInt8 = 66
}

/// An App Store Connect API key, checked: whoever holds one of these holds something
/// `xcodebuild` will take. Decoding checks it too, so a key from the other side is never taken on trust.
public struct MirrorSigningKey: Codable, Equatable, Sendable {
    /// The letters and digits App Store Connect lists the key by, as in `AuthKey_<id>.p8`.
    public let keyID: String
    /// The team's issuer ID, a UUID shown above the list of keys in App Store Connect.
    public let issuerID: String
    /// The text of the `.p8` file Apple lets its owner download once.
    public let privateKey: String

    public init(keyID: String, issuerID: String, privateKey: String) throws {
        self.keyID = try Self.checked(keyID: keyID)
        self.issuerID = try Self.checked(issuerID: issuerID)
        self.privateKey = try Self.checked(privateKey: privateKey)
    }

    private enum CodingKeys: String, CodingKey { case keyID, issuerID, privateKey }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(keyID: values.decode(String.self, forKey: .keyID), issuerID: values.decode(String.self, forKey: .issuerID),
                      privateKey: values.decode(String.self, forKey: .privateKey))
    }

    /// A `.p8` is a few hundred bytes: anything large is some other file.
    public static let largestFile = 16 * 1024

    /// `ABC123DEFG` from `AuthKey_ABC123DEFG.p8`, the name App Store Connect downloads a key under.
    public static func keyID(fromFileNamed name: String) -> String? {
        guard name.hasPrefix("AuthKey_"), name.hasSuffix(".p8") else { return nil }
        let id = String(name.dropFirst("AuthKey_".count).dropLast(".p8".count))
        return (try? checked(keyID: id)) == nil ? nil : id
    }

    public static func checked(keyID: String) throws -> String {
        let id = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.range(of: #"^[A-Za-z0-9]{6,20}$"#, options: .regularExpression) != nil else {
            throw MirrorSigningProblem("A key ID is the short run of letters and digits App Store Connect lists the key by, such as 2X9R4HXF34.")
        }
        return id
    }

    public static func checked(issuerID: String) throws -> String {
        let id = issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: id) != nil else {
            throw MirrorSigningProblem("An issuer ID looks like 57246542-96fe-1a63-e053-0824d011072a. It is shown above the list of team keys in App Store Connect.")
        }
        return id.lowercased()
    }

    public static func checked(privateKey: String) throws -> String {
        let text = privateKey.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        // App Store Connect keys are P-256 keys in PKCS#8, which is what this takes and nothing else.
        guard text.utf8.count <= largestFile, text.hasPrefix("-----BEGIN PRIVATE KEY-----"),
              (try? P256.Signing.PrivateKey(pemRepresentation: text)) != nil else {
            throw MirrorSigningProblem("That is not an App Store Connect key. Use the AuthKey .p8 file downloaded from App Store Connect.")
        }
        return text
    }

    /// The key's ID as a screen shows it, `2X9R••••34`: enough to tell which key it is in App Store
    /// Connect, on a screen others may see. The Mac and the device show it the same way.
    public static func short(_ keyID: String) -> String {
        keyID.count > 6 ? keyID.prefix(4) + "••••" + keyID.suffix(2) : keyID
    }
}

/// What is wrong with a signing key, in words for the person who gave it.
public struct MirrorSigningProblem: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The signing key a Mac has, without its private part. Both IDs are nil when it has none.
public struct MirrorSigningState: Codable, Equatable, Sendable {
    public var keyID: String?
    public var issuerID: String?
    /// Why the key just sent was not kept, when it was not.
    public var problem: String?
    /// Someone building on the Mac is waiting for a key: the device's owner is asked for theirs.
    public var request: MirrorSigningRequest?

    public init(keyID: String? = nil, issuerID: String? = nil, problem: String? = nil, request: MirrorSigningRequest? = nil) {
        self.keyID = keyID
        self.issuerID = issuerID
        self.problem = problem
        self.request = request
    }
}

/// A Mac asking its paired devices for their owner's signing key, on behalf of whoever is
/// building there: an agent, most often.
public struct MirrorSigningRequest: Codable, Equatable, Sendable {
    /// Tells one request from the next: an answer names the request it answers.
    public var id: String
    /// What the key is wanted for, in the words of whoever asked. They are an agent's words and
    /// are shown as such: one line, and no longer than `longestNote`.
    public var note: String?

    public static let longestNote = 120

    public init(id: String = UUID().uuidString, note: String? = nil) {
        self.id = id
        self.note = Self.tidied(note)
    }

    private enum CodingKeys: String, CodingKey { case id, note }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = String(try values.decode(String.self, forKey: .id).prefix(64))
        note = Self.tidied(try values.decodeIfPresent(String.self, forKey: .note))
    }

    /// One line of plain text, cut to length; nil when nothing is left of it.
    public static func tidied(_ note: String?) -> String? {
        guard let note else { return nil }
        let line = note.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }
            .joined().split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > longestNote ? line.prefix(longestNote - 1) + "…" : line
    }
}

/// The owner's "not now" to a request.
public struct MirrorSigningDecline: Codable, Equatable, Sendable {
    public var id: String
    public init(id: String) { self.id = id }
}

/// Which key to stop signing with.
public struct MirrorSigningRemoval: Codable, Equatable, Sendable {
    public var keyID: String
    public init(keyID: String) { self.keyID = keyID }
}

/// What a viewer that keeps a signing key does about a Mac that has just said what it has.
///
/// The viewer only ever takes back a key it sent itself: a Mac given another key by another
/// route (a payload from AXe for Mac, `axe signing import`) keeps it unless its owner asks this
/// viewer to sign there, when the viewer's key replaces it.
public enum MirrorSigningStep: Equatable, Sendable {
    /// Nothing to do: the Mac has what it should.
    case none
    /// Send the key this viewer keeps.
    case send
    /// Take back the key of this ID, which this viewer sent before.
    case takeBack(String)

    /// - Parameters:
    ///   - kept: the ID of the key this viewer keeps, if it keeps one.
    ///   - wanted: whether this Mac is to sign with it.
    ///   - sent: the ID of the key this viewer last sent this Mac, if it sent one.
    ///   - mac: what the Mac says it has.
    ///   - tried: a key was already sent on this connection and the Mac did not keep it. It is
    ///     not sent again, or a Mac that cannot keep one would be sent it for ever.
    public static func decide(kept: String?, wanted: Bool, sent: String?, mac: MirrorSigningState, tried: Bool = false) -> MirrorSigningStep {
        if let kept, wanted {
            return mac.keyID == kept || tried ? .none : .send
        }
        if let sent, mac.keyID == sent { return .takeBack(sent) }
        return .none
    }
}
