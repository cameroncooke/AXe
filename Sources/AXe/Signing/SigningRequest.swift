import Foundation

/// Asking the owner for their signing key, from the Mac that needs it.
///
/// Whoever builds on a Mac with no key, an agent most often, runs `axe signing request`. That
/// command and the host that is running on the same Mac (`axe remote`) are two processes, so the
/// request is a file the one writes and the other reads: the host passes it to each paired device
/// that is connected, the device's owner is shown who is asking, and the key comes back over the
/// device's own connection or the owner says not now. The command waits for one or the other.
///
/// The folder is beside the one a key is kept in and not inside it, because keeping a key
/// replaces that folder whole.
struct SigningRequests: Sendable {
    let folder: URL

    static var standard: SigningRequests {
        SigningRequests(folder: SigningRequestFile.folder())
    }

    /// A request is its file for as long as whoever made it goes on waiting: they write it again
    /// every `beat`, and one not written for `stale` was left by a command that has gone.
    static let beat: TimeInterval = 2
    static let stale = SigningRequestFile.stale

    /// What the asking command wrote.
    struct Pending: Codable, Equatable, Sendable {
        var request: MirrorSigningRequest
        var asked: Date
    }

    /// What the host did with it: who was shown it, and who said no.
    struct Progress: Codable, Equatable, Sendable {
        var id: String
        /// The paired devices that are connected and were shown the request, by name.
        var shown: [String] = []
        /// The device whose owner said not now, by name.
        var declinedBy: String?
        /// The paired devices that are connected and whose app is from before it could be asked
        /// for a key. None from a host that does not say.
        var unasked: [Unasked]?
    }

    /// A connected device that could not be shown the request, and why (`MirrorGap.text`).
    struct Unasked: Codable, Equatable, Sendable {
        var name: String
        var why: String
    }

    private var requestFile: URL { SigningRequestFile.file(in: folder) }
    private var progressFile: URL { SigningRequestFile.progressFile(in: folder) }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: The command that asks

    /// Makes the request, or says again that it still stands.
    func ask(_ request: MirrorSigningRequest, at date: Date = Date()) throws {
        // Written beside its place and moved there, so that the host never finds it half written
        // or, between one writing and the next, gone.
        let fresh = folder.appending(path: "request.json.new")
        try PrivateFiles.write(try Self.encoder.encode(Pending(request: request, asked: date)), to: fresh)
        guard rename(fresh.path, requestFile.path) == 0 else { throw SigningProblem("Could not write \(requestFile.path).") }
    }

    /// Takes the request back: it was answered, or whoever made it has stopped waiting.
    func withdraw() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// What the host has done with the request of this ID; nil until a host has seen it.
    func progress(of id: String) -> Progress? {
        guard let data = try? Data(contentsOf: progressFile), let found = try? Self.decoder.decode(Progress.self, from: data),
              found.id == id else { return nil }
        return found
    }

    // MARK: The host

    /// The request that stands now, if one does.
    func pending(at date: Date = Date()) -> MirrorSigningRequest? {
        guard let data = try? Data(contentsOf: requestFile), let found = try? Self.decoder.decode(Pending.self, from: data),
              date.timeIntervalSince(found.asked) < Self.stale else { return nil }
        return found.request
    }

    /// Says what has been done with the request. Nothing is said of one that has gone.
    func report(_ progress: Progress) {
        guard pending()?.id == progress.id, self.progress(of: progress.id) != progress,
              let data = try? Self.encoder.encode(progress) else { return }
        try? PrivateFiles.write(data, to: progressFile)
    }
}

/// How `axe signing request` ended, and what it prints.
struct SigningRequestResult: Codable, Equatable {
    enum Outcome: String, Codable {
        /// This Mac has a key to sign with.
        case ready
        /// The owner said not now.
        case declined
        /// Nobody answered in the time given.
        case timedOut
        /// No host is running on this Mac, so nobody could be asked.
        case noHost
    }

    var outcome: Outcome
    /// The key this Mac now has, as a screen shows it.
    var key: String?
    /// True when the Mac had a key already and nobody was asked.
    var already: Bool?
    /// The devices that were shown the request.
    var shown: [String]?
    /// The devices that are connected and could not be shown it: their app is from before it
    /// could be asked for a key.
    var tooOld: [String]?
    /// What to do next, in words for whoever asked.
    var message: String

    static func ready(_ keyID: String, already: Bool) -> SigningRequestResult {
        SigningRequestResult(outcome: .ready, key: MirrorSigningKey.short(keyID), already: already ? true : nil,
                             message: "This Mac has key \(MirrorSigningKey.short(keyID)). Add these to the build: $(axe signing xcodebuild-flags)")
    }

    static func declined(by device: String?, shown: [String]) -> SigningRequestResult {
        SigningRequestResult(outcome: .declined, shown: shown,
                             message: "The owner said not now\(device.map { " on \($0)" } ?? ""). Do not ask again unless they tell you to.")
    }

    static func timedOut(shown: [String], unasked: [SigningRequests.Unasked] = [], after seconds: Int) -> SigningRequestResult {
        let waited = seconds >= 120 ? "\(seconds / 60) minutes" : "\(seconds) seconds"
        let message: String
        if !shown.isEmpty {
            message = "\(Self.listed(shown)) \(shown.count == 1 ? "was asked and has" : "were asked and have") not answered in \(waited). Tell the user a question is waiting in the app, then run axe signing request again."
        } else if !unasked.isEmpty {
            message = "\(Self.why(unasked)) Tell the user to update the app there, then run axe signing request again."
        } else {
            message = "No paired device was connected to this Mac in \(waited), so nobody was asked. Tell the user to open AXe Mirror, or AXe for Mac, and choose this Mac, then run axe signing request again."
        }
        return SigningRequestResult(outcome: .timedOut, shown: shown, tooOld: unasked.isEmpty ? nil : unasked.map(\.name), message: message)
    }

    /// Why the connected devices could not be asked, each in the words every such gap is said in.
    static func why(_ unasked: [SigningRequests.Unasked]) -> String {
        unasked.map(\.why).joined(separator: " ")
    }

    static let noHost = SigningRequestResult(
        outcome: .noHost,
        message: "Nothing on this Mac can ask: axe remote is not running, or is too old to. Start it with axe remote service start server, pair the user's device, and run axe signing request again.")

    static func listed(_ names: [String]) -> String {
        names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] : names.first ?? ""
    }
}
