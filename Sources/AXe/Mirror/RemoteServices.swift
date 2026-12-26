import Darwin
import Foundation

/// One supervisor per service. Only the supervisor can signal its own, unreaped
/// child. PID values in status files and process listings are for display only.
enum RemoteServices {
    /// `server` is the Mirror host (`axe remote`): simulators and builds for AXe Mirror.
    /// `bridge` is the device VPN and Xcode's link through it.
    enum Service: String, Sendable { case server, bridge }

    /// A device connected to a service now.
    struct Device: Codable, Equatable, Sendable {
        var id: String
        var name: String
        /// The simulator it has open.
        var simulator: String?
        /// "direct" or "relay".
        var path: String?
    }

    struct Activity: Codable, Equatable, Sendable {
        var at: Date
        var text: String
    }

    /// A device on this network that asked for a pairing code, and when (see `MirrorNearby`).
    struct PairRequest: Codable, Equatable, Sendable {
        var name: String
        var at: Date
    }

    /// The code of a first-time pairing with Xcode that is under way: what Xcode would show in
    /// a window on this Mac, for a Mac with nobody at its screen. Apple's pairing service made
    /// it, for one try; it is typed on the device.
    struct XcodePairing: Codable, Equatable, Sendable {
        var code: String
        /// The code as a person reads it, "012 345", for whoever shows it by itself.
        var shown: String?
        /// What to say beside a code shown by itself.
        var prompt: String?

        init(code: String, device: String) {
            self.code = code
            shown = PairingEvent.spaced(code)
            prompt = "Type it on \(device) to pair it with Xcode."
        }
    }

    /// `state` is one of stopped, starting, running, ready, connected, waiting, offline, failed
    /// and external. `step` names what a waiting bridge is waiting for.
    struct Entry: Codable, Equatable, Sendable {
        var state: String
        var detail: String?
        var pid: Int?
        var step: String?
        var devices: [Device]?
        var activity: [Activity]?
        /// A device has a simulator open, or Xcode is moving data through the bridge.
        var busy: Bool?
        /// The last device that asked the server for a pairing code, for whoever watches to show one.
        var pairRequest: PairRequest?
        /// The device the bridge was started for, which is the only one it serves until it is stopped.
        var forDevice: Device?
        /// A first-time pairing of that device with Xcode is under way, and this is its code.
        var xcodePairing: XcodePairing?
        /// Whether Xcode on this Mac trusts that device, as far as the running bridge knows:
        /// "unknown" while a bridge that finds its device over the VPN is finding out, then
        /// "paired", "notPaired", "pairing" while a code is waiting to be typed, or "pairFailed"
        /// after a try that did not finish. None when there was nothing to find out.
        var xcodeState: String?
        /// The bridge's state in a word or two, for a row in a menu: "Waiting for iPhone",
        /// "Enter the code", "Connected". Said here so that every place that shows it agrees.
        var title: String?
        /// How that stands: "good" when there is nothing to do, "busy" while something is
        /// under way, "warn" while it waits on a person. Present with `title`.
        var tone: String?

        init(_ state: String, _ detail: String? = nil, pid: Int? = nil) {
            self.state = state
            self.detail = detail
            self.pid = pid
        }

        /// This entry with the bridge's title and tone worked out from the rest of it.
        func titled() -> Entry {
            var entry = self
            let busy = entry.busy == true
            let standing: (String?, String?) = switch (state, step) {
            case ("starting", _), ("running", _): ("Starting", "busy")
            case ("waiting", "developerVPN"): ("Waiting for iPhone", "warn")
            case ("waiting", "reconnect"), ("waiting", "pairUnavailable"), ("failed", _): ("Needs attention", "warn")
            // Done on the device, in Settings: the code it asks for is made here.
            case ("waiting", "pairXcode"): (xcodePairing == nil ? "Pair in Settings" : "Enter the code", "warn")
            case ("waiting", _): ("Setting up", "warn")
            // Xcode has the device on this network and nothing is being connected: the bridge
            // takes over by itself when the device is on another one.
            case ("connected", "here"): ("Ready", "good")
            case ("connected", _): ("Connecting", "busy")
            case ("ready", _): busy ? ("In use", "busy") : ("Connected", "good")
            // Stopped, or started outside service control: whoever shows it says so itself.
            case ("stopped", _), ("external", _): (nil, nil)
            default: ("Running", "good")
            }
            (entry.title, entry.tone) = standing
            return entry
        }

        /// Up, or on its way up: not stopped and not failed.
        var isRunning: Bool { state != "stopped" && state != "failed" }
    }

    struct Status: Codable, Equatable, Sendable {
        /// Raised when a reader of an older shape could no longer read this one.
        var schema = 1
        var axe = VERSION
        let server: Entry
        let bridge: Entry
        /// False, and only then present, when no valid Xcode is selected on this Mac: neither
        /// service can start until one is, with `xcode-select`.
        var xcodeSelected: Bool?
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Sent once through an anonymous pipe. Never write arguments or raw events to disk.
    private struct Job: Codable {
        let id: UUID
        let executable: URL
        var arguments: [String]
        /// The bridge's device, by name, for the status to say.
        var label: String?
        /// The bridge's device as it is paired, for telling it from another that asks.
        var target: String?
        /// Start the host again when it stops by itself, for a Mac with nobody to do it.
        var keepRunning: Bool?
    }

    /// How long to wait before starting a host again, given how many times in a row it has
    /// stopped soon after starting: 2 s, doubling to a minute. It is never given up on, since a
    /// Mac in a data centre has nobody to start it again, and a try a minute costs nothing.
    static func restartDelay(afterFailures count: Int) -> Int {
        min(60, 2 << min(max(count, 1) - 1, 5))
    }

    /// A run that lasted this long was working: what stopped it is new, and tried again at once.
    static let settledAfter: Duration = .seconds(60)

    private struct Record: Codable {
        let id: UUID
        let entry: Entry
    }

    final class Lease {
        private var descriptor: Int32
        private var parent: DispatchSourceProcess?

        fileprivate init(_ descriptor: Int32) { self.descriptor = descriptor }

        /// If the supervisor crashes, stop this managed host with the same
        /// signal as a normal shutdown. A foreground host never installs this.
        fileprivate init(watching pid: pid_t) throws {
            descriptor = -1
            guard pid > 1, getppid() == pid else { throw Failure("The remote supervisor exited.") }
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
            source.setEventHandler { kill(getpid(), SIGTERM) }
            source.resume()
            parent = source
            guard getppid() == pid else { throw Failure("The remote supervisor exited.") }
        }

        func close() {
            parent?.cancel()
            parent = nil
            if descriptor >= 0 {
                Darwin.close(descriptor)
                descriptor = -1
            }
        }

        deinit { close() }
    }

    private struct Files {
        let service: Service
        let root: URL

        init(_ service: Service) throws {
            self.service = service
            root = RemoteHome.root.appending(path: "remote-services")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func file(_ suffix: String) -> URL { root.appending(path: "\(service.rawValue).\(suffix)") }

        /// When the status file was last written, for a watcher to know that it has changed.
        var written: Date? {
            (try? FileManager.default.attributesOfItem(atPath: file("json").path))?[.modificationDate] as? Date
        }

        /// Serialize short control operations separately from the lifetime lock.
        func control() throws -> Lease {
            guard let lease = try lock("control", wait: true) else { throw Failure("Cannot lock remote controls.") }
            return lease
        }

        func claim() throws -> Lease? { try lock("running", wait: false) }

        private func lock(_ name: String, wait: Bool) throws -> Lease? {
            let fd = open(file(name).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw Failure("Cannot open the \(service.rawValue) lock.") }
            if flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 { return Lease(fd) }
            let busy = errno == EWOULDBLOCK
            close(fd)
            if busy && !wait { return nil }
            throw Failure("Cannot lock \(service.rawValue).")
        }

        func record() throws -> Record? {
            do {
                return try RemoteServices.decoder.decode(Record.self, from: Data(contentsOf: file("json")))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return nil
            }
        }

        func save(_ id: UUID, _ entry: Entry) throws {
            try RemoteServices.encoder.encode(Record(id: id, entry: entry)).write(to: file("json"), options: .atomic)
        }

        func stopFile(_ id: UUID) -> URL { file("stop." + id.uuidString) }

        func current() throws -> Entry {
            guard let lease = try claim() else { return try record()?.entry ?? Entry("starting") }
            defer { lease.close() }
            if let pid = try RemoteServices.external(service) {
                return Entry("external", "Started outside AXe service control.", pid: pid)
            }
            if let previous = try record()?.entry, previous.state == "failed" {
                return Entry("failed", previous.detail)
            }
            return Entry("stopped")
        }
    }

    /// Recognize hosts started by earlier AXe versions and the standalone VPN host.
    /// A match can only prevent a duplicate start. It never grants control.
    private static func external(_ service: Service) throws -> Int? {
        // A folder of its own is shared only by commands that take its locks.
        guard !RemoteHome.isOwn else { return nil }
        let pattern = service == .server
            ? "^(.*/)?axe (remote|mirror)( start| mirror)?( --.*)?$"
            : "^(.*/)?axe-vpn-host serve [0-9a-f]{64}( --hold-first-open)?( --control)?$"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-U", String(getuid()), "-fl", pattern]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let result = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw Failure("Cannot check for existing \(service.rawValue) hosts.")
        }
        for row in String(decoding: result, as: UTF8.self).split(separator: "\n") {
            let args = row.split(whereSeparator: \.isWhitespace)
            guard let first = args.first, let pid = pid_t(first), pid != getpid() else { continue }
            // A shell script can contain the full command as an argument.
            // Check the process name before reporting an external host.
            var name = [CChar](repeating: 0, count: 64)
            guard proc_name(pid, &name, UInt32(name.count)) > 0,
                  String(cString: name) == (service == .server ? "axe" : "axe-vpn-host") else { continue }
            if service == .server, args.contains(where: { arg in
                ["--demo", "--key-file", "--viewers-file", "--allow-unpaired"].contains(String(arg.prefix { $0 != "=" }))
            }) { continue }
            return Int(pid)
        }
        return nil
    }

    static func foreground(_ service: Service) throws -> Lease {
        let prefix = service.rawValue + ":"
        if let parent = ProcessInfo.processInfo.environment["AXE_REMOTE_PARENT"], parent.hasPrefix(prefix),
           let pid = pid_t(parent.dropFirst(prefix.count)) {
            return try Lease(watching: pid)
        }
        let files = try Files(service)
        let control = try files.control()
        defer { control.close() }
        guard let running = try files.claim(), try external(service) == nil else {
            throw Failure("A \(service.rawValue) host is already running.")
        }
        try files.save(UUID(), Entry("external", "Started in the foreground.", pid: Int(getpid())))
        return running
    }

    private static let watchMark = "watch.lock"

    /// Whether something is watching the status as it changes: the AXe app does, for as long as it
    /// is open, and it is what shows a pairing code when a device nearby asks for one.
    static func isWatched() -> Bool {
        guard let root = try? Files(.server).root else { return false }
        let mark = open(root.appending(path: watchMark).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard mark >= 0 else { return false }
        defer { close(mark) }
        // A watcher shares the lock, so it cannot be taken alone while one is there.
        if flock(mark, LOCK_EX | LOCK_NB) == 0 {
            flock(mark, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// Whether this process is the server that `axe remote service` runs, whose events reach the status.
    static var isManagedServer: Bool {
        ProcessInfo.processInfo.environment["AXE_REMOTE_PARENT"]?.hasPrefix(Service.server.rawValue + ":") == true
    }

    static func status() throws -> Status {
        try Status(server: entry(.server), bridge: entry(.bridge), xcodeSelected: XcodeSelection.isValid ? nil : false)
    }

    /// One service's part of the status, for whoever needs only that.
    static func entry(_ service: Service) throws -> Entry {
        let files = try Files(service)
        let control = try files.control()
        defer { control.close() }
        let entry = try files.current()
        return service == .bridge ? entry.titled() : entry
    }

    /// Calls `changed` with the status now, and again each time it changes, until the process that
    /// started this one has gone. The status files are looked at four times a second and read when
    /// one has been written; everything is read again every two seconds, which is how a host that
    /// was killed, or one started outside service control, is noticed.
    static func watch(_ changed: (Status) -> Void) throws {
        let parent = getppid()
        let files = try [Files(.server), Files(.bridge)]
        // Held for as long as this watches: how the server knows that somebody is looking (`isWatched`).
        let watching = open(files[0].root.appending(path: watchMark).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if watching >= 0 { flock(watching, LOCK_SH) }
        defer { if watching >= 0 { close(watching) } }
        var last: Status?
        var stamps: [Date?] = []
        var read = ContinuousClock.now - .seconds(10)
        while getppid() == parent {
            let now = files.map(\.written)
            if now != stamps || ContinuousClock.now - read >= .seconds(2) {
                stamps = now
                read = ContinuousClock.now
                let current = try status()
                if current != last {
                    last = current
                    changed(current)
                }
            }
            usleep(250_000)
        }
    }

    /// Whether a state means the host got as far as running. One that fails as it starts says
    /// "failed" without ever having been up, and starting it again would fail the same way.
    static func isUp(_ state: String) -> Bool {
        state != "starting" && state != "failed"
    }

    @discardableResult
    static func start(_ service: Service, executable: URL, arguments: [String], label: String? = nil, target: String? = nil,
                      keepRunning: Bool = true) throws -> Entry {
        let files = try Files(service)
        let control = try files.control()
        defer { control.close() }
        let before = try files.current()
        guard before.state == "stopped" || (before.state == "failed" && before.pid == nil) else { return before }
        guard let axe = Bundle.main.executableURL else { throw Failure("Cannot locate AXe.") }
        let job = Job(id: UUID(), executable: executable, arguments: arguments, label: label, target: target,
                      keepRunning: keepRunning ? true : nil)
        let input = Pipe()
        let supervisor = Process()
        supervisor.executableURL = axe
        supervisor.arguments = ["remote", "worker", service.rawValue]
        supervisor.environment = ProcessInfo.processInfo.environment.merging(["AXE_REMOTE_JOB": job.id.uuidString]) { _, new in new }
        supervisor.standardInput = input
        supervisor.standardOutput = FileHandle.nullDevice
        supervisor.standardError = FileHandle.nullDevice
        try supervisor.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(job))
        try input.fileHandleForWriting.close()
        let grace = ContinuousClock.now + .milliseconds(800)
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            if let current = try files.record(), current.id == job.id {
                // Catch immediate configuration failures without waiting for a device.
                if current.entry.state != "starting" || ContinuousClock.now >= grace { return current.entry }
            }
            if !supervisor.isRunning {
                if let current = try files.record(), current.id == job.id { return current.entry }
                throw Failure("The \(service.rawValue) supervisor exited before startup.")
            }
            usleep(50_000)
        } while ContinuousClock.now < deadline
        try Data().write(to: files.stopFile(job.id))
        throw Failure("The \(service.rawValue) supervisor did not start.")
    }

    @discardableResult
    static func stop(_ service: Service) throws -> Entry {
        let files = try Files(service)
        let control = try files.control()
        defer { control.close() }
        let current = try files.current()
        if current.state == "external" || current.state == "stopped" { return current }
        if let idle = try files.claim() {
            defer { idle.close() }
            try files.save(UUID(), Entry("stopped"))
            return Entry("stopped")
        }
        guard let record = try files.record() else { throw Failure("Missing service status.") }
        try Data().write(to: files.stopFile(record.id))
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if let idle = try files.claim() {
                defer { idle.close() }
                // Report the outcome of this stop. A separate foreground host
                // can still appear in the next status query.
                if let final = try files.record(), final.id == record.id, final.entry.state == "failed" {
                    return Entry("failed", final.entry.detail)
                }
                return Entry("stopped")
            }
            usleep(100_000)
        } while ContinuousClock.now < deadline
        throw Failure("The \(service.rawValue) host has not stopped.")
    }

    /// `relaunch` is asked, before a host that stopped is started again, what to start it with:
    /// it is given what the host ran with and who it was for, and nil keeps that.
    static func worker(_ service: Service, relaunch: (([String], String?) -> [String]?)? = nil) throws {
        guard let token = ProcessInfo.processInfo.environment["AXE_REMOTE_JOB"] else {
            throw Failure("Start a service with axe remote service start.")
        }
        var job = try JSONDecoder().decode(Job.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard job.id.uuidString == token else { throw Failure("Invalid service request.") }
        let files = try Files(service)
        guard let lease = try files.claim() else { throw Failure("The service is already running.") }
        let stop = files.stopFile(job.id)
        defer { unlink(stop.path); lease.close() }
        guard !FileManager.default.fileExists(atPath: stop.path) else { return }
        signal(SIGHUP, SIG_IGN)
        let signals = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { try? Data().write(to: stop) }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        do {
            var failures = 0
            while true {
                let began = ContinuousClock.now
                let run = try supervise(job, files, stop)
                // A host that never came up is not started again: whatever is wrong with how it
                // was started is still wrong, and whoever started it is told so.
                guard job.keepRunning == true, run.final.state == "failed", run.cameUp else {
                    try files.save(job.id, run.final)
                    return
                }
                failures = ContinuousClock.now - began >= settledAfter ? 1 : failures + 1
                let wait = restartDelay(afterFailures: failures)
                var starting = Entry("starting", "\(run.final.detail ?? "It stopped unexpectedly.") Starting again in \(wait) second\(wait == 1 ? "" : "s").")
                starting.forDevice = run.final.forDevice
                try files.save(job.id, starting)
                let until = ContinuousClock.now + .seconds(wait)
                while ContinuousClock.now < until {
                    if FileManager.default.fileExists(atPath: stop.path) {
                        try files.save(job.id, Entry("stopped"))
                        return
                    }
                    usleep(200_000)
                }
                if let fresh = relaunch?(job.arguments, job.target) { job.arguments = fresh }
            }
        } catch {
            try files.save(job.id, Entry("failed", "The \(service.rawValue) could not be run."))
            throw error
        }
    }

    /// What a host wrote to standard error, for whoever has to find out why it stopped. Started
    /// afresh with each run, with the run before put aside as `.log.1`: a start that stopped at
    /// once is then still there to read after the start that worked. Past a megabyte the file
    /// is put aside the same way and begun again, so a host that runs for months keeps the last
    /// of what it said and no more.
    private final class Log: @unchecked Sendable {
        static let limit = 1 << 20
        private let url: URL
        private let lock = NSLock()
        private var size = 0
        private var file: FileHandle?

        init(_ url: URL) {
            self.url = url
            if ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 0 { putAside() }
            open()
        }

        private func putAside() {
            let old = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }

        private func open() {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            file = try? FileHandle(forWritingTo: url)
            size = 0
        }

        private func write(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            if size + data.count > Self.limit {
                try? file?.close()
                putAside()
                open()
            }
            try? file?.write(contentsOf: data)
            size += data.count
        }

        private var lastEvent = Data()

        /// Keeps one of the host's events, with the time, unless it only repeats the one before.
        /// The status file holds where a service is now; this is how it got there, which is what
        /// is needed when it stops part of the way.
        func event(_ line: Data) {
            guard !line.isEmpty, line != lastEvent else { return }
            lastEvent = line
            let time = Date().formatted(.iso8601.time(includingFractionalSeconds: false))
            write(Data("\(time) ".utf8) + line + Data([10]))
        }

        /// Reads until the host closes its end, on a thread of its own: a host must never wait
        /// for its log to be written.
        func follow(_ input: FileHandle) {
            Thread.detachNewThread { [self] in
                while true {
                    let data = input.availableData
                    if data.isEmpty { break }
                    write(data)
                }
            }
        }
    }

    /// A host that a service started says why it is stopping, when it stops with an error of its
    /// own before it ever ran. Whoever watches the service then shows that reason and not a guess.
    /// A build without Mirror has no host to start, so nothing to say.
    static func tellParent(why error: Error) {
        #if AXE_MIRROR
        guard ProcessInfo.processInfo.environment["AXE_REMOTE_PARENT"] != nil, !CLIErrorMapping.isArgumentParserError(error) else { return }
        MirrorHost.emit(["event": "error", "message": CLIErrorMapping.failure(for: error).message])
        #endif
    }

    /// Runs the host once, to its end. `cameUp`: it got as far as saying it was up.
    private static func supervise(_ job: Job, _ files: Files, _ stop: URL) throws -> (final: Entry, cameUp: Bool) {
        let process = Process()
        process.executableURL = job.executable
        process.arguments = job.arguments
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "AXE_REMOTE_JOB")
        environment["AXE_REMOTE_PARENT"] = "\(files.service.rawValue):\(getpid())"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let events = Pipe()
        process.standardOutput = events
        // Hosts send structured events on stdout. Diagnostic text can include
        // sensitive data, so it must never reach the status file or block a pipe:
        // it goes to a log of its own, which only the user can read.
        let diagnostics = Pipe()
        process.standardError = diagnostics
        try process.run()
        try? diagnostics.fileHandleForWriting.close()
        let log = Log(files.file("log"))
        log.follow(diagnostics.fileHandleForReading)
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        var report = RemoteServiceReport(service: files.service, pid: Int(process.processIdentifier), label: job.label, target: job.target)
        try files.save(job.id, report.entry)
        var cameUp = false
        var pending = Data()
        var bytes = [UInt8](repeating: 0, count: 16384)
        let input = events.fileHandleForReading
        var fd = pollfd(fd: input.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var stopping = false
        while true {
            if !stopping && process.isRunning && FileManager.default.fileExists(atPath: stop.path) {
                stopping = true
                process.terminate()
            }
            let result = poll(&fd, 1, 250)
            if result < 0 && errno != EINTR { throw Failure("Cannot read host events.") }
            guard result > 0 else {
                if !process.isRunning { break }
                continue
            }
            let count = read(fd.fd, &bytes, bytes.count)
            if count < 0 && errno != EINTR { throw Failure("Cannot read host events.") }
            if count <= 0 {
                if !process.isRunning { break }
                usleep(50_000)
                continue
            }
            pending.append(contentsOf: bytes.prefix(count))
            let previous = report.entry
            while let end = pending.firstIndex(of: 10) {
                // The bridge's steps depend on the phone, the network and Xcode's own daemon, and
                // a step that never comes leaves nothing in the status. The server's events name
                // people's devices and apps and are in its own log already, as text.
                if files.service == .bridge { log.event(Data(pending[..<end])) }
                report.consume(pending[..<end])
                pending.removeSubrange(...end)
            }
            if pending.count > 65536 { pending.removeAll() }
            if isUp(report.entry.state) { cameUp = true }
            if report.entry != previous { try files.save(job.id, report.entry) }
        }
        process.waitUntilExit()
        var final = stopping ? Entry("stopped") : report.exited(process.terminationStatus)
        if !stopping { final.forDevice = report.entry.forDevice }
        return (final, cameUp)
    }
}
