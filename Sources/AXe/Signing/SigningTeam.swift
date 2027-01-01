import CryptoKit
import Foundation
import Security

/// The developer team a signing key belongs to: what `xcodebuild` takes as `DEVELOPMENT_TEAM`.
///
/// A key is one team's, but nothing in it says which, and a project made on a cloud Mac has no
/// team in it either. Apple knows: every certificate of the team carries the team's ID, and so
/// does every App ID. So the key is used once to ask, and nobody has to be asked for it.
enum SigningTeam {
    /// Asks App Store Connect for `path` with `token`, and gives what it answered.
    typealias Fetch = (_ path: String, _ token: String) throws -> Data

    static func isTeamID(_ text: String) -> Bool {
        text.count == 10 && text.allSatisfy { $0.isASCII && ($0.isNumber || $0.isUppercase) }
    }

    /// What App Store Connect takes as proof of the key, for five minutes.
    static func token(for key: SigningKey, at date: Date = Date()) throws -> String {
        func part(_ object: [String: Any]) throws -> String {
            encoded(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
        }
        let now = Int(date.timeIntervalSince1970)
        let head = try part(["alg": "ES256", "kid": key.keyID, "typ": "JWT"])
        let body = try part(["aud": "appstoreconnect-v1", "exp": now + 300, "iat": now, "iss": key.issuerID])
        let signer = try P256.Signing.PrivateKey(pemRepresentation: key.privateKey)
        let signature = try signer.signature(for: Data("\(head).\(body)".utf8))
        return "\(head).\(body).\(encoded(signature.rawRepresentation))"
    }

    private static func encoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The team's ID, or nil when the team has neither a certificate nor an App ID yet. A
    /// certificate is asked for first: its team is the team's own ID, where an App ID made long
    /// ago can carry a prefix of its own.
    static func find(for key: SigningKey, fetch: Fetch = SigningTeam.ask) throws -> String? {
        let token = try token(for: key)
        if let data = try? fetch("/v1/certificates?limit=1&fields%5Bcertificates%5D=certificateContent", token),
           let id = teamID(inCertificates: data) {
            return id
        }
        return teamID(inAppIDs: try fetch("/v1/bundleIds?limit=1&fields%5BbundleIds%5D=seedId", token))
    }

    private struct Listing: Decodable {
        struct Item: Decodable {
            struct Attributes: Decodable {
                var certificateContent: String?
                var seedId: String?
            }
            var attributes: Attributes
        }
        var data: [Item]
    }

    static func teamID(inCertificates answer: Data) -> String? {
        guard let listing = try? JSONDecoder().decode(Listing.self, from: answer) else { return nil }
        return listing.data.lazy.compactMap { $0.attributes.certificateContent }.compactMap { Data(base64Encoded: $0) }
            .compactMap(team(ofCertificate:)).first
    }

    static func teamID(inAppIDs answer: Data) -> String? {
        guard let listing = try? JSONDecoder().decode(Listing.self, from: answer) else { return nil }
        return listing.data.lazy.compactMap { $0.attributes.seedId }.first(where: isTeamID)
    }

    /// The organisational unit in the certificate's subject, which Apple sets to the team's ID.
    static func team(ofCertificate der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1SubjectName] as CFArray, nil) as? [CFString: Any],
              let subject = values[kSecOIDX509V1SubjectName] as? [CFString: Any],
              let parts = subject[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
        return parts.lazy.filter { $0[kSecPropertyKeyLabel] as? String == "2.5.4.11" }
            .compactMap { $0[kSecPropertyKeyValue] as? String }.first(where: isTeamID)
    }

    /// One request to App Store Connect, waited for: these commands do one thing and end.
    static func ask(_ path: String, token: String) throws -> Data {
        guard let url = URL(string: "https://api.appstoreconnect.apple.com" + path) else { throw SigningProblem("Not an address: \(path)") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<Data, Error> = .failure(SigningProblem("Apple did not answer."))
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            if let error { return outcome = .failure(SigningProblem("Apple could not be reached: \(error.localizedDescription)")) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200: outcome = .success(data ?? Data())
            case 401: outcome = .failure(SigningProblem("Apple does not accept this key. It may have been revoked."))
            case 403: outcome = .failure(SigningProblem("This key may not read the team's certificates or App IDs."))
            default: outcome = .failure(SigningProblem("Apple answered \(status)."))
            }
        }.resume()
        done.wait()
        session.finishTasksAndInvalidate()
        return try outcome.get()
    }
}
