import Foundation
// Shared with the AXe Mirror app and both sides of the Developer VPN: this file is compiled into
// the Mac's `axe`, the Mac's VPN host, the app and its VPN extension.

// Someone building on the Mac is waiting for its owner's signing key (`MirrorSigning.swift`), and
// the owner's device may have AXe Mirror closed. The Developer VPN is the one connection that is
// still there then, so the Mac's side of it says so to the device's, which shows a notification:
// opening the app from it connects to the Mac, and the Mac asks its question there.
//
// Nothing about the key crosses the VPN, and nothing is allowed there. It only says: look.

/// Where a request for a signing key stands on the Mac, for the two programs there that read it:
/// `axe remote`, which passes it to the paired devices that are connected, and the VPN host.
public enum SigningRequestFile {
    /// A request not written again for this long was left by a command that has gone.
    public static let stale: TimeInterval = 8

    /// `~/.axe/signing-request`, beside where a key is kept. A copy of AXe given a folder of its
    /// own (`AXE_REMOTE_HOME`) keeps it there.
    public static func folder(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) -> URL {
        if let own = environment["AXE_REMOTE_HOME"], own.hasPrefix("/") {
            return URL(fileURLWithPath: own, isDirectory: true).appendingPathComponent("signing-request", isDirectory: true)
        }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".axe/signing-request", isDirectory: true)
    }

    public static func file(in folder: URL) -> URL { folder.appendingPathComponent("request.json") }

    /// Where `axe remote` says what it did with the request.
    public static func progressFile(in folder: URL) -> URL { folder.appendingPathComponent("progress.json") }

    private struct Written: Decodable {
        struct Request: Decodable { let id: String }
        let request: Request
        let asked: Date
    }

    private struct Taken: Decodable { let id: String }

    /// The ID of the request that stands now and that `axe remote` on this Mac has taken up, if
    /// there is one. Without `axe remote` there is nothing for the device's owner to answer, so
    /// nothing to send them to.
    public static func pendingID(in folder: URL = folder(), at date: Date = Date()) -> String? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file(in: folder)), let found = try? decoder.decode(Written.self, from: data),
              date.timeIntervalSince(found.asked) < stale, SigningNotice.isID(found.request.id),
              let progress = try? Data(contentsOf: progressFile(in: folder)),
              (try? decoder.decode(Taken.self, from: progress))?.id == found.request.id else { return nil }
        return found.request.id
    }
}

/// What the Mac's side of the Developer VPN tells the device's about a request, one datagram each.
public enum SigningNotice: Equatable, Sendable {
    /// Someone on the Mac of this name is waiting for the key.
    case asking(id: String, mac: String?)
    /// That request no longer stands: it was answered, or whoever made it stopped waiting.
    case over(id: String)

    private static let prefix = "axe-notice/1 "
    public static let maximumLength = 256
    /// The notification that says so. One identifier, so a new request replaces the last.
    public static let noticeIdentifier = "axe.signing-request"
    /// Where the notification carries the Mac's Developer VPN identity, for the app to open that Mac.
    public static let hostKey = "axe.vpnHost"

    static func isID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
    }

    public var datagram: Data {
        switch self {
        case .asking(let id, let mac):
            let name = (mac ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
            return Data((Self.prefix + "signing \(id) " + name.prefix(80)).trimmingCharacters(in: .whitespaces).utf8)
        case .over(let id):
            return Data((Self.prefix + "signing-over \(id)").utf8)
        }
    }

    public init?(datagram: Data) {
        guard datagram.count <= Self.maximumLength, let line = String(data: datagram, encoding: .utf8), line.hasPrefix(Self.prefix),
              line.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let parts = line.dropFirst(Self.prefix.count).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, Self.isID(parts[1]) else { return nil }
        switch parts[0] {
        case "signing":
            let name = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespaces) : ""
            self = .asking(id: parts[1], mac: name.isEmpty ? nil : name)
        case "signing-over" where parts.count == 2:
            self = .over(id: parts[1])
        default:
            return nil
        }
    }

    /// Whether the app, while it is in front, has iOS show the notification as a banner. Not
    /// while the Mac's question is already on its screen.
    public static func bannerInFront(identifier: String, questionOnScreen: Bool) -> Bool {
        identifier == noticeIdentifier && !questionOnScreen
    }
}
