#if AXE_MIRROR
import Foundation
import Network

/// The builds in AXe's store as web pages: one for each build, with an Install button, and a list
/// of them all. It is a second way to the same builds, beside the list in the AXe Mirror app, for
/// when the app is not there to install from: a first install, or a copy iOS will not replace.
///
/// A host serves them on this Mac alone (`MirrorBuildPagesServer`, on 127.0.0.1). iOS installs an
/// app only from an HTTPS address whose certificate it trusts, so whatever makes this Mac reachable
/// from the device (a private network's HTTPS proxy, say) stands in front, and AXe neither knows
/// nor cares which: it is told the address the pages are reached at (`origin`), or works it out
/// from what the proxy says of each request.
struct MirrorBuildPages: Sendable {
    static let defaultPort = MirrorBuildPagesDefaults.port

    let store: MirrorBuildStore
    /// The address a device reaches the pages at, such as `https://mac.example.net:8443`, when the
    /// host was told it. Without it, each request's own address is used.
    var origin: String?
    /// This Mac's name, for the foot of each page.
    var hostName = Host.current().localizedName ?? "this Mac"

    // MARK: Requests and replies

    struct Request: Equatable, Sendable {
        var method: String
        /// The path, decoded, without its query.
        var path: String
        /// The headers, their names in lower case.
        var headers: [String: String] = [:]

        /// Reads the head of an HTTP request: its first line and its headers.
        init?(head: String) {
            var lines = head.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
            guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return nil }
            method = String(first[0])
            let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard target.hasPrefix("/"), let decoded = target.removingPercentEncoding else { return nil }
            path = decoded
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }

        init(method: String = "GET", path: String, headers: [String: String] = [:]) {
            self.method = method
            self.path = path
            self.headers = headers
        }
    }

    enum Body: Equatable, Sendable {
        case data(Data)
        /// Part of a file: the bytes from `offset`, `length` of them.
        case file(URL, offset: Int64, length: Int64)
    }

    struct Reply: Equatable, Sendable {
        var status: Int
        var type: String
        var body: Body
        var headers: [String: String] = [:]

        var length: Int64 {
            switch body {
            case .data(let data): return Int64(data.count)
            case .file(_, _, let length): return length
            }
        }

        static func text(_ status: Int, _ text: String) -> Reply {
            Reply(status: status, type: "text/plain; charset=utf-8", body: .data(Data((text + "\n").utf8)))
        }

        /// The reply's first line and headers, as they go on the wire.
        var head: Data {
            let reasons = [200: "OK", 206: "Partial Content", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed", 416: "Range Not Satisfiable"]
            var lines = ["HTTP/1.1 \(status) \(reasons[status] ?? "OK")", "Content-Type: \(type)", "Content-Length: \(length)",
                         "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "Connection: close"]
            for (name, value) in headers.sorted(by: { $0.key < $1.key }) { lines.append("\(name): \(value)") }
            return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        }
    }

    // MARK: Addresses

    /// The path of a build's page. A bundle ID and a build ID hold nothing that needs escaping.
    static func path(of build: MirrorPublishedBuild) -> String { path(bundleID: build.bundleID, buildID: build.buildID) }
    static func path(bundleID: String, buildID: String) -> String { "/apps/\(bundleID)/\(buildID)/" }

    /// Where a device can open this store's build pages, while a host serves them at an HTTPS
    /// address: iOS installs from nothing else. Nil otherwise. A build's page is this and its `path`.
    static func deviceOrigin(in store: MirrorBuildStore) -> String? {
        guard let origin = record(in: store)?.origin, origin.lowercased().hasPrefix("https://") else { return nil }
        return origin
    }

    /// An origin as it is kept: `scheme://host[:port][/prefix]`, with no slash at its end. Nil for
    /// text that is not the address of a web page.
    static func origin(from text: String) -> String? { MirrorBuildPagesDefaults.origin(from: text) }

    /// The address the request was made to, as the device knows it: what the host was told, or
    /// else what the proxy in front says of the request, or else the request's own Host.
    func origin(of request: Request) -> String {
        if let origin { return origin }
        let scheme = request.headers["x-forwarded-proto"].map { $0.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "http" } ?? "http"
        let host = request.headers["x-forwarded-host"] ?? request.headers["host"] ?? "127.0.0.1:\(Self.defaultPort)"
        let named = host.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? host
        // A Host is only ever a name, an address and a port: anything else is not put into a page.
        let safe = named.range(of: #"^[A-Za-z0-9.\-\[\]:]{1,255}$"#, options: .regularExpression) != nil
        return (scheme == "https" ? "https" : "http") + "://" + (safe ? named : "127.0.0.1:\(Self.defaultPort)")
    }

    // MARK: Answering

    func reply(to request: Request) -> Reply {
        guard ["GET", "HEAD"].contains(request.method) else { return .text(405, "Only GET and HEAD are answered here.") }
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let origin = origin(of: request)
        if parts.isEmpty { return html(index(origin: origin)) }
        guard parts.count >= 3, parts.count <= 4, parts[0] == "apps", let build = store.build(bundleID: parts[1], buildID: parts[2]) else {
            return .text(404, "There is no such page. The list of builds is at \(origin)/")
        }
        let base = origin + Self.path(of: build)
        switch parts.count == 4 ? parts[3] : "" {
        case "":
            return html(page(for: build, origin: origin))
        case "manifest.plist":
            return Reply(status: 200, type: "text/xml; charset=utf-8", body: .data(Self.manifest(for: build, package: base + "app.ipa")))
        case "app.ipa":
            return package(of: build, range: request.headers["range"])
        default:
            return .text(404, "There is no such page. The build's page is at \(base)")
        }
    }

    private func html(_ text: String) -> Reply {
        Reply(status: 200, type: "text/html; charset=utf-8", body: .data(Data(text.utf8)))
    }

    /// The build's IPA, or the part of it asked for. iOS asks for the whole of it; a browser or a
    /// download that was cut short asks for a part.
    private func package(of build: MirrorPublishedBuild, range: String?) -> Reply {
        let file = store.folder(bundleID: build.bundleID, buildID: build.buildID).appendingPathComponent("app.ipa")
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value, size > 0 else {
            return .text(404, "The build's app is no longer on this Mac.")
        }
        let name = "\(build.bundleID)-\(build.buildNumber).ipa"
        var headers = ["Accept-Ranges": "bytes", "Content-Disposition": "attachment; filename=\"\(name)\""]
        guard let range else { return Reply(status: 200, type: "application/octet-stream", body: .file(file, offset: 0, length: size), headers: headers) }
        guard let wanted = Self.range(range, of: size) else {
            return Reply(status: 416, type: "text/plain; charset=utf-8", body: .data(Data()), headers: ["Content-Range": "bytes */\(size)"])
        }
        headers["Content-Range"] = "bytes \(wanted.lowerBound)-\(wanted.upperBound)/\(size)"
        return Reply(status: 206, type: "application/octet-stream", body: .file(file, offset: wanted.lowerBound, length: wanted.upperBound - wanted.lowerBound + 1), headers: headers)
    }

    /// One range of a file's bytes, as a Range header names it: `bytes=0-99`, `bytes=100-`, or the
    /// last few with `bytes=-100`. Nil for more than one range, or one outside the file.
    static func range(_ header: String, of size: Int64) -> ClosedRange<Int64>? {
        guard header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let ends = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2 else { return nil }
        if ends[0].isEmpty {
            guard let last = Int64(ends[1]), last > 0 else { return nil }
            return max(0, size - last)...(size - 1)
        }
        guard let first = Int64(ends[0]), first >= 0, first < size else { return nil }
        if ends[1].isEmpty { return first...(size - 1) }
        guard let last = Int64(ends[1]), last >= first else { return nil }
        return first...min(last, size - 1)
    }

    /// What iOS reads to install the build: where the app is, and what it is.
    static func manifest(for build: MirrorPublishedBuild, package: String) -> Data {
        let item: [String: Any] = [
            "assets": [["kind": "software-package", "url": package]],
            "metadata": ["bundle-identifier": build.bundleID, "bundle-version": build.version, "kind": "software", "title": build.name],
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: ["items": [item]], format: .xml, options: 0)) ?? Data()
    }

    // MARK: The pages

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    /// A build's time of publishing, as a person reads it on this Mac's clock.
    static func published(_ build: MirrorPublishedBuild) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        guard let date = parser.date(from: build.publishedAt) ?? plain.date(from: build.publishedAt) else { return build.publishedAt }
        let words = DateFormatter()
        words.locale = Locale(identifier: "en_GB")
        words.dateFormat = "d MMM yyyy, HH:mm"
        return words.string(from: date)
    }

    private static let style = """
    :root{color-scheme:light dark;--ink:#111;--soft:#666;--card:#f3f3f5;--line:#e2e2e6;--blue:#0a6cff}
    @media(prefers-color-scheme:dark){:root{--ink:#f2f2f2;--soft:#9a9aa2;--card:#1c1c1f;--line:#2c2c30;--blue:#3d8bff}}
    *{box-sizing:border-box}
    body{margin:0;font:17px/1.45 -apple-system,system-ui,sans-serif;color:var(--ink);background:Canvas;-webkit-text-size-adjust:100%}
    main{max-width:36rem;margin:0 auto;padding:2rem 1.25rem 3rem}
    h1{font-size:1.6rem;margin:0 0 .15rem}
    h2{font-size:1rem;color:var(--soft);font-weight:600;margin:2rem 0 .5rem}
    p{margin:.4rem 0}
    .soft{color:var(--soft)}
    .card{background:var(--card);border-radius:14px;padding:1rem 1.1rem}
    .notes{white-space:pre-wrap;overflow-wrap:anywhere}
    a.install{display:block;margin:1.5rem 0 .6rem;padding:.9rem 1rem;border-radius:14px;background:var(--blue);color:#fff;text-align:center;text-decoration:none;font-weight:600;font-size:1.1rem}
    dl{margin:0;display:grid;grid-template-columns:auto 1fr;gap:.55rem 1rem}
    dt{color:var(--soft)}
    dd{margin:0;text-align:right;overflow-wrap:anywhere}
    ul{list-style:none;margin:0;padding:0}
    li a{display:block;padding:.9rem 1.1rem;color:inherit;text-decoration:none;border-bottom:1px solid var(--line)}
    li:last-child a{border-bottom:0}
    .warn{border:1px solid var(--line);border-radius:14px;padding:.8rem 1rem;margin:1rem 0}
    footer{margin-top:2.5rem;font-size:.85rem;color:var(--soft)}
    footer a{color:inherit}
    """

    private func document(title: String, body: String, origin: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex">
        <title>\(Self.escaped(title))</title>
        <style>\(Self.style)</style>
        </head>
        <body>
        <main>
        \(body)
        <footer>Served by axe remote on \(Self.escaped(hostName)). The app comes straight from that Mac, which must stay awake and running axe remote.</footer>
        </main>
        </body>
        </html>

        """
    }

    /// Said on a page opened over plain HTTP, where its Install button cannot work.
    private func plainWarning(origin: String) -> String {
        origin.hasPrefix("https://") ? "" : """
        <p class="warn">This page was opened over HTTP. iOS installs an app only from an HTTPS address it trusts, so Install will not work from here. Open the page at the HTTPS address in front of this Mac.</p>
        """
    }

    func page(for build: MirrorPublishedBuild, origin: String) -> String {
        let link = MirrorBuild.installURL(manifest: origin + Self.path(of: build) + "manifest.plist") ?? ""
        let size = ByteCountFormatter.string(fromByteCount: Int64(build.sizeBytes), countStyle: .file)
        let notes = build.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = """
        <h1>\(Self.escaped(build.name))</h1>
        <p class="soft">Version \(Self.escaped(build.versionText))</p>
        \(plainWarning(origin: origin))
        <a class="install" href="\(Self.escaped(link))">Install</a>
        <p class="soft">Open this page in Safari on the iPhone or iPad, tap Install, then confirm when iOS asks. The app appears on the Home Screen.</p>
        \(notes.isEmpty ? "" : "<h2>What’s new</h2>\n<div class=\"card notes\">\(Self.escaped(notes))</div>")
        <h2>Details</h2>
        <div class="card"><dl>
        <dt>Version</dt><dd>\(Self.escaped(build.version))</dd>
        <dt>Build</dt><dd>\(Self.escaped(build.buildNumber))</dd>
        <dt>Published</dt><dd>\(Self.escaped(Self.published(build)))</dd>
        \(build.group.map { "<dt>Group</dt><dd>\(Self.escaped($0))</dd>" } ?? "")
        <dt>Size</dt><dd>\(Self.escaped(size))</dd>
        \(build.installedSizeBytes.map { "<dt>Installed size</dt><dd>\(Self.escaped(MirrorInstallRoom.size($0)))</dd>" } ?? "")
        <dt>Needs</dt><dd>iOS \(Self.escaped(build.minimumOS)) or later</dd>
        <dt>Signed for</dt><dd>\(build.deviceCount) registered device\(build.deviceCount == 1 ? "" : "s")</dd>
        <dt>Bundle ID</dt><dd>\(Self.escaped(build.bundleID))</dd>
        </dl></div>
        <p class="soft"><a href="\(Self.escaped(origin))/">All builds on this Mac</a></p>
        """
        return document(title: "\(build.name) \(build.versionText)", body: body, origin: origin)
    }

    func index(origin: String) -> String {
        let builds = store.list()
        let rows = builds.map { build -> String in
            let first = build.notes.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return """
            <li><a href="\(Self.escaped(origin + Self.path(of: build)))"><strong>\(Self.escaped(build.name)) \(Self.escaped(build.versionText))</strong><br>\
            <span class="soft">\(build.group.map { Self.escaped($0) + " · " } ?? "")\(Self.escaped(Self.published(build)))\(first.isEmpty ? "" : " · " + Self.escaped(first))</span></a></li>
            """
        }
        let body = """
        <h1>Builds</h1>
        <p class="soft">The builds \(Self.escaped(hostName)) offers to install, newest first.</p>
        \(plainWarning(origin: origin))
        \(builds.isEmpty ? "<p>No builds are published. Publish one with axe remote build or axe remote publish.</p>" : "<div class=\"card\" style=\"padding:0\"><ul>\n\(rows.joined(separator: "\n"))\n</ul></div>")
        """
        return document(title: "Builds on \(hostName)", body: body, origin: origin)
    }

    // MARK: What a running host leaves for the other commands

    /// Where a running host's pages are, kept in the store while it runs so that the commands that
    /// publish and list builds can give each build's address.
    struct Record: Codable, Equatable, Sendable {
        var origin: String?
        var port: Int
        var pid: Int32

        /// The address to give for the pages: the one the host was told, or this Mac's own.
        var address: String { origin ?? "http://127.0.0.1:\(port)" }
        func url(of build: MirrorPublishedBuild) -> String { address + MirrorBuildPages.path(of: build) }
    }

    static func recordURL(in store: MirrorBuildStore) -> URL { store.root.appendingPathComponent(".web.json") }

    /// The pages of the host that is serving this store now, if one is.
    static func record(in store: MirrorBuildStore) -> Record? {
        guard let data = try? Data(contentsOf: recordURL(in: store)), let record = try? JSONDecoder().decode(Record.self, from: data),
              record.pid > 0, kill(record.pid, 0) == 0 || errno == EPERM else { return nil }
        return record
    }

    static func write(_ record: Record, in store: MirrorBuildStore) throws {
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: recordURL(in: store), options: .atomic)
    }

    /// Removes the record, if it is this process's own.
    static func clearRecord(in store: MirrorBuildStore) {
        guard let data = try? Data(contentsOf: recordURL(in: store)), let record = try? JSONDecoder().decode(Record.self, from: data),
              record.pid == getpid() else { return }
        try? FileManager.default.removeItem(at: recordURL(in: store))
    }
}

/// Serves `MirrorBuildPages` over HTTP on this Mac alone. One request for each connection, which is
/// then closed: a page, a manifest or an app, a few times a day.
final class MirrorBuildPagesServer: @unchecked Sendable {
    private let pages: MirrorBuildPages
    private let queue = DispatchQueue(label: "axe.mirror.build-pages")
    private var listener: NWListener?
    /// Called with each request answered: its method, path and the reply's status.
    var onRequest: (@Sendable (String, String, Int) -> Void)?

    init(pages: MirrorBuildPages) { self.pages = pages }

    /// Starts listening on 127.0.0.1, and returns once it is, with the port: the one asked for, or
    /// the one the system chose when 0 was asked for.
    func start(port: Int) throws -> Int {
        guard (0...65535).contains(port), let wanted = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw CLIError(errorDescription: "\(port) is not a port.", code: .invalidArguments)
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: wanted)
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch {
            throw CLIError(errorDescription: "The builds' web pages could not be served on port \(port): \(error.localizedDescription)", code: .commandFailed)
        }
        let ready = DispatchSemaphore(value: 0)
        let failure = MirrorLastValue()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error), .waiting(let error):
                _ = failure.changed(to: [error.localizedDescription])
                ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, failure.current == nil, let chosen = listener.port?.rawValue else {
            listener.cancel()
            let reason = failure.current?.first ?? "it did not start in time"
            throw CLIError(errorDescription: "The builds' web pages could not be served on port \(port): \(reason). Another axe remote host may be serving them; --web-port chooses another port.", code: .commandFailed)
        }
        self.listener = listener
        return Int(chosen)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(from: connection, so: Data())
        // A connection that sends nothing, or stops part of the way through, is not kept for ever.
        queue.asyncAfter(deadline: .now() + 600) { connection.cancel() }
    }

    private func read(from connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, ended, error in
            guard let self else { return connection.cancel() }
            var head = far
            if let data { head.append(data) }
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                let text = String(decoding: head[..<end.lowerBound], as: UTF8.self)
                guard let request = MirrorBuildPages.Request(head: text) else {
                    return self.send(.text(400, "That is not a request this page understands."), method: "GET", path: "?", to: connection)
                }
                return self.send(self.pages.reply(to: request), method: request.method, path: request.path, to: connection)
            }
            if ended || error != nil || head.count > 32 * 1024 { return connection.cancel() }
            self.read(from: connection, so: head)
        }
    }

    private func send(_ reply: MirrorBuildPages.Reply, method: String, path: String, to connection: NWConnection) {
        onRequest?(method, path, reply.status)
        let close: @Sendable () -> Void = {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
        connection.send(content: reply.head, completion: .contentProcessed { [queue] error in
            guard error == nil, method != "HEAD" else { return close() }
            switch reply.body {
            case .data(let data):
                connection.send(content: data, completion: .contentProcessed { _ in close() })
            case .file(let file, let offset, let length):
                guard let handle = try? FileHandle(forReadingFrom: file), (try? handle.seek(toOffset: UInt64(offset))) != nil else { return close() }
                Self.stream(handle, left: length, to: connection, on: queue, then: close)
            }
        })
    }

    /// Sends a file a piece at a time, each when the one before has gone, so that an app of some
    /// gigabytes is never held in memory.
    private static func stream(_ handle: FileHandle, left: Int64, to connection: NWConnection, on queue: DispatchQueue, then close: @escaping @Sendable () -> Void) {
        guard left > 0, let piece = try? handle.read(upToCount: Int(min(left, 256 * 1024))), !piece.isEmpty else {
            try? handle.close()
            return close()
        }
        connection.send(content: piece, completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                return connection.cancel()
            }
            queue.async { stream(handle, left: left - Int64(piece.count), to: connection, on: queue, then: close) }
        })
    }
}
#endif
