import Foundation

// First-time Xcode pairing and device discovery over the Developer VPN: what the Mac and the
// device say to each other about it. Apple's own services do the pairing and check its code;
// none of that is here. This file has no dependencies, so the Mac's bridge, the device's VPN
// extension and the tests all compile the same one.

public enum DeveloperPairingFailure: Error, Equatable {
    case invalidDescriptor, invalidRecord
}

/// Checks the length-prefixed strings of a Bonjour TXT record, and gives each one.
func bonjourTXTFields(_ txt: Data) -> [Data]? {
    var fields: [Data] = []
    var offset = txt.startIndex
    while offset < txt.endIndex {
        let count = Int(txt[offset])
        offset += 1
        guard offset + count <= txt.endIndex else { return nil }
        fields.append(txt[offset..<(offset + count)])
        offset += count
    }
    return fields
}

/// How a Mac that can be paired with describes itself: the name, type and TXT record of the
/// advert Apple's pairing service publishes on that Mac, unchanged. The device publishes the
/// same on itself, so its own Settings lists the Mac.
public struct PairingDescriptor: Codable, Equatable, Sendable {
    public static let serviceType = "_remotepairing-pairable-host._tcp"
    public static let maximumLength = 8192

    public let name: String
    public let type: String
    public let txt: Data

    public init(name: String, type: String = PairingDescriptor.serviceType, txt: Data) {
        self.name = name
        self.type = type
        self.txt = txt
    }

    public func validate() throws {
        guard (1...63).contains(name.utf8.count), !name.utf8.contains(0),
              type == Self.serviceType || type == Self.serviceType + ".",
              !txt.isEmpty, txt.count <= 4096, bonjourTXTFields(txt) != nil
        else { throw DeveloperPairingFailure.invalidDescriptor }
    }

    /// The Mac's name as its advert gives it, for a person to read.
    public var hostName: String? {
        for field in bonjourTXTFields(txt) ?? [] {
            guard let text = String(data: field, encoding: .utf8), text.hasPrefix("name=") else { continue }
            let name = String(text.dropFirst("name=".count))
            return name.isEmpty ? nil : name
        }
        return nil
    }

    /// As it is sent: four bytes of length, then JSON.
    public func framed() throws -> Data {
        try validate()
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.maximumLength else { throw DeveloperPairingFailure.invalidDescriptor }
        let size = UInt32(bytes.count)
        return Data([UInt8(size >> 24), UInt8(truncatingIfNeeded: size >> 16),
                     UInt8(truncatingIfNeeded: size >> 8), UInt8(truncatingIfNeeded: size)]) + bytes
    }

    /// The length the four bytes before a descriptor give.
    public static func length(header: Data) throws -> Int {
        guard header.count == 4 else { throw DeveloperPairingFailure.invalidDescriptor }
        let count = header.reduce(0) { $0 * 256 + Int($1) }
        guard (1...maximumLength).contains(count) else { throw DeveloperPairingFailure.invalidDescriptor }
        return count
    }

    public static func decode(_ bytes: Data) throws -> PairingDescriptor {
        guard bytes.count <= maximumLength,
              let descriptor = try? JSONDecoder().decode(PairingDescriptor.self, from: bytes)
        else { throw DeveloperPairingFailure.invalidDescriptor }
        try descriptor.validate()
        return descriptor
    }
}

/// The Mac's answer when a device asks whether it can be paired with.
public enum PairingOfferReply: UInt8, Sendable {
    /// Xcode on the Mac already trusts this device, or has since it asked: nothing to do.
    case notNeeded = 0
    /// A descriptor follows.
    case offered = 1
    /// The Mac could not start pairing. Asking again later may work.
    case unavailable = 2
}

/// What the Mac tells the device while a pairing is under way, a line at a time.
public enum PairingEvent: Equatable, Sendable {
    /// The code to type on the device, which Apple's pairing service on the Mac made.
    case code(String)
    case paired
    case failed

    public static let maximumLineLength = 64

    public var line: String {
        switch self {
        case .code(let code): "code \(code)"
        case .paired: "paired"
        case .failed: "failed"
        }
    }

    public init?(line: String) {
        switch line {
        case "paired": self = .paired
        case "failed": self = .failed
        default:
            guard line.hasPrefix("code "), let code = Self.code(String(line.dropFirst("code ".count))) else { return nil }
            self = .code(code)
        }
    }

    /// A pairing code as Apple's service gives it: digits and nothing else.
    public static func code(_ text: String) -> String? {
        (4...12).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) } ? text : nil
    }

    /// The notification that carries the code. One identifier, so a new code replaces the last.
    public static let noticeIdentifier = "axe.pairing-code"

    /// Whether the app, while it is on screen, has iOS show a notification as a banner. iOS shows
    /// none for an app that is in front unless the app says so, and the app is in front when it
    /// sits beside Settings in split view or was opened again to look for the code. A code that
    /// is already on the app's screen needs no banner over it.
    public static func bannerInFront(identifier: String, codeOnScreen: Bool) -> Bool {
        identifier == noticeIdentifier && !codeOnScreen
    }

    /// "123 456": six digits are read and typed in two halves.
    public static func spaced(_ code: String) -> String {
        code.count == 6 ? code.prefix(3) + " " + code.suffix(3) : code
    }
}

/// The device's own public Bonjour record for Xcode, carried unchanged over its authenticated
/// VPN, so a Mac that has never shared a network with the device can find it.
public struct DeviceDiscoveryRecord: Codable, Equatable, Sendable {
    public static let prefix = Data("axe-device/1 ".utf8)
    public static let maximumDatagramLength = 512

    public let name: String
    public let port: UInt16
    public let txt: Data

    public init(name: String, port: UInt16, txt: Data) {
        self.name = name
        self.port = port
        self.txt = txt
    }

    private struct Field: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// These three fields and no other: a record says where a device is, and nothing more.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        guard fields.allKeys.count == 3 else { throw DeveloperPairingFailure.invalidRecord }
        name = try fields.decode(String.self, forKey: Field("name"))
        port = try fields.decode(UInt16.self, forKey: Field("port"))
        txt = try fields.decode(Data.self, forKey: Field("txt"))
    }

    public func validate() throws {
        guard UUID(uuidString: name)?.uuidString == name, port >= 49152,
              !txt.isEmpty, txt.count <= 384, let raw = bonjourTXTFields(txt)
        else { throw DeveloperPairingFailure.invalidRecord }
        var fields: [String: String] = [:]
        var seen: Set<String> = []
        for bytes in raw {
            guard !bytes.isEmpty, let field = String(data: bytes, encoding: .utf8),
                  let equals = field.firstIndex(of: "=") else { throw DeveloperPairingFailure.invalidRecord }
            let key = String(field[..<equals])
            let value = String(field[field.index(after: equals)...])
            // Letters and digits, and in a value what Base64 and a version number add. A field
            // is there once, however it is spelt; the three that are read are spelt as Apple does.
            guard !key.isEmpty, key.utf8.allSatisfy({ Self.isLetterOrNumber($0) }),
                  value.utf8.allSatisfy({ Self.isLetterOrNumber($0) || [43, 47, 61, 46, 95, 45].contains($0) }),
                  seen.insert(key.lowercased()).inserted else { throw DeveloperPairingFailure.invalidRecord }
            fields[key] = value
        }
        guard fields["identifier"] == name, fields["authTag"]?.isEmpty == false,
              let version = fields["ver"], !version.isEmpty, version.utf8.allSatisfy({ (48...57).contains($0) })
        else { throw DeveloperPairingFailure.invalidRecord }
    }

    public func datagram() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = Self.prefix + (try encoder.encode(self))
        guard bytes.count <= Self.maximumDatagramLength else { throw DeveloperPairingFailure.invalidRecord }
        return bytes
    }

    public static func decode(_ bytes: Data) throws -> DeviceDiscoveryRecord {
        guard bytes.count <= maximumDatagramLength, bytes.starts(with: prefix),
              let record = try? JSONDecoder().decode(DeviceDiscoveryRecord.self, from: bytes.dropFirst(prefix.count))
        else { throw DeveloperPairingFailure.invalidRecord }
        try record.validate()
        return record
    }

    private static func isLetterOrNumber(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
