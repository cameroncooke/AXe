import Foundation

/// App builds the Mac offers a viewer to install on the viewer's own iPhone or iPad.
///
/// The Mac says which builds there are over the connection the viewer is paired on, so the app can
/// list them and offer Install, and the build itself comes the same way, in pieces. An app cannot
/// install another app: iOS's own installer downloads a build, over HTTPS, from a name whose
/// certificate the device trusts. So the viewer keeps the file and serves it to iOS from the
/// device itself (see `MirrorInstallIdentity`). No other network or server is in the download.
extension MirrorMessage {
    /// Host to viewer: the builds on offer, a `MirrorBuildList`. Sent when the viewer asks and
    /// whenever the builds change after that.
    public static let builds: UInt8 = 47
    /// Viewer to host: send the builds. No payload.
    public static let listBuilds: UInt8 = 48
    /// Viewer to host: the person tapped Install on this build, a `MirrorBuildInstall`. The host
    /// prints it; whether iOS then installed the build is not something either end can see.
    public static let installing: UInt8 = 49
    /// Viewer to host: send the certificate this viewer's own build server is to use. No payload.
    public static let installIdentityRequest: UInt8 = 50
    /// Host to viewer: that certificate, a `MirrorInstallIdentity`.
    public static let installIdentity: UInt8 = 51
    /// Viewer to host: send a piece of a build the host holds, a `MirrorBuildFetch`.
    public static let fetchBuild: UInt8 = 52
    /// Host to viewer: the piece asked for, as `MirrorBuildPiece.encoded` lays it out.
    public static let buildPiece: UInt8 = 53
    /// Host to viewer: a piece could not be sent, a `MirrorBuildFetchFailure`.
    public static let fetchFailed: UInt8 = 54
    /// Host to viewer: the certificate could not be made, a `MirrorBuildFetchFailure` with no ID
    /// and the reason. Without it the viewer waited for a certificate that was never coming.
    public static let installIdentityFailed: UInt8 = 55
    /// Viewer to host: pass this build on to the Mac's other devices, a `MirrorBuildInstall`. A
    /// Mac that shows another Mac's builds cannot install one; it can say which one to install.
    public static let offerBuild: UInt8 = 56
    /// Host to viewer: another of the Mac's devices passed this build on, a `MirrorBuildOffer`.
    /// The viewer offers it as it offers a build published while it watched.
    public static let buildOffered: UInt8 = 57
    /// Host to the viewer that passed a build on: who was told, a `MirrorBuildOfferResult`.
    public static let offerResult: UInt8 = 58
}

/// The certificate a viewer serves builds to iOS with, from the device itself.
///
/// iOS's installer downloads a build over HTTPS and nothing else, from a name whose certificate
/// the device trusts. Measured on an iPhone Duo with iOS 27.3 (21 November 2026): it will download
/// from the device's own address when that is given as a real name that resolves to 127.0.0.1,
/// and the certificate is one the person has installed and switched on under Certificate Trust
/// Settings; given `localhost` or `127.0.0.1` it does not connect at all. So the build goes to the
/// viewer over the paired connection, direct or relayed, and the viewer hands it to iOS itself: no
/// other network, no server of ours in the download.
///
/// The host makes the certificate, one authority and one certificate signed by it for the names in
/// `names`, and throws the authority's key away at once. The authority's own certificate limits
/// it to those names (`MirrorCertificateLimits`), which the viewer checks before it offers it to
/// be trusted: nothing signed by it for any other site is accepted by iOS, whoever holds its key.
/// `authority` is the authority's certificate (DER), which the person installs and trusts once;
/// `identity` is the signed certificate with its key (PKCS #12, opened with `password`).
public struct MirrorInstallIdentity: Codable, Equatable, Sendable {
    public var authority: Data
    public var identity: Data
    public var password: String
    public var names: [String]
    public var expires: Double
    /// What the authority is called under Certificate Trust Settings, for the instructions.
    public var authorityName: String?

    /// Names that resolve to 127.0.0.1, most wanted first: AXe's own, then two public ones that
    /// have long done so. The viewer uses the first that reaches its own server.
    public static let loopbackNames = ["local.axe-cli.com", "localtest.me", "lvh.me"]

    public init(authority: Data, identity: Data, password: String, names: [String], expires: Double, authorityName: String? = nil) {
        self.authority = authority
        self.identity = identity
        self.password = password
        self.names = names
        self.expires = expires
        self.authorityName = authorityName
    }
}

public struct MirrorBuildFetch: Codable, Equatable, Sendable {
    public var id: String
    public var offset: Int
    public var length: Int

    /// The most one piece may hold.
    public static let largest = 512 * 1024

    /// Whether the host takes a request for a piece now. A viewer asks for the next piece when it
    /// has the last, so the host never has more than one in hand; a viewer that asks faster than
    /// it reads would otherwise have the host read the file into memory piece after piece.
    /// `reading` is whether a piece is being read from the disk, and `queued` the bytes handed to
    /// the connection and not yet taken by it.
    public static func accepted(reading: Bool, queued: Int) -> Bool { !reading && queued < largest }

    public init(id: String, offset: Int, length: Int) {
        self.id = id
        self.offset = offset
        self.length = length
    }
}

public struct MirrorBuildFetchFailure: Codable, Equatable, Sendable {
    public var id: String
    public var message: String

    /// What the host says to a request that comes while it still has a piece in hand
    /// (`MirrorBuildFetch.accepted`). The viewer knows it by these words and asks again: a fetch
    /// started straight after one was cancelled can find the cancelled one's last piece still going.
    public static let busy = "This Mac is still sending the last piece."

    public init(id: String, message: String) {
        self.id = id
        self.message = message
    }
}

/// A piece of a build's file: its ID's length in one byte, the ID, the offset in eight bytes
/// (little-endian), then the bytes.
public struct MirrorBuildPiece: Equatable, Sendable {
    public var id: String
    public var offset: Int
    public var bytes: Data

    public var encoded: Data {
        let name = Data(id.utf8)
        var data = Data(capacity: name.count + 9 + bytes.count)
        data.append(UInt8(min(name.count, 255)))
        data.append(name.prefix(255))
        var place = UInt64(offset).littleEndian
        withUnsafeBytes(of: &place) { data.append(contentsOf: $0) }
        data.append(bytes)
        return data
    }

    public init(id: String, offset: Int, bytes: Data) {
        self.id = id
        self.offset = offset
        self.bytes = bytes
    }

    public init?(_ data: Data) {
        guard let length = data.first.map(Int.init), data.count >= 1 + length + 8 else { return nil }
        let start = data.startIndex + 1
        id = String(decoding: data[start..<(start + length)], as: UTF8.self)
        var place: UInt64 = 0
        for (index, byte) in data[(start + length)..<(start + length + 8)].enumerated() { place |= UInt64(byte) << (8 * UInt64(index)) }
        // A place no file has: refused. Converted unchecked, it stopped the app.
        guard let place = Int(exactly: place) else { return nil }
        offset = place
        bytes = Data(data[(start + length + 8)...])
    }
}

/// One build of an app, which the Mac holds. `published` and `expires` are seconds since 1970; a
/// build's signing profile stops working at `expires`. `sha256` is the digest of the build's file,
/// in hex, which the viewer checks once it has fetched it.
public struct MirrorBuild: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var build: String
    public var notes: String?
    public var published: Double?
    public var expires: Double?
    public var size: Int?
    public var minimumOS: String?
    public var sha256: String?
    /// How many registered devices the build is signed for. Whether this device is one of them
    /// neither end can tell: iOS does not let an app read its own device identifier.
    public var devices: Int?
    /// What the app takes on a device once installed, in bytes: the app unpacked, which is more
    /// than `size`, the packed file that is fetched. Nil from a Mac that does not say, and for a
    /// build published before this was measured.
    public var installedSize: Int?
    /// The group the build was published in, when it was: the builds of one feature or branch,
    /// which the app lists together under this name (`MirrorBuildGroup`). Nil for a build in no
    /// group, and from a Mac that has none. An app from before groups does not read either field
    /// and lists every build as it always did.
    public var group: String?
    /// What the group is about, in a line, as whoever published the build put it.
    public var groupDescription: String?
    /// The build's web page, while the Mac serves its builds as pages (`axe remote --web-url`): an
    /// HTTPS address a device opens to install it from a browser. Nil from a Mac that serves none.
    public var page: String?

    public func isExpired(at now: Date = Date()) -> Bool {
        expires.map { $0 <= now.timeIntervalSince1970 } ?? false
    }

    /// "1.2 (7)".
    public var versionText: String { build.isEmpty ? version : "\(version) (\(build))" }

    /// The `itms-services` link for a manifest's address, with the address escaped as iOS expects.
    public static func installURL(manifest: String) -> String? {
        var plain = CharacterSet.alphanumerics
        plain.insert(charactersIn: "-._~")
        guard let escaped = manifest.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return "itms-services://?action=download-manifest&url=" + escaped
    }

    public init(id: String, name: String, bundleID: String, version: String, build: String, notes: String? = nil, published: Double? = nil, expires: Double? = nil, size: Int? = nil, minimumOS: String? = nil, sha256: String? = nil, devices: Int? = nil, installedSize: Int? = nil, group: String? = nil, groupDescription: String? = nil, page: String? = nil) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.build = build
        self.notes = notes
        self.published = published
        self.expires = expires
        self.size = size
        self.minimumOS = minimumOS
        self.sha256 = sha256
        self.devices = devices
        self.installedSize = installedSize
        self.group = group
        self.groupDescription = groupDescription
        self.page = page
    }
}

/// One of an app's groups, to open on a screen of its own: the app's bundle ID, and the group's
/// name, nil for the app's builds in no group.
public struct MirrorBuildGroupPlace: Hashable, Sendable {
    public var app: String
    public var name: String?

    /// The builds of that group among `builds`, in the order they came.
    public func builds(in builds: [MirrorBuild]) -> [MirrorBuild] {
        builds.filter { $0.bundleID == app && $0.group.flatMap { $0.isEmpty ? nil : $0 } == name }
    }

    public init(app: String, name: String? = nil) {
        self.app = app
        self.name = name
    }
}

/// One app's builds as the app lists them: together under the name of the group each was
/// published in, with the builds in no group as a group of their own.
///
/// Several lines of work on one app, each on its own branch, publish builds of the same app, and
/// in one list by time they are shuffled together with nothing to say which is whose. A build
/// published with a group is listed under it, with what the group is about. An app whose builds
/// are in no group has the one list it always had (`isFlat`).
public struct MirrorBuildGroup: Identifiable, Equatable, Sendable {
    /// The group's name; nil for the builds published in no group.
    public var name: String?
    /// What the group is about: its newest build's word on it, or the newest that has one.
    public var description: String?
    /// The group's builds, newest first.
    public var builds: [MirrorBuild]

    public var id: String { name.map { "group." + $0 } ?? "none" }

    /// What the group is called in a list: its name, or a word for the builds in no group.
    public var title: String { name ?? "Other builds" }
    /// "1 build" or "7 builds".
    public var countText: String { MirrorBuildOutline.number(of: builds) }

    /// The order an app's groups are listed in, which the person chooses and the app remembers
    /// (`orderKey`).
    public enum Order: String, CaseIterable, Sendable {
        /// The group with the newest build first: what was worked on last is at the top.
        case latest
        /// By name, as a person would sort them ("Build 9" before "Build 10", capitals aside),
        /// with the builds in no group last: each group keeps its place as builds arrive.
        case name
    }

    /// Where the app keeps the chosen order.
    public static let orderKey = "MirrorBuildGroupOrder"

    /// The builds by group, each group's newest first, and the groups in `order`. `builds` comes
    /// newest first from the Mac.
    public static func groups(of builds: [MirrorBuild], order: Order = .latest) -> [MirrorBuildGroup] {
        var found: [String?] = []
        var byGroup: [String?: [MirrorBuild]] = [:]
        for build in builds {
            let name = build.group.flatMap { $0.isEmpty ? nil : $0 }
            if byGroup[name] == nil { found.append(name) }
            byGroup[name, default: []].append(build)
        }
        let groups = found.map { name in
            let builds = byGroup[name] ?? []
            return MirrorBuildGroup(name: name, description: name == nil ? nil : builds.lazy.compactMap(\.groupDescription).first { !$0.isEmpty }, builds: builds)
        }
        guard order == .name else { return groups }
        // Stable, so that two names that sort alike stay in the order of their newest build.
        return groups.enumerated().sorted { one, other in
            guard let a = one.element.name else { return false }
            guard let b = other.element.name else { return true }
            let compared = a.localizedStandardCompare(b)
            return compared == .orderedSame ? one.offset < other.offset : compared == .orderedAscending
        }.map(\.element)
    }

    /// How many of a group's builds its app's list shows. A line of work that publishes often
    /// would otherwise push every other group off the screen; the rest are a row away, on a
    /// screen of the group's own.
    public static let listed = 3

    /// The group's builds as its app's list shows them: the newest few, and `also` when it is an
    /// older one, which is the build shown beside the list on a wide screen.
    public func listed(with also: String? = nil) -> [MirrorBuild] {
        builds.enumerated().filter { $0.offset < Self.listed || $0.element.id == also }.map(\.element)
    }

    /// Whether the group has more builds than its app's list shows.
    public var hasMore: Bool { builds.count > Self.listed }

    /// Whether these are builds in no group at all: one list, with nothing to head it.
    public static func isFlat(_ groups: [MirrorBuildGroup]) -> Bool {
        groups.allSatisfy { $0.name == nil }
    }

    /// A group's name as it may be given: one line, trimmed, of 1 to `longestName` characters.
    /// Nil for anything else.
    public static func name(from text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= longestName, !name.contains(where: \.isNewline) else { return nil }
        return name
    }

    /// A group's description as it is kept: one line, trimmed, cut at `longestDescription`
    /// characters. Nil when there is nothing to say.
    public static func description(from text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > longestDescription ? String(line.prefix(longestDescription)) + "…" : line
    }

    public static let longestName = 40
    public static let longestDescription = 300

    public init(name: String? = nil, description: String? = nil, builds: [MirrorBuild]) {
        self.name = name
        self.description = description
        self.builds = builds
    }
}

public struct MirrorBuildList: Codable, Equatable, Sendable {
    public var builds: [MirrorBuild]

    public init(builds: [MirrorBuild]) {
        self.builds = builds
    }
}

public struct MirrorBuildInstall: Codable, Equatable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}

/// A build passed on to this device from another of the Mac's devices, by the name that device
/// was paired under.
public struct MirrorBuildOffer: Codable, Equatable, Sendable {
    public var id: String
    public var from: String?

    public init(id: String, from: String? = nil) {
        self.id = id
        self.from = from
    }
}

/// What one of the Mac's other devices did with a build passed on to it: it was told, under the
/// name it was paired as, or it is connected and its app cannot be told, with why.
public enum MirrorOfferAnswer: Equatable, Sendable {
    case told(String)
    case cannot(String)

    /// For a device that is connected, installs builds and is offered this one. An app from
    /// before AXe Mirror 1.3 passes the message over, so it is not sent one.
    public static func of(_ hello: MirrorHello?, name: String?) -> MirrorOfferAnswer {
        let name = name ?? "a device"
        if let gap = MirrorGap.find(.buildOffers, in: hello, of: name, expected: .mirror) { return .cannot(gap.text) }
        return .told(name)
    }
}

/// Who a build was passed on to: the Mac's other devices that were connected and took it, by the
/// names they were paired under. Empty when none was connected, and the reason when the Mac
/// could not pass it on at all.
public struct MirrorBuildOfferResult: Codable, Equatable, Sendable {
    public var id: String
    public var devices: [String]
    public var problem: String?

    public init(id: String, devices: [String], problem: String? = nil) {
        self.id = id
        self.devices = devices
        self.problem = problem
    }

    /// From what each of the Mac's other devices did with it. The ones that were told are named.
    /// When none was, and one is connected whose app is from before builds could be sent to it,
    /// the reason is that app, and not that no device is there.
    public init(id: String, answers: [MirrorOfferAnswer]) {
        var told: [String] = [], gaps: [String] = []
        for answer in answers {
            switch answer {
            case .told(let name): told.append(name)
            case .cannot(let why): gaps.append(why)
            }
        }
        self.init(id: id, devices: told.sorted(), problem: told.isEmpty ? gaps.sorted().first.map { $0 + " Update the app there and send again." } : nil)
    }

    /// What the device that passed it on says of it.
    public func summary(build: String, mac: String) -> String {
        if let problem { return problem }
        switch devices.count {
        case 0: return "No iPhone or iPad has AXe Mirror open on \(mac) right now. Open it there and send again."
        case 1: return "\(build) is offered on \(devices[0])."
        default: return "\(build) is offered on \(devices.dropLast().joined(separator: ", ")) and \(devices[devices.count - 1])."
        }
    }
}

/// How one app's builds are laid out where there is room to see them all, as a Mac window has: a
/// row for each group that opens to its builds, or the builds alone when they are in no group.
public enum MirrorBuildOutline {
    /// How many of a group's builds are listed before the rest wait behind one row.
    public static let listed = 8

    /// The group that is open before the person has opened or closed any: the one with the newest
    /// build, which is the first as the Mac sends them.
    public static func opensFirst(_ groups: [MirrorBuildGroup]) -> String? {
        MirrorBuildGroup.isFlat(groups) ? nil : groups.max { ($0.builds.first?.published ?? 0) < ($1.builds.first?.published ?? 0) }?.id
    }

    /// The builds of a group that are listed, and how many wait behind "Show older builds".
    /// `whole` is the person having asked for them all; the picked build is always listed.
    public static func rows(of group: MirrorBuildGroup, whole: Bool, picked: String? = nil) -> (listed: [MirrorBuild], waiting: Int) {
        guard !whole, group.builds.count > listed + 1 else { return (group.builds, 0) }
        let shown = group.builds.enumerated().filter { $0.offset < listed || $0.element.id == picked }.map(\.element)
        return (shown, group.builds.count - shown.count)
    }

    /// "23 builds in 3 groups", or "7 builds" for builds in no group or in one.
    public static func count(of builds: [MirrorBuild]) -> String {
        let groups = Set(builds.map { $0.group.flatMap { $0.isEmpty ? nil : $0 } }).count
        return groups > 1 ? "\(number(of: builds)) in \(groups) groups" : number(of: builds)
    }

    /// "1 build" or "7 builds".
    public static func number(of builds: [MirrorBuild]) -> String {
        builds.count == 1 ? "1 build" : "\(builds.count) builds"
    }

    /// How long a build can still be installed: "89 days", "1 day", "Expired"; empty when the Mac did not say.
    public static func timeLeft(expires: Double?, now: Double) -> String {
        guard let expires else { return "" }
        let days = Int(((expires - now) / 86_400).rounded(.up))
        return days <= 0 ? "Expired" : days == 1 ? "1 day" : "\(days) days"
    }
}
