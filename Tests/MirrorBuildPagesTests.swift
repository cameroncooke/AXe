#if AXE_MIRROR
import Foundation
import Testing
@testable import AXe

/// The builds' web pages: what each address answers, and what the pages say. The server that puts
/// them on a port is checked once, with a real request.
@Suite("Mirror: builds as web pages")
struct MirrorBuildPagesTests {
    private static let bundleID = "com.example.trips"
    private static let buildID = "0123456789abcdef0123456789abcdef"
    private static let origin = "https://mac.example.net:8443"

    /// A store holding one build, whose app is `size` bytes counting up from 0.
    private func store(size: Int = 1000, notes: String = "Fixes <the> \"price\" & more") throws -> MirrorBuildStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("axe-pages-\(UUID().uuidString)", isDirectory: true)
        let store = MirrorBuildStore(root: root)
        let folder = store.folder(bundleID: Self.bundleID, buildID: Self.buildID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let build = MirrorPublishedBuild(buildID: Self.buildID, bundleID: Self.bundleID, name: "Trips", version: "1.4", buildNumber: "32", minimumOS: "17.0",
                                         expiresAt: "2027-10-28T09:14:13.000Z", deviceCount: 3, publishedAt: "2026-12-10T12:02:00.000Z",
                                         sha256: "", sizeBytes: size, notes: notes, devices: nil)
        try JSONEncoder().encode(build).write(to: folder.appendingPathComponent("metadata.json"))
        try Data((0..<size).map { UInt8($0 % 251) }).write(to: folder.appendingPathComponent("app.ipa"))
        return store
    }

    private func text(_ reply: MirrorBuildPages.Reply) -> String {
        guard case .data(let data) = reply.body else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private var page: String { "/apps/\(Self.bundleID)/\(Self.buildID)/" }

    @Test("A request's first line and headers are read; one that is not HTTP is not")
    func request() {
        let read = MirrorBuildPages.Request(head: "GET /apps/a%20b/?x=1 HTTP/1.1\r\nHost: mac.example.net\r\nX-Forwarded-Proto:  https")
        #expect(read == MirrorBuildPages.Request(method: "GET", path: "/apps/a b/", headers: ["host": "mac.example.net", "x-forwarded-proto": "https"]))
        #expect(MirrorBuildPages.Request(head: "hello") == nil)
        #expect(MirrorBuildPages.Request(head: "GET apps HTTP/1.1") == nil)
    }

    @Test("A build's page carries the link iOS installs from, made from the address the host was told")
    func buildPage() throws {
        let pages = MirrorBuildPages(store: try store(), origin: Self.origin, hostName: "Test Mac")
        let reply = pages.reply(to: .init(path: page, headers: ["host": "127.0.0.1:48174"]))
        #expect(reply.status == 200)
        #expect(reply.type.hasPrefix("text/html"))
        let html = text(reply)
        #expect(html.contains("itms-services://?action=download-manifest&amp;url=https%3A%2F%2Fmac.example.net%3A8443%2Fapps%2Fcom.example.trips%2F\(Self.buildID)%2Fmanifest.plist"))
        #expect(html.contains("Version 1.4 (32)"))
        #expect(!html.contains("opened over HTTP"))
        // The same page without its last slash.
        #expect(pages.reply(to: .init(path: String(page.dropLast()))).status == 200)
    }

    @Test("What a person wrote in the notes is shown as text, never as markup")
    func escaping() throws {
        let pages = MirrorBuildPages(store: try store(notes: "<script>alert(1)</script> & \"quotes\""), origin: Self.origin)
        let html = text(pages.reply(to: .init(path: page)))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;quotes&quot;"))
        #expect(!html.contains("<script>"))
    }

    @Test("With no address given, the page uses the one the proxy in front reports, and says so when that is plain HTTP")
    func derivedOrigin() throws {
        let pages = MirrorBuildPages(store: try store())
        let proxied = text(pages.reply(to: .init(path: page, headers: ["host": "127.0.0.1:48174", "x-forwarded-host": "mac.tail.example", "x-forwarded-proto": "https"])))
        #expect(proxied.contains("url=https%3A%2F%2Fmac.tail.example%2Fapps%2F"))
        #expect(!proxied.contains("opened over HTTP"))
        let direct = text(pages.reply(to: .init(path: page, headers: ["host": "127.0.0.1:48174"])))
        #expect(direct.contains("url=http%3A%2F%2F127.0.0.1%3A48174%2Fapps%2F"))
        #expect(direct.contains("opened over HTTP"))
        // A Host that is not a name and a port is not put into the page.
        let odd = text(pages.reply(to: .init(path: page, headers: ["host": "evil\"><script>"])))
        #expect(!odd.contains("evil"))
    }

    @Test("The manifest names the app and where it is")
    func manifest() throws {
        let pages = MirrorBuildPages(store: try store(), origin: Self.origin)
        let reply = pages.reply(to: .init(path: page + "manifest.plist"))
        #expect(reply.status == 200)
        guard case .data(let data) = reply.body else { Issue.record("no manifest"); return }
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let item = try #require((plist["items"] as? [[String: Any]])?.first)
        #expect((item["assets"] as? [[String: String]])?.first == ["kind": "software-package", "url": "\(Self.origin)\(page)app.ipa"])
        #expect(item["metadata"] as? [String: String] == ["bundle-identifier": Self.bundleID, "bundle-version": "1.4", "kind": "software", "title": "Trips"])
    }

    @Test("The app is given whole, or the part asked for; a part outside it is refused")
    func package() throws {
        let store = try store(size: 1000)
        let pages = MirrorBuildPages(store: store, origin: Self.origin)
        let file = store.folder(bundleID: Self.bundleID, buildID: Self.buildID).appendingPathComponent("app.ipa")
        let whole = pages.reply(to: .init(path: page + "app.ipa"))
        #expect(whole.status == 200)
        #expect(whole.body == .file(file, offset: 0, length: 1000))
        #expect(String(decoding: whole.head, as: UTF8.self).contains("Content-Length: 1000\r\n"))
        let part = pages.reply(to: .init(path: page + "app.ipa", headers: ["range": "bytes=100-199"]))
        #expect(part.status == 206)
        #expect(part.body == .file(file, offset: 100, length: 100))
        #expect(part.headers["Content-Range"] == "bytes 100-199/1000")
        #expect(pages.reply(to: .init(path: page + "app.ipa", headers: ["range": "bytes=2000-"])).status == 416)
    }

    @Test("A Range header names one run of bytes", arguments: [
        ("bytes=0-99", 0, 99), ("bytes=900-", 900, 999), ("bytes=-100", 900, 999), ("bytes=990-5000", 990, 999), ("bytes=-5000", 0, 999),
    ])
    func range(header: String, first: Int64, last: Int64) {
        #expect(MirrorBuildPages.range(header, of: 1000) == first...last)
    }

    @Test("A Range header that is not one run of bytes inside the file names nothing", arguments: ["bytes=1000-", "bytes=5-2", "bytes=0-1,5-6", "lines=1-2", "bytes=-0", "bytes=a-b"])
    func noRange(header: String) {
        #expect(MirrorBuildPages.range(header, of: 1000) == nil)
    }

    @Test("The list shows every build; nothing else is answered, and nothing but GET and HEAD")
    func routes() throws {
        let pages = MirrorBuildPages(store: try store(), origin: Self.origin)
        let index = text(pages.reply(to: .init(path: "/")))
        #expect(index.contains("href=\"\(Self.origin)\(page)\""))
        #expect(index.contains("Trips 1.4 (32)"))
        for path in ["/apps", "/apps/\(Self.bundleID)/", "/apps/\(Self.bundleID)/ffffffffffffffffffffffffffffffff/", "/apps/../\(Self.buildID)/", page + "metadata.json",
                     page + "app.ipa/more", "/etc/passwd"] {
            #expect(pages.reply(to: .init(path: path)).status == 404, "\(path)")
        }
        #expect(pages.reply(to: .init(method: "POST", path: page)).status == 405)
        #expect(pages.reply(to: .init(method: "HEAD", path: page)).status == 200)
    }

    @Test("An address is kept without the slash at its end; text that is not a web address is not one")
    func origins() {
        #expect(MirrorBuildPages.origin(from: "https://mac.example.net:8443/") == "https://mac.example.net:8443")
        #expect(MirrorBuildPages.origin(from: " http://127.0.0.1:48174 ") == "http://127.0.0.1:48174")
        #expect(MirrorBuildPages.origin(from: "https://mac.example.net/axe") == "https://mac.example.net/axe")
        for text in ["mac.example.net", "ftp://mac.example.net", "https://", "https://mac.example.net/?x=1", "https://me@mac.example.net"] {
            #expect(MirrorBuildPages.origin(from: text) == nil, "\(text)")
        }
    }

    @Test("A running host's record gives each build its address; one left by a host that has gone is not believed")
    func record() throws {
        let store = try store()
        #expect(MirrorBuildPages.record(in: store) == nil)
        let build = try #require(store.build(bundleID: Self.bundleID, buildID: Self.buildID))
        try MirrorBuildPages.write(.init(origin: Self.origin, port: 48174, pid: getpid()), in: store)
        #expect(MirrorBuildPages.record(in: store)?.url(of: build) == Self.origin + page)
        // The record is not taken for a build.
        #expect(store.list().count == 1)
        try MirrorBuildPages.write(.init(origin: nil, port: 50001, pid: getpid()), in: store)
        #expect(MirrorBuildPages.record(in: store)?.url(of: build) == "http://127.0.0.1:50001" + page)
        // No process has this ID: the largest a process ID can be is far below it.
        try MirrorBuildPages.write(.init(origin: Self.origin, port: 48174, pid: 2_000_000_000), in: store)
        #expect(MirrorBuildPages.record(in: store) == nil)
        MirrorBuildPages.clearRecord(in: store)
        #expect(FileManager.default.fileExists(atPath: MirrorBuildPages.recordURL(in: store).path), "another process's record is left alone")
        try MirrorBuildPages.write(.init(origin: nil, port: 1, pid: getpid()), in: store)
        MirrorBuildPages.clearRecord(in: store)
        #expect(!FileManager.default.fileExists(atPath: MirrorBuildPages.recordURL(in: store).path))
    }

    @Test("The server answers a real request on this Mac with the page and with part of the app")
    func server() async throws {
        let store = try store(size: 600_000)
        let server = MirrorBuildPagesServer(pages: MirrorBuildPages(store: store, origin: Self.origin))
        let port = try server.start(port: 0)
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let (html, pageReply) = try await URLSession.shared.data(from: try #require(URL(string: base + page)))
        #expect((pageReply as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: html, as: UTF8.self).contains("itms-services://"))
        let (app, appReply) = try await URLSession.shared.data(from: try #require(URL(string: base + page + "app.ipa")))
        #expect((appReply as? HTTPURLResponse)?.statusCode == 200)
        #expect(app == Data((0..<600_000).map { UInt8($0 % 251) }))
        var ranged = URLRequest(url: try #require(URL(string: base + page + "app.ipa")))
        ranged.setValue("bytes=300000-300009", forHTTPHeaderField: "Range")
        let (part, partReply) = try await URLSession.shared.data(for: ranged)
        #expect((partReply as? HTTPURLResponse)?.statusCode == 206)
        #expect(part == Data((300_000..<300_010).map { UInt8($0 % 251) }))
    }
}
#endif
