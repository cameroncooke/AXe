import Foundation

/// Everything the AXe app asks of `axe`. The app never talks to a device or a relay itself.
public protocol AxeControlling: Sendable {
    /// The status now and again each time it changes. Ends, or throws, when `axe` stops.
    func watch() -> AsyncThrowingStream<RemoteStatus, Error>
    /// `nearby` is whether the server tells devices on this network that this Mac can be paired with.
    func start(_ kind: ServiceKind, nearby: Bool) async throws
    func stop(_ kind: ServiceKind) async throws
    func devices() async throws -> [PairedDevice]
    func unpair(_ id: String) async throws
    func bridgeSetup(_ choice: BridgeChoice, capture: Bool) async throws -> BridgeSetup
    /// A pairing code, then the device that used it. Cancelling the stream withdraws the code.
    func pair() -> AsyncThrowingStream<PairEvent, Error>
    /// The signing key `axe` keeps for making a cloud agent's payload, if there is one.
    func signingStatus() async throws -> SigningStatus
    /// Has `axe` keep the key in this downloaded file. `keyID` is needed only when the file's name does not hold it.
    func addSigningKey(file: URL, issuerID: String, keyID: String?) async throws -> SigningStatus
    func removeSigningKey() async throws -> SigningStatus
    /// Has `axe` write the payload a cloud agent is given, at this file.
    func signingPayload(to file: URL) async throws -> SigningPayload
    /// The same payload as one line, for a saved cloud environment's secret.
    func signingSecret() async throws -> SigningSecret
}

/// Runs the `axe` command line tool: one process for each question, and one that stays for the status.
public struct ProcessAxeClient: AxeControlling {
    public let executable: URL
    /// Added to this process's own environment for every `axe` it runs.
    public let environment: [String: String]

    public init(executable: URL, environment: [String: String] = [:]) {
        self.executable = executable
        self.environment = environment
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public func watch() -> AsyncThrowingStream<RemoteStatus, Error> {
        let lines = Subprocess.lines(executable, ["remote", "status", "--json", "--watch"], environment)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        guard let status = try? Self.decoder.decode(RemoteStatus.self, from: Data(line.utf8)) else {
                            throw AxeProblem.tooOld(version: nil)
                        }
                        guard status.schema <= RemoteStatus.schema else {
                            throw AxeProblem.failed("This copy of axe (\(status.axe)) is newer than the AXe app. Update the app.")
                        }
                        continuation.yield(status)
                    }
                    continuation.finish()
                } catch let problem as AxeProblem {
                    continuation.finish(throwing: Self.asVersionProblem(problem))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// An `axe` from before the status command answers with its usage, which says it is too old.
    private static func asVersionProblem(_ problem: AxeProblem) -> AxeProblem {
        guard case .failed(let message) = problem else { return problem }
        let lowered = message.lowercased()
        return lowered.contains("usage:") || lowered.contains("unknown option") || lowered.contains("unexpected argument") ? .tooOld(version: nil) : problem
    }

    public func start(_ kind: ServiceKind, nearby: Bool) async throws {
        // The bridge may first look for the iPhone on this Mac's Wi-Fi, which takes up to a minute.
        let quiet = kind == .server && !nearby ? ["--no-nearby"] : []
        // The app starts a service that stops again itself, counts the tries and says when it
        // has given up: axe is told not to do the same behind it.
        try await run(["remote", "service", "start", kind.rawValue, "--no-restart"] + quiet, within: kind == .bridge ? 110 : 25)
    }

    public func stop(_ kind: ServiceKind) async throws {
        try await run(["remote", "service", "stop", kind.rawValue], within: 25)
    }

    public func devices() async throws -> [PairedDevice] {
        struct Listing: Decodable { let viewers: [PairedDevice] }
        return try decode(Listing.self, from: try await run(["remote", "devices", "--json"], within: 15)).viewers
    }

    public func unpair(_ id: String) async throws {
        try await run(["remote", "unpair", id], within: 15)
    }

    public func bridgeSetup(_ choice: BridgeChoice, capture: Bool) async throws -> BridgeSetup {
        var arguments = ["remote", "service", "setup", "bridge", "--json"]
        if let viewer = choice.viewer { arguments += ["--viewer", viewer] }
        if let udid = choice.udid { arguments += ["--udid", udid] }
        if capture { arguments.append("--capture") }
        return try decode(BridgeSetup.self, from: try await run(arguments, within: capture ? 110 : 40))
    }

    public func pair() -> AsyncThrowingStream<PairEvent, Error> {
        let lines = Subprocess.lines(executable, ["remote", "pair", "--json"], environment)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let dates = ISO8601DateFormatter()
                    for try await line in lines {
                        guard let event = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)) else { continue }
                        if event["event"] == "code", let code = event["code"], let link = event["link"],
                           let expires = event["expires"].flatMap(dates.date(from:)) {
                            continuation.yield(.code(code: code, link: link, expires: expires))
                        } else if event["event"] == "paired", let name = event["name"] {
                            continuation.yield(.paired(name: name))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func signingStatus() async throws -> SigningStatus {
        try await signing(["status"], as: SigningStatus.self)
    }

    public func addSigningKey(file: URL, issuerID: String, keyID: String?) async throws -> SigningStatus {
        let named = keyID.map { ["--key-id", $0] } ?? []
        return try await signing(["add", "--key", file.path, "--issuer-id", issuerID] + named, as: SigningStatus.self)
    }

    public func removeSigningKey() async throws -> SigningStatus {
        try await signing(["remove"], as: SigningStatus.self)
    }

    public func signingPayload(to file: URL) async throws -> SigningPayload {
        try await signing(["payload", "--to", file.path], as: SigningPayload.self)
    }

    public func signingSecret() async throws -> SigningSecret {
        try await signing(["payload", "--secret"], as: SigningSecret.self)
    }

    /// An `axe` from before `axe signing` answers with its usage, which says it is too old.
    /// macOS may ask the person to let `axe` use the Keychain, so these wait as long as a person takes.
    private func signing<T: Decodable>(_ arguments: [String], as type: T.Type) async throws -> T {
        do {
            return try decode(type, from: try await run(["signing"] + arguments + ["--json"], within: 120))
        } catch let problem as AxeProblem {
            if case .failed(let message) = problem, message.contains("--help") { throw AxeProblem.tooOld(version: nil) }
            throw Self.asVersionProblem(problem)
        }
    }

    @discardableResult
    private func run(_ arguments: [String], within seconds: Double) async throws -> Data {
        try await Subprocess.run(executable, arguments, environment, within: seconds)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try Self.decoder.decode(type, from: data) } catch { throw AxeProblem.tooOld(version: nil) }
    }
}

/// Runs a program. Nothing here knows about `axe`.
enum Subprocess {
    /// A process that another thread may have to stop.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private(set) var timedOut = false

        /// False when it was cancelled before it began: the process must not be started.
        func begin(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !cancelled
            }
        }

        func stop(timedOut: Bool = false) {
            lock.withLock {
                cancelled = true
                if timedOut { self.timedOut = true }
                if process?.isRunning == true { process?.terminate() }
            }
        }
    }

    /// What a pipe held, read on another thread so that a full pipe never stalls the program.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle) {
            DispatchQueue.global(qos: .utility).async { [self] in
                let read = handle.readDataToEndOfFile()
                lock.withLock { data = read }
                done.signal()
            }
        }

        func wait() -> Data {
            done.wait()
            return lock.withLock { data }
        }
    }

    private static func make(_ executable: URL, _ arguments: [String], _ environment: [String: String]) throws -> Process {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw AxeProblem.missing(path: executable.path) }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// The last thing the program said about why it failed, without the "Error:" it starts with.
    private static func reason(_ diagnostics: Data, status: Int32) -> String {
        let text = String(decoding: diagnostics.suffix(2000), as: UTF8.self)
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
        let message = line.hasPrefix("Error: ") ? String(line.dropFirst(7)) : line
        return message.isEmpty ? "axe stopped with status \(status)." : message
    }

    /// Runs to the end and returns what was printed. Throws `AxeProblem` when the program is
    /// missing, fails or takes longer than `seconds`.
    static func run(_ executable: URL, _ arguments: [String], _ environment: [String: String], within seconds: Double) async throws -> Data {
        let running = Running()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let process = try make(executable, arguments, environment)
                        let output = Pipe(), diagnostics = Pipe()
                        process.standardOutput = output
                        process.standardError = diagnostics
                        guard running.begin(process) else { throw CancellationError() }
                        do { try process.run() } catch { throw AxeProblem.failed("axe could not be run: \(error.localizedDescription)") }
                        let printed = Collected(output.fileHandleForReading), said = Collected(diagnostics.fileHandleForReading)
                        let limit = DispatchWorkItem { running.stop(timedOut: true) }
                        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: limit)
                        process.waitUntilExit()
                        limit.cancel()
                        let data = printed.wait(), errors = said.wait()
                        if running.timedOut { throw AxeProblem.timedOut }
                        guard process.terminationStatus == 0 else { throw AxeProblem.failed(reason(errors, status: process.terminationStatus)) }
                        continuation.resume(returning: data)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            running.stop()
        }
    }

    /// Runs and gives each line as it is printed. The program is stopped when the stream is dropped.
    static func lines(_ executable: URL, _ arguments: [String], _ environment: [String: String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let running = Running()
            continuation.onTermination = { _ in running.stop() }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = try make(executable, arguments, environment)
                    let output = Pipe(), diagnostics = Pipe()
                    process.standardOutput = output
                    process.standardError = diagnostics
                    guard running.begin(process) else { continuation.finish(); return }
                    do { try process.run() } catch { throw AxeProblem.failed("axe could not be run: \(error.localizedDescription)") }
                    let said = Collected(diagnostics.fileHandleForReading)
                    var pending = Data()
                    while true {
                        let chunk = output.fileHandleForReading.availableData
                        if chunk.isEmpty { break }
                        pending.append(chunk)
                        while let end = pending.firstIndex(of: 10) {
                            continuation.yield(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                            pending.removeSubrange(pending.startIndex...end)
                        }
                    }
                    process.waitUntilExit()
                    let errors = said.wait()
                    // Stopped on purpose, by SIGTERM, is how a watch or a withdrawn pairing code ends.
                    if process.terminationStatus == 0 || process.terminationReason == .uncaughtSignal {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: AxeProblem.failed(reason(errors, status: process.terminationStatus)))
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
