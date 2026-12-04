import Darwin
import Dispatch
import Foundation
import FBControlCore
import FBSimulatorControl

struct HIDBrokerBootIdentity: Equatable {
    let processIdentifier: pid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64
}

enum HIDBroker {
    static let inputDeliveryFailureDescription = "AXe could not deliver simulator input. The simulator may have restarted or disconnected. Confirm it is booted and try again."
    static let dtuhidMinimumBootUptime: TimeInterval = 10
    static let protocolVersion = 5
    static let maximumMessageBytes = 64 * 1024
    static let serverIOTimeoutMilliseconds: Int = 2_000
    static let clientWriteTimeoutMilliseconds: Int = 2_000
    static let clientResponseTimeoutMilliseconds: Int = 30_000
    static let startupAttempts = 300
    static let startupTimeoutNanoseconds: UInt64 = 30_000_000_000
    static func brokerResponseDescription(for error: Error) -> String {
        if let userFacingError = error as? UserFacingError {
            return userFacingError.userFacingDescription
        }
        return inputDeliveryFailureDescription
    }

    static func endpointPath(simulatorUDID: String, version: Int = protocolVersion) throws -> String {
        let developerDirectory = try FBXcodeDirectory.resolveDeveloperDirectory()
        return try endpointPath(simulatorUDID: simulatorUDID, developerDirectory: developerDirectory, version: version)
    }

    static func endpointPath(simulatorUDID: String, developerDirectory: String, version: Int = protocolVersion) throws -> String {
        let uid = getuid()
        let developerDirectory = URL(fileURLWithPath: developerDirectory, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        let identity = String(fnv1a64(developerDirectory), radix: 16)
        let simulatorIdentity = String(fnv1a64(simulatorUDID), radix: 16)
        // Version the endpoint so a running broker from an older wire protocol cannot intercept
        // a request before the current client completes its readiness handshake.
        let filename = "\(simulatorIdentity)-\(identity)-v\(version).sock"
        guard let location = endpointLocation(filename: filename, uid: uid, temporaryDirectory: NSTemporaryDirectory()) else {
            throw CLIError(errorDescription: "The AXe input service socket path is too long.", code: .inputUnavailable)
        }
        try ensurePrivateDirectory(location.directory, uid: uid)
        return location.path
    }

    /// The per-user temporary directory is where every release has put the socket, and other AXe
    /// versions find the shared input lease and the quarantine record by that path, so it stays
    /// there whenever it fits `sun_path`. That directory is 48 bytes, which leaves room only for
    /// uids of up to four digits (issue #83); longer uids use `/tmp/axe-hid-<uid>`, where
    /// `ensurePrivateDirectory` still requires a 0700 directory owned by this user.
    static func endpointLocation(filename: String, uid: uid_t, temporaryDirectory: String) -> (directory: String, path: String)? {
        let preferred = URL(fileURLWithPath: temporaryDirectory, isDirectory: true).resolvingSymlinksInPath().path
        for root in [preferred, "/tmp"] {
            let directory = (root.hasSuffix("/") ? root : root + "/") + "axe-hid-\(uid)"
            let path = directory + "/" + filename
            if path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) {
                return (directory, path)
            }
        }
        return nil
    }

    private static func ensurePrivateDirectory(_ path: String, uid: uid_t) throws {
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == uid,
                  info.st_mode & (S_IRWXG | S_IRWXO) == 0 else {
                throw CLIError(errorDescription: "The AXe input service directory is not private to this user.", code: .inputUnavailable)
            }
            return
        }
        guard errno == ENOENT else { throw posixError("lstat") }
        guard mkdir(path, S_IRWXU) == 0 || errno == EEXIST else { throw posixError("mkdir") }
        guard lstat(path, &info) == 0 else { throw posixError("lstat") }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == uid else {
            throw CLIError(errorDescription: "The AXe input service directory is not private to this user.", code: .inputUnavailable)
        }
        guard chmod(path, S_IRWXU) == 0 else { throw posixError("chmod") }
        guard lstat(path, &info) == 0 else { throw posixError("lstat") }
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == uid,
              info.st_mode & (S_IRWXG | S_IRWXO) == 0 else {
            throw CLIError(errorDescription: "The AXe input service directory is not private to this user.", code: .inputUnavailable)
        }
    }

    /// A connection to a broker that is already running, or nil when there is none. It never starts one.
    static func connectToRunningBroker(endpoint: String, connector: (String) throws -> Int32 = connect(to:),
                                       expectedVersion: Int? = nil) throws -> Int32? {
        do {
            return try connectAndAwaitHandshake(endpoint: endpoint, connector: connector,
                timeoutMilliseconds: serverIOTimeoutMilliseconds, expectedVersion: expectedVersion)
        } catch {
            guard isBrokerUnavailable(error) else { throw error }
            return nil
        }
    }

    static func connectToReadyBroker(
        simulatorUDID: String,
        endpoint: String,
        connector: (String) throws -> Int32,
        spawner: (String) throws -> Void,
        sleeper: (useconds_t) -> Void,
        monotonicNow: () -> UInt64 = monotonicTimeNanoseconds,
        expectedVersion: Int? = nil
    ) throws -> Int32 {
        try connectToReadyBroker(udid: simulatorUDID, endpoint: endpoint, spawner: spawner, sleeper: sleeper,
                                 monotonicNow: monotonicNow) { timeout in
            try connectAndAwaitHandshake(endpoint: endpoint, connector: connector, timeoutMilliseconds: timeout,
                                         expectedVersion: expectedVersion)
        }
    }

    /// A connection to the input service for a simulator or device, starting one when none is ready.
    /// `attempt` connects and checks the service's greeting within the timeout it is given; a
    /// `HIDBrokerNotReadyError` or a refused connection means there is no service to talk to yet.
    static func connectToReadyBroker<Connection>(
        udid: String,
        endpoint: String,
        spawner: (String) throws -> Void,
        sleeper: (useconds_t) -> Void,
        monotonicNow: () -> UInt64 = monotonicTimeNanoseconds,
        attempt: (Int) throws -> Connection
    ) throws -> Connection {
        let startedAt = monotonicNow()
        let deadlineResult = startedAt.addingReportingOverflow(startupTimeoutNanoseconds)
        let deadline = deadlineResult.overflow ? UInt64.max : deadlineResult.partialValue
        func handshakeTimeout() throws -> Int {
            let now = monotonicNow()
            guard now < deadline else {
                throw HIDBrokerNotReadyError(diagnosticDescription: "The broker startup deadline expired.")
            }
            let remainingMilliseconds = max(1, Int((deadline - now) / 1_000_000))
            return min(serverIOTimeoutMilliseconds, remainingMilliseconds)
        }

        do {
            return try attempt(handshakeTimeout())
        } catch {
            guard isBrokerUnavailable(error) else { throw error }
        }
        // Hold the endpoint lock until the listener accepts connections so concurrent cold-start
        // clients wait for this broker instead of spawning competitors.
        let lockDescriptor = try acquireStartupLock(
            endpoint: endpoint,
            deadline: deadline,
            monotonicNow: monotonicNow,
            sleeper: sleeper
        )
        defer {
            _ = flock(lockDescriptor, LOCK_UN)
            Darwin.close(lockDescriptor)
        }
        do {
            return try attempt(handshakeTimeout())
        } catch {
            guard isBrokerUnavailable(error) else { throw error }
        }
        var didSpawnBroker = false
        if try !isBrokerProcessAlive(endpoint: endpoint) {
            try waitForStaleEndpointShutdown(
                endpoint,
                deadline: deadline,
                monotonicNow: monotonicNow,
                sleeper: sleeper
            )
            try spawner(udid)
            didSpawnBroker = true
        }
        var lastError: Error?
        for _ in 0..<startupAttempts {
            guard monotonicNow() < deadline else { break }
            do {
                return try attempt(handshakeTimeout())
            } catch {
                guard isBrokerUnavailable(error) else { throw error }
                lastError = error
                if let notReady = error as? HIDBrokerNotReadyError,
                   notReady.isSafeToReplaceBroker {
                    try waitForStaleEndpointShutdown(
                        endpoint,
                        deadline: deadline,
                        monotonicNow: monotonicNow,
                        sleeper: sleeper
                    )
                    try spawner(udid)
                    didSpawnBroker = true
                } else if let notReady = error as? HIDBrokerNotReadyError,
                          notReady.allowsReplacementAfterProcessExit,
                          try !isBrokerProcessAlive(endpoint: endpoint) {
                    try waitForStaleEndpointShutdown(
                        endpoint,
                        deadline: deadline,
                        monotonicNow: monotonicNow,
                        sleeper: sleeper
                    )
                    try spawner(udid)
                    didSpawnBroker = true
                } else if try !isBrokerProcessAlive(endpoint: endpoint), !didSpawnBroker {
                    try waitForStaleEndpointShutdown(
                        endpoint,
                        deadline: deadline,
                        monotonicNow: monotonicNow,
                        sleeper: sleeper
                    )
                    try spawner(udid)
                    didSpawnBroker = true
                }
                sleeper(100_000)
            }
        }
        let failure: HIDBrokerNotReadyError
        if let notReady = lastError as? HIDBrokerNotReadyError {
            failure = notReady
        } else {
            failure = HIDBrokerNotReadyError(
                diagnosticDescription: "Broker startup failed: \(lastError?.localizedDescription ?? "no connection attempt completed")",
                isSafeToReplaceBroker: false
            )
        }
        throw failure
    }

    private static func fnv1a64(_ string: String) -> UInt64 {
        string.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }

}
