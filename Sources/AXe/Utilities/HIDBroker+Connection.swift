import Darwin
import Dispatch
import Foundation

// Every connection receives a `Hello` frame (see `frame`) before the client writes a request. A Hello
// that carries a failure means the service has read nothing from that client and sent no input for it.
extension HIDBroker {
    /// What an input service says first to every client, for a simulator and a device alike: its
    /// protocol version, process, build and target, or why it will not take a request.
    struct Hello: Codable, Sendable {
        let version: Int
        let workerPID: Int32
        let build: BuildIdentity
        let udid: String
        let failure: Failure?
    }

    struct BuildIdentity: Codable, Equatable, Sendable {
        let executable: String
        let device: Int32
        let inode: UInt64
        let bytes: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        static func current() throws -> Self {
            let unavailable = CLIOutputFailure(code: "inputUnavailable", message: "AXe could not identify its own executable.")
            guard let url = Bundle.main.executableURL else { throw unavailable }
            let executable = url.resolvingSymlinksInPath().path
            var info = stat()
            guard lstat(executable, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unavailable }
            return Self(executable: executable, device: info.st_dev, inode: info.st_ino,
                bytes: info.st_size, modifiedSeconds: info.st_mtimespec.tv_sec,
                modifiedNanoseconds: info.st_mtimespec.tv_nsec)
        }
    }

    /// A refusal or a failed operation, as a client reports it.
    struct Failure: Codable, Sendable {
        let code: String
        let message: String

        init(code: String, message: String) {
            self.code = code
            self.message = message
        }

        init(_ error: Error) {
            if let failure = error as? CLIOutputFailure {
                code = failure.code
                message = String(failure.message.prefix(1_024))
            } else if error is CancellationError {
                code = "deviceOperationInterrupted"
                message = "The device operation was interrupted."
            } else {
                code = "deviceOperationFailed"
                let detail = (error as? UserFacingError)?.userFacingDescription ?? error.localizedDescription
                message = String(detail.prefix(1_024))
            }
        }

        var error: CLIOutputFailure {
            CLIOutputFailure(code: code, message: message)
        }

        /// A simulator's service refusing because another action owns its input, or because it is stopping.
        static let busy = Failure(code: "busy", message: "Another action owns this target's input.")
        static let stopping = Failure(code: "inputServiceStopping", message: "The input service is stopping.")
    }
}

struct HIDBrokerNotReadyError: LocalizedError, UserFacingError {
    let userFacingDescription = "AXe could not establish simulator input. Wait for the simulator to finish booting and try again."
    let diagnosticDescription: String
    let isSafeToReplaceBroker: Bool
    let allowsReplacementAfterProcessExit: Bool

    init(
        diagnosticDescription: String = "The broker reported that its simulator session is stale.",
        isSafeToReplaceBroker: Bool = true,
        allowsReplacementAfterProcessExit: Bool = false
    ) {
        self.diagnosticDescription = diagnosticDescription
        self.isSafeToReplaceBroker = isSafeToReplaceBroker
        self.allowsReplacementAfterProcessExit = allowsReplacementAfterProcessExit
    }

    var errorDescription: String? {
        userFacingDescription
    }
}

enum HIDBrokerAdmissionFailure: Error, LocalizedError, UserFacingError {
    case busy
    var userFacingDescription: String { "Simulator input is owned by another action or retained contact" }
    var errorDescription: String? { userFacingDescription }
}

struct HIDBrokerSocketIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
}

extension HIDBroker {
    static func makeListener(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw posixError("socket") }
        configureNoSignalPipe(descriptor)
        do {
            var address = try makeAddress(path: path)
            let bindResult = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0 else { throw posixError("bind") }
            guard chmod(path, S_IRUSR | S_IWUSR) == 0 else { throw posixError("chmod") }
            // A full Unix-domain socket backlog can report ECONNREFUSED to clients. Use the
            // platform maximum to absorb command bursts; the lifetime lock below remains the
            // authoritative signal when the backlog is nevertheless exhausted.
            guard listen(descriptor, SOMAXCONN) == 0 else { throw posixError("listen") }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    /// Waits up to 250 ms for a client of an input service's listener. Nil when none came or the wait
    /// was interrupted.
    static func acceptClient(_ listener: Int32) throws -> Int32? {
        var event = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let count = Darwin.poll(&event, 1, 250)
        if count == 0 || (count < 0 && errno == EINTR) { return nil }
        guard count > 0, event.revents & Int16(POLLIN) != 0 else { throw posixError("poll") }
        let descriptor = Darwin.accept(listener, nil, nil)
        if descriptor >= 0 { return descriptor }
        if [EINTR, EAGAIN, EWOULDBLOCK].contains(errno) { return nil }
        throw posixError("accept")
    }

    static func connectAndAwaitHandshake(
        endpoint: String,
        connector: (String) throws -> Int32,
        timeoutMilliseconds: Int = serverIOTimeoutMilliseconds,
        expectedVersion: Int? = nil
    ) throws -> Int32 {
        let descriptor = try connector(endpoint)
        do {
            try configureReceiveTimeout(descriptor, milliseconds: timeoutMilliseconds)
            let hello = try readFrame(Hello.self, from: descriptor)
            if hello.failure?.code == Failure.busy.code { throw HIDBrokerAdmissionFailure.busy }
            guard hello.failure == nil else { throw HIDBrokerNotReadyError() }
            if let expectedVersion, hello.version != expectedVersion {
                throw CLIError(errorDescription: "The running AXe input service is from another AXe version. Quit other AXe processes and try again.", code: .inputUnavailable)
            }
            try configureReceiveTimeout(descriptor, milliseconds: clientResponseTimeoutMilliseconds)
            return descriptor
        } catch {
            Darwin.close(descriptor)
            if error is HIDBrokerAdmissionFailure { throw error }
            if let notReady = error as? HIDBrokerNotReadyError {
                throw notReady
            }
            throw HIDBrokerNotReadyError(
                diagnosticDescription: "The broker readiness handshake failed: \(error.localizedDescription)",
                isSafeToReplaceBroker: false,
                allowsReplacementAfterProcessExit: true
            )
        }
    }

    static func acquireStartupLock(
        endpoint: String,
        deadline: UInt64,
        monotonicNow: () -> UInt64,
        sleeper: (useconds_t) -> Void
    ) throws -> Int32 {
        let path = endpoint + ".lock"
        while monotonicNow() < deadline {
            do {
                return try acquirePrivateLock(path: path, operation: "startup lock", nonblocking: true)
            } catch let error as NSError
                where error.domain == NSPOSIXErrorDomain && error.code == Int(EWOULDBLOCK) {
                sleeper(100_000)
            }
        }
        throw HIDBrokerNotReadyError(
            diagnosticDescription: "Timed out waiting for another client to finish starting the broker.",
            isSafeToReplaceBroker: false
        )
    }

    static func acquireLifetimeLock(endpoint: String) throws -> Int32 {
        try acquirePrivateLock(path: lifetimeLockPath(endpoint), operation: "lifetime lock", nonblocking: true)
    }

    static func isBrokerProcessAlive(endpoint: String) throws -> Bool {
        let descriptor: Int32
        do {
            descriptor = try acquireLifetimeLock(endpoint: endpoint)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EWOULDBLOCK) {
            return true
        }
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
        return false
    }

    private static func lifetimeLockPath(_ endpoint: String) -> String {
        endpoint + ".lifetime.lock"
    }

    private static func acquirePrivateLock(
        path: String,
        operation: String,
        nonblocking: Bool
    ) throws -> Int32 {
        let descriptor = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw posixError("open " + operation) }
        do {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw posixError("fstat " + operation) }
            guard (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_uid == getuid(),
                  info.st_mode & (S_IRWXG | S_IRWXO) == 0 else {
                throw CLIError(errorDescription: "The AXe input service " + operation + " is not private to this user.", code: .inputUnavailable)
            }
            let lockOperation = nonblocking ? LOCK_EX | LOCK_NB : LOCK_EX
            while flock(descriptor, lockOperation) != 0 {
                guard errno == EINTR else { throw posixError("lock " + operation) }
            }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    static func isBrokerUnavailable(_ error: Error) -> Bool {
        if error is HIDBrokerNotReadyError {
            return true
        }
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain &&
            (error.code == Int(ECONNREFUSED) || error.code == Int(ENOENT))
    }

    static func waitForStaleEndpointShutdown(
        _ path: String,
        deadline: UInt64,
        monotonicNow: () -> UInt64,
        sleeper: (useconds_t) -> Void
    ) throws {
        try waitForStaleEndpointShutdown(
            path,
            connector: connect(to:),
            sleeper: sleeper,
            brokerIsAlive: { try isBrokerProcessAlive(endpoint: path) },
            shouldContinue: { monotonicNow() < deadline }
        )
    }

    static func waitForStaleEndpointShutdown(
        _ path: String,
        connector: (String) throws -> Int32,
        sleeper: (useconds_t) -> Void,
        brokerIsAlive: () throws -> Bool = { false },
        shouldContinue: () -> Bool = { true }
    ) throws {
        for _ in 0..<startupAttempts {
            guard shouldContinue() else {
                throw HIDBrokerNotReadyError(
                    diagnosticDescription: "Timed out waiting for the stale broker to exit.",
                    isSafeToReplaceBroker: false
                )
            }
            do {
                let descriptor = try connector(path)
                Darwin.close(descriptor)
                sleeper(100_000)
            } catch is HIDBrokerNotReadyError {
                // It accepted and closed the connection: still shutting down.
                sleeper(100_000)
            } catch {
                let error = error as NSError
                guard error.domain == NSPOSIXErrorDomain,
                      error.code == Int(ECONNREFUSED) || error.code == Int(ENOENT) else {
                    throw error
                }
                if try brokerIsAlive() {
                    sleeper(100_000)
                    continue
                }
                try removeOwnedSocket(path)
                return
            }
        }
        throw CLIError(errorDescription: "An earlier AXe input service did not stop. Quit other AXe processes and try again.", code: .inputUnavailable)
    }

    static func socketIdentity(at path: String) throws -> HIDBrokerSocketIdentity {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw posixError("lstat") }
        guard (info.st_mode & S_IFMT) == S_IFSOCK, info.st_uid == getuid() else {
            throw CLIError(errorDescription: "AXe will not remove an input service endpoint it does not own.", code: .inputUnavailable)
        }
        return HIDBrokerSocketIdentity(device: info.st_dev, inode: info.st_ino)
    }

    static func removeOwnedSocket(
        _ path: String,
        matching expectedIdentity: HIDBrokerSocketIdentity? = nil
    ) throws {
        do {
            let identity = try socketIdentity(at: path)
            if let expectedIdentity, identity != expectedIdentity {
                return
            }
        } catch {
            if (error as NSError).domain == NSPOSIXErrorDomain,
               (error as NSError).code == Int(ENOENT) {
                return
            }
            throw error
        }
        guard unlink(path) == 0 || errno == ENOENT else { throw posixError("unlink") }
    }

    static let maximumFrameBytes = 16 * 1024 * 1024

    /// A message on an input service's socket, for a simulator and a device alike: its length as four
    /// big-endian bytes, then that many bytes of JSON.
    static func frame(_ payload: Data) throws -> Data {
        guard (1...maximumFrameBytes).contains(payload.count) else {
            throw CLIError(errorDescription: "An AXe input service message is empty or too large.", code: .inputUnavailable)
        }
        var length = UInt32(payload.count).bigEndian
        return withUnsafeBytes(of: &length) { Data($0) } + payload
    }

    static func frame(_ value: some Encodable) throws -> Data {
        try frame(JSONEncoder().encode(value))
    }

    /// Reads one message. A socket's receive timeout bounds each read.
    static func readFrame(from descriptor: Int32, maximumBytes: Int = maximumFrameBytes) throws -> Data {
        let header = try readExactly(4, from: descriptor)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...min(maximumBytes, maximumFrameBytes)).contains(length) else {
            throw CLIError(errorDescription: "The AXe input service sent no reply, or one that is too large.", code: .inputUnavailable)
        }
        return try readExactly(length, from: descriptor)
    }

    static func readFrame<Value: Decodable>(_ type: Value.Type, from descriptor: Int32,
                                            maximumBytes: Int = maximumFrameBytes) throws -> Value {
        try JSONDecoder().decode(type, from: readFrame(from: descriptor, maximumBytes: maximumBytes))
    }

    private static func readExactly(_ length: Int, from descriptor: Int32) throws -> Data {
        var data = Data(count: length)
        var offset = 0
        try data.withUnsafeMutableBytes { bytes in
            while offset < length {
                let count = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), length - offset)
                if count > 0 { offset += count; continue }
                if count < 0, errno == EINTR { continue }
                if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    throw CLIError(errorDescription: "The AXe input service did not reply in time.", code: .timeout)
                }
                if count < 0 { throw posixError("read") }
                throw CLIError(errorDescription: "The AXe input service sent no reply, or one that is too large.", code: .inputUnavailable)
            }
        }
        return data
    }

    /// The greeting a simulator's input service sends each client. `build` is read once, when the
    /// service starts: an upgrade can replace the executable under a running service, and reading it
    /// again for a later client then fails, which closed that client with no reply.
    static func writeHello(version: Int, udid: String, build: BuildIdentity, failure: Failure? = nil,
                           to descriptor: Int32) throws {
        try writeAll(frame(Hello(version: version, workerPID: getpid(), build: build, udid: udid,
                                 failure: failure)), to: descriptor)
    }

    static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw CLIError(errorDescription: "AXe could not reach its input service in time.", code: .timeout)
                    }
                    throw posixError("write")
                }
                offset += count
            }
        }
    }

    static func configureNoSignalPipe(_ descriptor: Int32) {
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    static func configureSocketTimeouts(
        _ descriptor: Int32,
        readMilliseconds: Int,
        writeMilliseconds: Int
    ) throws {
        try configureReceiveTimeout(descriptor, milliseconds: readMilliseconds)

        var writeTimeout = socketTimeout(milliseconds: writeMilliseconds)
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_SNDTIMEO,
            &writeTimeout,
            socklen_t(MemoryLayout<timeval>.size)
        ) == 0 else {
            throw posixError("setsockopt(SO_SNDTIMEO)")
        }
    }

    static func configureReceiveTimeout(_ descriptor: Int32, milliseconds: Int) throws {
        var readTimeout = socketTimeout(milliseconds: max(1, milliseconds))
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &readTimeout,
            socklen_t(MemoryLayout<timeval>.size)
        ) == 0 else {
            throw posixError("setsockopt(SO_RCVTIMEO)")
        }
    }

    static func monotonicTimeNanoseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func posixError(_ operation: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [
            NSLocalizedDescriptionKey: "The AXe input service \(operation) failed: \(String(cString: strerror(errno)))"
        ])
    }

    private static func makeAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw CLIError(errorDescription: "The AXe input service socket path is too long.", code: .inputUnavailable)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: bytes)
        }
        return address
    }

    static func connect(to path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw posixError("socket") }
        configureNoSignalPipe(descriptor)
        var address = try makeAddress(path: path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let error = posixError("connect")
            Darwin.close(descriptor)
            throw error
        }
        do {
            try configureClientSocket(descriptor)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    /// A connected client socket whose broker has already closed it (a stale broker accepts and
    /// closes while it shuts down) refuses socket options with EINVAL. Nothing was sent, so this
    /// is the same unready broker as a handshake that ends early, not a client failure.
    static func configureClientSocket(_ descriptor: Int32) throws {
        do {
            try configureSocketTimeouts(
                descriptor,
                readMilliseconds: clientResponseTimeoutMilliseconds,
                writeMilliseconds: clientWriteTimeoutMilliseconds
            )
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EINVAL) {
            throw HIDBrokerNotReadyError(
                diagnosticDescription: "The broker closed the connection before its readiness handshake.",
                isSafeToReplaceBroker: false,
                allowsReplacementAfterProcessExit: true
            )
        }
    }

    private static func socketTimeout(milliseconds: Int) -> timeval {
        timeval(
            tv_sec: milliseconds / 1_000,
            tv_usec: Int32((milliseconds % 1_000) * 1_000)
        )
    }
}
