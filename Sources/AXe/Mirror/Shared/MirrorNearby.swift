import Foundation
import Network
// Shared with the AXe Mirror app and AXe for Mac: this file is compiled into the Mac's `axe` and into the viewers.

/// Finding a Mac on the same network to pair with.
///
/// A Mac whose server is on says so on the local network (Bonjour, `serviceType`), under its own
/// name. A device that is looking lists the Macs it hears. That is all the network is trusted
/// with: a name. Nothing is paired by being found. Choosing a Mac only asks it (`Knock`), with the
/// device's name; a Mac with the AXe app open then shows a pairing code on its own screen, and
/// typing that code is what pairs, exactly as it does for a Mac found no other way. A Mac that
/// runs `axe` alone is listed too, and answers that it shows nothing: the code comes from
/// `axe remote pair`.
///
/// One Mac says so once. Two adverts under one name (the server's and an app's) reach the network
/// as "Studio" and "Studio (2)" (tried 19 December 2026), so the server is the one that speaks, and
/// it passes what it hears on to the app.
public enum MirrorNearby {
    public static let serviceType = "_axe-remote._tcp"
    /// A device's name is shown on the Mac's screen, so it is kept short and to one line.
    public static let longestName = 60
    /// The longest message either side reads: a name and a few bytes of JSON.
    public static let longestMessage = 512

    /// What a device sends the Mac it chose: who is asking.
    public struct Knock: Codable, Equatable, Sendable {
        public var name: String
        public init(name: String) { self.name = name }
    }

    /// What the Mac says back: whether a code is now on its screen.
    public struct Answer: Codable, Equatable, Sendable {
        public var shown: Bool
        public init(shown: Bool) { self.shown = shown }
    }

    /// One message: JSON on a line of its own.
    public static func line<Message: Encodable>(_ message: Message) -> Data {
        ((try? JSONEncoder().encode(message)) ?? Data()) + Data([0x0A])
    }

    /// The knock in what a connection sent, or nil for anything else. The name came from a stranger
    /// on the network and goes on screen: it is cut to one short line of ordinary characters, and a
    /// knock with no name left is no knock.
    public static func knock(in data: Data) -> Knock? {
        guard data.count <= longestMessage, let line = data.split(separator: 0x0A).first,
              let knock = try? JSONDecoder().decode(Knock.self, from: Data(line)) else { return nil }
        let name = tidy(knock.name)
        return name.isEmpty ? nil : Knock(name: name)
    }

    public static func answer(in data: Data) -> Answer? {
        guard data.count <= longestMessage, let line = data.split(separator: 0x0A).first else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: Data(line))
    }

    /// A name fit to show: no line breaks or control characters, no run of spaces, not too long.
    public static func tidy(_ name: String) -> String {
        let plain = name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        let words = plain.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(words.prefix(longestName))
    }
}

/// Says on the local network that this Mac can be paired with, and hears the devices that ask.
/// A device that asks is passed to `onKnock` by name, which says whether a code is now being shown
/// for it, and the device is told that. Nothing a device sends does more.
public final class MirrorNearbyAdvert: @unchecked Sendable {
    private let name: String
    private let onKnock: @Sendable (String) -> Bool
    private let queue = DispatchQueue(label: "axe.nearby.advert")
    private var listener: NWListener?
    private var open = 0
    private var lastKnock = Date.distantPast
    private var lastAnswer = false
    /// Called with what went wrong if the advert could not be put up, for a log.
    public var onFailure: (@Sendable (String) -> Void)?

    /// A device asking again and again is passed on once in this long, and told the same again.
    private static let leastGap: TimeInterval = 5
    private static let mostConnections = 8

    public init(name: String, onKnock: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.name = name
        self.onKnock = onKnock
    }

    public func start() {
        queue.async { [self] in
            guard listener == nil, let listener = try? NWListener(using: .tcp) else { return }
            listener.service = NWListener.Service(name: name, type: MirrorNearby.serviceType)
            listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state { self?.onFailure?("\(error)") }
                if case .waiting(let error) = state { self?.onFailure?("\(error)") }
            }
            listener.start(queue: queue)
            self.listener = listener
        }
    }

    public func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
        }
    }

    private func take(_ connection: NWConnection) {
        guard open < Self.mostConnections else { connection.cancel(); return }
        open += 1
        var finished = false
        let finish = { [weak self] in
            guard let self, !finished else { return }
            finished = true
            self.open -= 1
            connection.cancel()
        }
        connection.start(queue: queue)
        // A device that connects and says nothing is not kept waiting on.
        queue.asyncAfter(deadline: .now() + 5, execute: finish)
        connection.receive(minimumIncompleteLength: 1, maximumLength: MirrorNearby.longestMessage) { [weak self] data, _, _, _ in
            guard let self, !finished, let knock = MirrorNearby.knock(in: data ?? Data()) else { finish(); return }
            if Date().timeIntervalSince(self.lastKnock) >= Self.leastGap {
                self.lastKnock = Date()
                self.lastAnswer = self.onKnock(knock.name)
            }
            connection.send(content: MirrorNearby.line(MirrorNearby.Answer(shown: self.lastAnswer)), completion: .contentProcessed { _ in finish() })
        }
    }
}
