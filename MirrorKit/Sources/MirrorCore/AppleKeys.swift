import Foundation
import MirrorProtocol

// Making and revoking an App Store Connect API key for its owner, so that nobody has to make one
// by hand on Apple's site and carry the file about.
//
// Apple's published API cannot do either: it needs a key to be called at all. So this speaks to
// App Store Connect as its own pages do, with the session of someone who has just signed in on
// Apple's sign-in page (`AppleKeySheet`). Apple publishes none of these calls and may change
// them, which is why adding a key by hand stays, and why an answer this does not know is told as
// that rather than guessed at.

/// A team the person who signed in belongs to.
public struct AppleTeam: Equatable, Sendable, Identifiable {
    /// The number App Store Connect switches teams by.
    public let id: Int64
    public let name: String
    /// The team's issuer ID, as its keys carry it, where Apple says it.
    public let issuerID: String?

    public init(id: Int64, name: String, issuerID: String?) {
        self.id = id
        self.name = name
        self.issuerID = issuerID
    }
}

/// Who is signed in: the team App Store Connect is showing, and the others they could switch to.
public struct AppleSignIn: Equatable, Sendable {
    public let team: AppleTeam
    public let teams: [AppleTeam]

    public init(team: AppleTeam, teams: [AppleTeam]) {
        self.team = team
        self.teams = teams
    }
}

public enum AppleKeysProblem: LocalizedError, Equatable {
    /// Nobody is signed in, or the sign-in has run out.
    case signedOut
    /// Apple lets only a team's Account Holder and its Admins make and revoke keys.
    case notAllowed
    /// The team has no key of that ID.
    case noSuchKey
    /// Apple could not be reached.
    case unreachable(String)
    /// Apple answered in a way this does not know: its site has probably changed.
    case changed
    /// The key was made but Apple did not hand over its private part, so it was revoked again.
    case notHandedOver

    public var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in to Apple again."
        case .notAllowed: "Only the Account Holder or an Admin of the team can do this."
        case .noSuchKey: "This team has no such key. It may belong to another team."
        case .unreachable(let why): "Apple could not be reached. \(why)"
        case .changed: "Apple’s site did not answer as expected."
        case .notHandedOver: "Apple made the key but did not hand it over, so it was revoked again. Try once more."
        }
    }
}

/// Sends one request to Apple with the signed-in session's cookies.
public typealias AppleSend = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public struct AppleKeys: Sendable {
    public static let appStoreConnect = URL(string: "https://appstoreconnect.apple.com")!
    /// The role a made key has. Signing for a device registers the device and makes a
    /// certificate and a profile, which Apple lets an Admin key do.
    static let role = "ADMIN"
    /// A key just made is not always there to be read at once.
    static let tries = 3

    public let site: URL
    private let send: AppleSend
    private let pause: @Sendable (Duration) async throws -> Void

    public init(site: URL = AppleKeys.appStoreConnect,
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                send: @escaping AppleSend) {
        self.site = site
        self.pause = pause
        self.send = send
    }

    /// App Store Connect, unless the app was started with `-MirrorAppleSite` and the address of a
    /// stand-in on this machine: for tests, which cannot sign in to Apple. Only an address on
    /// this machine is taken, and only from how the app was started, so nothing kept in its
    /// settings and nothing on a network can send a sign-in elsewhere.
    public static func site(from arguments: [String]) -> URL {
        guard let flag = arguments.firstIndex(of: "-MirrorAppleSite"), arguments.indices.contains(flag + 1),
              let url = URL(string: arguments[flag + 1]), url.scheme == "http", let host = url.host,
              ["localhost", "127.0.0.1"].contains(host) else { return appStoreConnect }
        return url
    }

    /// Whether `url` is somewhere signing in to Apple may take the page: Apple's own sites, and
    /// this site when it is a stand-in.
    public func isApples(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == site.host?.lowercased(), url.scheme == site.scheme { return true }
        return url.scheme == "https" && (host == "apple.com" || host.hasSuffix(".apple.com"))
    }

    /// Where Apple's sign-in page is.
    public var signInPage: URL { site.appending(path: "login") }

    // MARK: Who is signed in

    /// Who is signed in, or nil when nobody is.
    public func signIn() async throws -> AppleSignIn? {
        do {
            let session = try await ask(Session.self, "GET", "olympus/v1/session", headers: Self.sessionHeaders)
            guard let team = session.provider?.team else { throw AppleKeysProblem.changed }
            return AppleSignIn(team: team, teams: (session.availableProviders ?? []).compactMap(\.team))
        } catch AppleKeysProblem.signedOut, AppleKeysProblem.notAllowed {
            return nil
        }
    }

    /// Has App Store Connect show `team`, as its menu of teams does.
    public func choose(_ team: AppleTeam) async throws {
        var headers = Self.sessionHeaders
        headers["X-Requested-With"] = "olympus-ui"
        _ = try await data("POST", "olympus/v1/session", body: ["provider": ["providerId": team.id]], headers: headers)
        guard try await signIn()?.team.id == team.id else { throw AppleKeysProblem.changed }
    }

    // MARK: Keys

    /// Makes a key for the team being shown and returns it whole. Apple hands a key's private
    /// part over once, so a key it could not be had for is revoked again: it could never be used.
    public func make(named name: String) async throws -> MirrorSigningKey {
        let made = try await ask(KeyAnswer.self, "POST", "iris/v1/apiKeys", body: [
            "data": ["type": "apiKeys", "attributes": [
                "nickname": name, "roles": [Self.role], "allAppsVisible": true, "keyType": "PUBLIC_API",
            ] as [String: Any]] as [String: Any],
        ])
        let keyID = made.data.id
        guard !keyID.isEmpty else { throw AppleKeysProblem.changed }
        do {
            let privateKey = try await privateKey(of: keyID)
            let issuerID = try await issuerID(of: keyID, else: made.data.issuerID)
            return try MirrorSigningKey(keyID: keyID, issuerID: issuerID, privateKey: privateKey)
        } catch {
            try? await switchOff(keyID)
            if error is AppleKeysProblem { throw error }
            throw AppleKeysProblem.notHandedOver
        }
    }

    /// Switches a key off at Apple, for good: nothing signs with it again, wherever it was sent.
    /// A key that is already off is left as it is.
    public func revoke(keyID: String) async throws {
        let key = try await ask(KeyAnswer.self, "GET", "iris/v1/apiKeys/\(Self.escaped(keyID))")
        guard key.data.attributes?.isActive != false else { return }
        try await switchOff(keyID)
    }

    /// The team among `signIn`'s that a key of this issuer belongs to, when Apple says enough to tell.
    public static func team(for issuerID: String, in signIn: AppleSignIn) -> AppleTeam? {
        ([signIn.team] + signIn.teams).first { $0.issuerID?.lowercased() == issuerID.lowercased() }
    }

    private func switchOff(_ keyID: String) async throws {
        _ = try await data("PATCH", "iris/v1/apiKeys/\(Self.escaped(keyID))", body: [
            "data": ["id": keyID, "type": "apiKeys", "attributes": ["isActive": false]] as [String: Any],
        ])
    }

    private func privateKey(of keyID: String) async throws -> String {
        var last: Error = AppleKeysProblem.notHandedOver
        for attempt in 1...Self.tries {
            do {
                let answer = try await ask(KeyAnswer.self, "GET", "iris/v1/apiKeys/\(Self.escaped(keyID))",
                                           query: [URLQueryItem(name: "fields[apiKeys]", value: "privateKey")], settling: true)
                guard answer.data.id == keyID, let coded = answer.data.attributes?.privateKey,
                      let data = Data(base64Encoded: Self.padded(coded)), let text = String(data: data, encoding: .utf8) else {
                    throw AppleKeysProblem.notHandedOver
                }
                return text
            } catch let problem as Unsettled {
                // Not there yet, or Apple is busy: only an answer that says so is worth asking
                // again, since any other may have come after the one hand-over there is.
                last = problem.told
                if attempt < Self.tries { try await pause(.seconds(attempt)) }
            }
        }
        throw last
    }

    private func issuerID(of keyID: String, else known: String?) async throws -> String {
        if let known { return known }
        let answer = try await ask(KeyAnswer.self, "GET", "iris/v1/apiKeys/\(Self.escaped(keyID))",
                                   query: [URLQueryItem(name: "include", value: "provider")])
        if let id = answer.data.issuerID { return id }
        // The team being shown is the one the key was made in.
        if let id = try await signIn()?.team.issuerID { return id }
        throw AppleKeysProblem.changed
    }

    // MARK: Asking

    /// An answer that may be different a moment later.
    private struct Unsettled: Error { let told: AppleKeysProblem }

    private static let sessionHeaders = ["Accept": "application/json", "Content-Type": "application/json"]

    private var keyHeaders: [String: String] {
        ["Accept": "application/vnd.api+json, application/json", "Content-Type": "application/json", "X-CSRF-ITC": "[asc-ui]",
         "Origin": Self.origin(of: site), "Referer": site.appending(path: "access/integrations/api").absoluteString]
    }

    private func ask<Answer: Decodable>(_ type: Answer.Type, _ method: String, _ path: String, query: [URLQueryItem] = [],
                                        body: [String: Any]? = nil, headers: [String: String]? = nil,
                                        settling: Bool = false) async throws -> Answer {
        let data = try await data(method, path, query: query, body: body, headers: headers, settling: settling)
        guard let answer = try? JSONDecoder().decode(type, from: data) else { throw AppleKeysProblem.changed }
        return answer
    }

    /// `settling` is for something just made, which Apple may not have ready: "not there" and
    /// "busy" are then told apart from an answer that will not change.
    private func data(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
                      headers: [String: String]? = nil, settling: Bool = false) async throws -> Data {
        var parts = URLComponents(url: site.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.timeoutInterval = 30
        for (name, value) in headers ?? keyHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            throw AppleKeysProblem.unreachable(error.localizedDescription)
        }
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw AppleKeysProblem.signedOut
        case 403: throw AppleKeysProblem.notAllowed
        case 404 where settling, 409 where settling, 429 where settling, 500... where settling:
            throw Unsettled(told: .notHandedOver)
        case 404: throw AppleKeysProblem.noSuchKey
        default: throw AppleKeysProblem.changed
        }
    }

    private static func escaped(_ keyID: String) -> String {
        keyID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keyID
    }

    private static func padded(_ coded: String) -> String {
        let text = coded.trimmingCharacters(in: .whitespacesAndNewlines)
        return text + String(repeating: "=", count: (4 - text.count % 4) % 4)
    }

    static func origin(of site: URL) -> String {
        var parts = URLComponents()
        parts.scheme = site.scheme
        parts.host = site.host
        parts.port = site.port
        return parts.string ?? site.absoluteString
    }

    // MARK: What Apple says

    private struct Session: Decodable {
        struct Provider: Decodable {
            let providerId: Int64?
            let publicProviderId: String?
            let name: String?

            var team: AppleTeam? {
                guard let providerId else { return nil }
                return AppleTeam(id: providerId, name: name ?? "Your team", issuerID: publicProviderId.flatMap { UUID(uuidString: $0) == nil ? nil : $0 })
            }
        }
        let provider: Provider?
        let availableProviders: [Provider]?
    }

    private struct KeyAnswer: Decodable {
        struct Key: Decodable {
            struct Attributes: Decodable {
                struct Provider: Decodable { let id: String? }
                let isActive: Bool?
                let privateKey: String?
                let provider: Provider?
            }
            struct Relationships: Decodable {
                struct Provider: Decodable {
                    struct Named: Decodable { let id: String? }
                    let data: Named?
                }
                let provider: Provider?
            }
            let id: String
            let attributes: Attributes?
            let relationships: Relationships?

            var issuerID: String? {
                [attributes?.provider?.id, relationships?.provider?.data?.id].compactMap { $0 }.first { UUID(uuidString: $0) != nil }
            }
        }
        let data: Key
    }
}
