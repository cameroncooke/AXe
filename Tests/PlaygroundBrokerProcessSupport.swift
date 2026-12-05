import Darwin
import Foundation
import Testing

/// One `axe hid-broker --udid` process: its PID and start time, its user and its executable.
struct PlaygroundBrokerIdentity: Codable, Equatable {
    let pid: pid_t
    let uid: uid_t
    let realUID: uid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let binary: String
}

/// Finds and stops the input broker this CLI binary started for one simulator. Nothing here signals
/// a process unless its user, executable, arguments and start time all match the one identified.
enum PlaygroundBroker {
    static func binary() throws -> String {
        URL(fileURLWithPath: try TestHelpers.getAxePath()).resolvingSymlinksInPath().path
    }

    /// Every live broker for this binary and simulator; other simulators' brokers are never listed.
    static func all(binary: String, udid: String) async throws -> [PlaygroundBrokerIdentity] {
        try await candidates(binary: binary, udid: udid, command: "/bin/ps -ww -axo pid=,uid=,args=")
    }

    /// Exactly one broker for this binary and simulator (re-read by PID when `pid` is given).
    static func only(binary: String, udid: String, pid: pid_t? = nil) async throws -> PlaygroundBrokerIdentity {
        let command = pid.map { "/bin/ps -ww -p \($0) -o pid=,uid=,args=" } ?? "/bin/ps -ww -axo pid=,uid=,args="
        let rows = try await candidates(binary: binary, udid: udid, command: command)
        try #require(rows.count == 1, "Cannot identify exactly one broker for this binary and simulator; no signal was sent.")
        return try #require(rows.first)
    }

    static func identity(_ pid: pid_t) -> PlaygroundBrokerIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        // proc_info.h defines PROC_PIDPATHINFO_MAXSIZE as 4 * MAXPATHLEN.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let bytes = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard bytes > 0 else { return nil }
        let executable = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let binary = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        return PlaygroundBrokerIdentity(pid: pid, uid: info.pbi_uid, realUID: info.pbi_ruid,
            startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec, binary: binary)
    }

    /// Rechecks the kernel identity, sends SIGTERM to this one idle broker and waits for it to exit.
    static func stop(_ owned: PlaygroundBrokerIdentity) async throws {
        let immediate = try #require(identity(owned.pid), "The identified broker is gone before its signal.")
        try #require(immediate == owned && immediate.uid == getuid() && immediate.realUID == getuid(),
            "The broker process identity changed before termination; no signal was sent.")
        try #require(Darwin.kill(owned.pid, SIGTERM) == 0, "Cannot stop the identified idle broker.")
        try await waitForExit(owned)
    }

    static func waitForExit(_ owned: PlaygroundBrokerIdentity) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        repeat {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(owned.pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
                if info.pbi_start_tvsec != owned.startSeconds || info.pbi_start_tvusec != owned.startMicroseconds { return }
            } else if Darwin.kill(owned.pid, 0) == -1 && errno == ESRCH {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("The identified broker did not exit after SIGTERM; no further signal was sent.")
    }

    static func save(_ identity: PlaygroundBrokerIdentity, in directory: URL, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(identity).write(to: directory.appendingPathComponent(name + ".json"), options: .withoutOverwriting)
    }

    private static func candidates(binary: String, udid: String, command: String) async throws -> [PlaygroundBrokerIdentity] {
        // ps exits 1 when a PID it was asked about no longer exists; that reads as no broker.
        let output = try await CommandRunner.run(command, allowFailure: true, timeout: 5)
        let expectedCommand = binary + " hid-broker --udid " + udid
        let pids = output.output.split(separator: "\n").compactMap { line -> pid_t? in
            let fields = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let candidate = pid_t(fields[0]), candidate > 1,
                  let uid = uid_t(fields[1]), uid == getuid(), String(fields[2]) == expectedCommand else { return nil }
            return candidate
        }
        return try pids.map { candidate in
            let observed = try #require(identity(candidate), "Cannot read the selected broker kernel identity.")
            try #require(observed.uid == getuid() && observed.realUID == getuid() && observed.binary == binary,
                "The selected broker does not have the expected user and executable; no signal was sent.")
            return observed
        }
    }
}
