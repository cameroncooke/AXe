import CryptoKit
import Foundation
import MirrorCore
import MirrorProtocol
import Testing

/// App Store Connect as `AppleKeys` speaks to it, kept in memory: the calls, what they are sent
/// and what comes back, as the open-source tools that make keys this way record them. Every key
/// it hands out is made here and is no one's.
private actor StandInApple {
    struct Asked: @unchecked Sendable {
        let method: String
        let path: String
        let query: String
        let headers: [String: String]
        let body: [String: Any]
    }

    static let issuers: [Int64: String] = [1001: "57246542-96fe-1a63-e053-0824d011072a", 2002: "69a6de70-03db-47e3-e053-5b8c7c11a4d1"]

    var signedIn = true
    var admin = true
    var team: Int64 = 1001
    var teams: [Int64] = [1001]
    /// Keys by ID: the team each is in, and whether it is on.
    var keys: [String: (team: Int64, on: Bool)] = [:]
    /// How many times a new key is "not there yet" before it is handed over.
    var misses = 0
    /// Whether the hand-over comes back without the key in it.
    var withholds = false
    private(set) var asked: [Asked] = []
    private var made = 0

    func set(signedIn: Bool? = nil, admin: Bool? = nil, teams: [Int64]? = nil, misses: Int? = nil, withholds: Bool? = nil) {
        if let signedIn { self.signedIn = signedIn }
        if let admin { self.admin = admin }
        if let teams { self.teams = teams }
        if let misses { self.misses = misses }
        if let withholds { self.withholds = withholds }
    }

    func add(_ keyID: String, team: Int64 = 1001, on: Bool = true) { keys[keyID] = (team, on) }
    func isOn(_ keyID: String) -> Bool? { keys[keyID]?.on }
    var count: Int { keys.count }

    func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let url = request.url!
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let method = request.httpMethod ?? "GET"
        asked.append(Asked(method: method, path: url.path, query: url.query ?? "", headers: request.allHTTPHeaderFields ?? [:], body: body))
        func reply(_ status: Int, _ json: Any = [String: Any]()) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: json), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        guard signedIn else { return reply(401) }

        if url.path == "/olympus/v1/session" {
            if method == "POST", let chosen = (body["provider"] as? [String: Any])?["providerId"] as? Int64 ?? ((body["provider"] as? [String: Any])?["providerId"] as? Int).map(Int64.init) {
                guard teams.contains(chosen) else { return reply(400) }
                team = chosen
            }
            func provider(_ id: Int64) -> [String: Any] { ["providerId": id, "publicProviderId": Self.issuers[id]!, "name": "Team \(id)"] }
            return reply(200, ["provider": provider(team), "availableProviders": teams.map(provider)])
        }

        guard url.path.hasPrefix("/iris/v1/apiKeys") else { return reply(404) }
        let keyID = url.path.dropFirst("/iris/v1/apiKeys".count).drop { $0 == "/" }
        if keyID.isEmpty, method == "POST" {
            guard admin else { return reply(403) }
            made += 1
            let id = "MADE\(String(format: "%06d", made))"
            keys[id] = (team, true)
            return reply(201, ["data": ["type": "apiKeys", "id": id, "attributes": ["isActive": true]]])
        }
        guard let key = keys[String(keyID)], key.team == team else { return reply(404) }
        if method == "PATCH" {
            guard admin else { return reply(403) }
            keys[String(keyID)]?.on = false
            return reply(200, ["data": ["type": "apiKeys", "id": String(keyID), "attributes": ["isActive": false]]])
        }
        if (url.query ?? "").contains("privateKey") {
            if misses > 0 {
                misses -= 1
                return reply(404)
            }
            let pem = withholds ? "" : P256.Signing.PrivateKey().pemRepresentation
            // Apple sends the file's text in base64, without its padding at times.
            let coded = Data(pem.utf8).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
            return reply(200, ["data": ["type": "apiKeys", "id": String(keyID), "attributes": withholds ? [:] : ["privateKey": coded]]])
        }
        return reply(200, ["data": ["type": "apiKeys", "id": String(keyID), "attributes": ["isActive": key.on],
                                    "relationships": ["provider": ["data": ["type": "contentProviders", "id": Self.issuers[key.team]!]]]]])
    }
}

@Suite("Signing in to Apple: making a key and revoking one")
struct AppleKeysTests {
    private func keys(_ apple: StandInApple) -> AppleKeys {
        AppleKeys(pause: { _ in }) { await apple.answer($0) }
    }

    @Test("Nobody signed in is not an error: it is the page still being filled in")
    func signedOut() async throws {
        let apple = StandInApple()
        await apple.set(signedIn: false)
        #expect(try await keys(apple).signIn() == nil)
    }

    @Test("Signing in says which team is shown and which others there are")
    func signedIn() async throws {
        let apple = StandInApple()
        await apple.set(teams: [1001, 2002])
        let signIn = try #require(try await keys(apple).signIn())
        #expect(signIn.team == AppleTeam(id: 1001, name: "Team 1001", issuerID: StandInApple.issuers[1001]))
        #expect(signIn.teams.map(\.id) == [1001, 2002])
    }

    @Test("A key is made as Apple's own page makes one, and comes back whole")
    func makes() async throws {
        let apple = StandInApple()
        let key = try await keys(apple).make(named: "AXe Mirror on iPhone")
        #expect(key.keyID == "MADE000001")
        #expect(key.issuerID == StandInApple.issuers[1001])
        #expect(key.privateKey.hasPrefix("-----BEGIN PRIVATE KEY-----"))

        let asked = await apple.asked
        let create = try #require(asked.first)
        #expect(create.method == "POST" && create.path == "/iris/v1/apiKeys")
        let attributes = try #require((create.body["data"] as? [String: Any])?["attributes"] as? [String: Any])
        #expect(attributes["nickname"] as? String == "AXe Mirror on iPhone")
        #expect(attributes["roles"] as? [String] == ["ADMIN"])
        #expect(attributes["allAppsVisible"] as? Bool == true)
        #expect(attributes["keyType"] as? String == "PUBLIC_API")
        #expect(create.headers["X-CSRF-ITC"] == "[asc-ui]")
        #expect(create.headers["Origin"] == "https://appstoreconnect.apple.com")
        #expect(create.headers["Referer"] == "https://appstoreconnect.apple.com/access/integrations/api")
        #expect(asked.map(\.method) == ["POST", "GET", "GET"])
    }

    @Test("A key Apple has not got ready yet is asked for again")
    func waits() async throws {
        let apple = StandInApple()
        await apple.set(misses: 2)
        let key = try await keys(apple).make(named: "AXe")
        #expect(key.keyID == "MADE000001")
        #expect(await apple.isOn("MADE000001") == true)
    }

    @Test("A key Apple never hands over is revoked again, since nothing could use it")
    func handsBack() async throws {
        let apple = StandInApple()
        await apple.set(withholds: true)
        await #expect(throws: AppleKeysProblem.notHandedOver) { try await keys(apple).make(named: "AXe") }
        #expect(await apple.isOn("MADE000001") == false)

        let never = StandInApple()
        await never.set(misses: 9)
        await #expect(throws: AppleKeysProblem.notHandedOver) { try await keys(never).make(named: "AXe") }
        #expect(await never.isOn("MADE000001") == false)
    }

    @Test("Someone who is not an Admin is told so, and no key is left behind")
    func notAllowed() async throws {
        let apple = StandInApple()
        await apple.set(admin: false)
        await #expect(throws: AppleKeysProblem.notAllowed) { try await keys(apple).make(named: "AXe") }
        #expect(await apple.count == 0)
    }

    @Test("Revoking switches the key off at Apple, and leaves one that is already off alone")
    func revokes() async throws {
        let apple = StandInApple()
        await apple.add("2X9R4HXF34")
        try await keys(apple).revoke(keyID: "2X9R4HXF34")
        #expect(await apple.isOn("2X9R4HXF34") == false)
        let patch = try #require(await apple.asked.last)
        #expect(patch.method == "PATCH" && patch.path == "/iris/v1/apiKeys/2X9R4HXF34")
        #expect(((patch.body["data"] as? [String: Any])?["attributes"] as? [String: Any])?["isActive"] as? Bool == false)

        try await keys(apple).revoke(keyID: "2X9R4HXF34")
        #expect(await apple.asked.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test("A key of another team is not found, and the team can be changed to find it")
    func otherTeam() async throws {
        let apple = StandInApple()
        await apple.set(teams: [1001, 2002])
        await apple.add("OTHERTEAM1", team: 2002)
        let keys = keys(apple)
        await #expect(throws: AppleKeysProblem.noSuchKey) { try await keys.revoke(keyID: "OTHERTEAM1") }

        let signIn = try #require(try await keys.signIn())
        let team = try #require(AppleKeys.team(for: StandInApple.issuers[2002]!.uppercased(), in: signIn))
        try await keys.choose(team)
        try await keys.revoke(keyID: "OTHERTEAM1")
        #expect(await apple.isOn("OTHERTEAM1") == false)
    }

    @Test("An answer this does not know is told as Apple's site having changed")
    func changed() async throws {
        let keys = AppleKeys(pause: { _ in }) { request in
            (Data("<html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: AppleKeysProblem.changed) { try await keys.make(named: "AXe") }
        await #expect(throws: AppleKeysProblem.changed) { _ = try await keys.signIn() }
    }

    @Test("Apple being out of reach is told as that")
    func unreachable() async throws {
        let keys = AppleKeys(pause: { _ in }) { _ in throw URLError(.notConnectedToInternet) }
        await #expect { try await keys.revoke(keyID: "2X9R4HXF34") } throws: { error in
            if case .unreachable = error as? AppleKeysProblem { true } else { false }
        }
    }

    @Test("Only a stand-in on this machine, named when the app is started, replaces Apple's site")
    func standIn() {
        #expect(AppleKeys.site(from: ["app"]) == AppleKeys.appStoreConnect)
        #expect(AppleKeys.site(from: ["app", "-MirrorAppleSite", "http://localhost:8123"]).absoluteString == "http://localhost:8123")
        #expect(AppleKeys.site(from: ["app", "-MirrorAppleSite", "http://127.0.0.1:8123"]).absoluteString == "http://127.0.0.1:8123")
        #expect(AppleKeys.site(from: ["app", "-MirrorAppleSite", "https://appstoreconnect.apple.com.example.org"]) == AppleKeys.appStoreConnect)
        #expect(AppleKeys.site(from: ["app", "-MirrorAppleSite", "http://192.168.1.4:8123"]) == AppleKeys.appStoreConnect)
        #expect(AppleKeys.site(from: ["app", "-MirrorAppleSite"]) == AppleKeys.appStoreConnect)
    }

    @Test("The sign-in page goes nowhere but Apple")
    func applesOnly() {
        let keys = AppleKeys { _ in throw URLError(.cancelled) }
        #expect(keys.isApples(URL(string: "https://appstoreconnect.apple.com/login")!))
        #expect(keys.isApples(URL(string: "https://idmsa.apple.com/appleauth/auth")!))
        #expect(!keys.isApples(URL(string: "http://appstoreconnect.apple.com/login")!))
        #expect(!keys.isApples(URL(string: "https://apple.com.example.org/login")!))
        #expect(!keys.isApples(URL(string: "https://notapple.com/")!))
    }
}
