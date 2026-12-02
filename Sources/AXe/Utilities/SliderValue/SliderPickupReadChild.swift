import Darwin
import Foundation

/// Owns the read-only process of one pickup, which runs its phases one after another, and the host
/// descendants that it observes.
@MainActor
final class SliderPickupReadChild {
    enum Failure: Error { case rejected(String) }
    struct Identity: Codable, Equatable {
        let pid: pid_t
        let parent: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }
    struct Receipt: Codable {
        let leader: Identity?
        let observedDescendants: [Identity]
        let childReaped: Bool
        let observedDescendantsExited: Bool
        let processGroupAbsent: Bool
        let signals: [String]
    }
    private var process: Process?
    private var group: pid_t?
    private var leader: Identity?
    private var descendants: [pid_t: Identity] = [:]
    private var signals: [String] = []
    private(set) var receipt: Receipt?

    private func identity(_ pid: pid_t) -> Identity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Identity(pid: pid, parent: pid_t(info.pbi_ppid),
            startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }

    private func sameProcess(_ expected: Identity) -> Bool {
        guard let current = identity(expected.pid) else { return false }
        return current.pid == expected.pid && current.startSeconds == expected.startSeconds
            && current.startMicroseconds == expected.startMicroseconds
    }

    private func captureDescendants() throws {
        guard let leader else { return }
        // Same public libproc pattern as scripts/duo-resource-probe.c; no external monitor.
        let count = proc_listallpids(nil, 0)
        guard count > 0, count < 20000 else { throw Failure.rejected("Cannot bound the child identity read") }
        var pids = [pid_t](repeating: 0, count: Int(count) + 1024)
        let received = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard received > 0, received < pids.count else { throw Failure.rejected("Child identity read exceeded its bound") }
        let rows = pids.prefix(Int(received)).compactMap { $0 > 0 ? identity($0) : nil }
        var parents = Set(descendants.values.filter(sameProcess).map(\.pid))
        if sameProcess(leader) { parents.insert(leader.pid) }
        for _ in 0..<32 {
            let next = rows.filter { parents.contains($0.parent) && !parents.contains($0.pid) }
            if next.isEmpty { return }
            guard descendants.count + next.count <= 64 else { throw Failure.rejected("Read child has too many descendants") }
            for row in next { descendants[row.pid] = row; parents.insert(row.pid) }
        }
        throw Failure.rejected("Read child descendant depth exceeded its bound")
    }

    private func groupAbsent() -> Bool {
        guard let group else { return true }
        return Darwin.kill(-group, 0) == -1 && errno == ESRCH
    }

    /// The read process's standard input, one phase request to a line.
    private var requests: FileHandle?
    private var stdoutURL: URL?
    private var stderrURL: URL?
    /// Bytes of the process's standard output already returned as answers.
    private var answered = 0

    private func checkSize() throws {
        for file in [stdoutURL, stderrURL].compactMap({ $0 }) {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1_048_576 else { throw Failure.rejected("Read phase output exceeds 1 MiB") }
        }
    }

    /// Starts the one process that runs every read phase of this pickup.
    private func start(executable: URL, pid: Int32, directory: URL, environment: [String: String]) throws {
        let stdoutURL = directory.appendingPathComponent("reads.stdout")
        let stderrURL = directory.appendingPathComponent("reads.stderr")
        let outFD = open(stdoutURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outFD >= 0 else { throw Failure.rejected("Cannot create read stdout") }
        let errFD = open(stderrURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard errFD >= 0 else { Darwin.close(outFD); throw Failure.rejected("Cannot create read stderr") }
        let out = FileHandle(fileDescriptor: outFD, closeOnDealloc: true)
        let err = FileHandle(fileDescriptor: errFD, closeOnDealloc: true)
        defer { try? out.close(); try? err.close() }
        let input = Pipe()
        let child = Process()
        child.executableURL = executable
        child.arguments = ["slider-read-worker", "--serve", "--pid", String(pid)]
        child.environment = environment; child.standardInput = input
        child.standardOutput = out; child.standardError = err
        try child.run()
        try? input.fileHandleForReading.close()
        process = child; leader = identity(child.processIdentifier)
        requests = input.fileHandleForWriting
        // A request written after the process has gone is an error to handle, not a signal.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.stdoutURL = stdoutURL; self.stderrURL = stderrURL
        descendants = [:]; signals = []; receipt = nil; answered = 0
        let ownGroup = getpgid(child.processIdentifier) == child.processIdentifier
        group = ownGroup ? child.processIdentifier : nil
        guard ownGroup, leader != nil else { throw Failure.rejected("Read child has no separate identified process group") }
    }

    /// The next whole line of the process's standard output, if it has written one.
    private func nextAnswer() throws -> Data? {
        guard let stdoutURL else { return nil }
        let handle = try FileHandle(forReadingFrom: stdoutURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(answered))
        guard let data = try handle.read(upToCount: 1_048_577), let end = data.firstIndex(of: 10) else { return nil }
        answered += end - data.startIndex + 1
        return data[data.startIndex..<end]
    }

    /// Runs one read phase in the pickup's read process, which is started for the first. The
    /// process is the boundary a read can be stopped at: a phase that has not answered by the action
    /// deadline is killed with its process, and the pickup fails before any input.
    func run(executable: URL, arguments: [String], pid: Int32, directory: URL,
             environment: [String: String], deadline: Double) async throws -> Data {
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            throw Failure.rejected("The action deadline expired before a read phase")
        }
        do {
            if process == nil { try start(executable: executable, pid: pid, directory: directory, environment: environment) }
            guard let child = process, let requests, child.isRunning else {
                throw Failure.rejected("Read phase failed; no input or replay")
            }
            var request = try JSONEncoder().encode(arguments)
            request.append(10)
            try requests.write(contentsOf: request)
            var polls = 0
            while true {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    throw Failure.rejected("The shared action deadline expired during a read phase")
                }
                if let answer = try nextAnswer() {
                    try captureDescendants(); try checkSize()
                    guard !answer.isEmpty else { throw Failure.rejected("Read phase returned no bounded result") }
                    return answer
                }
                // A phase that fails ends the process; its last line, if any, was returned above.
                guard child.isRunning else { throw Failure.rejected("Read phase failed; no input or replay") }
                if polls % 5 == 0 { try captureDescendants(); try checkSize() }
                polls += 1
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        } catch {
            _ = await close()
            throw error
        }
    }

    /// Ends the read process after its last phase. It must have gone, cleanly and with everything it
    /// started, before the pickup's input begins.
    func finish(deadline: Double) async throws {
        guard let child = process else { return }
        try? requests?.close()
        requests = nil
        let until = min(deadline, ProcessInfo.processInfo.systemUptime + 2)
        while child.isRunning, ProcessInfo.processInfo.systemUptime < until {
            await Task.detached { try? await Task.sleep(nanoseconds: 5_000_000) }.value
        }
        let clean = !child.isRunning && child.terminationReason == .exit && child.terminationStatus == 0
        try? captureDescendants()
        guard await close(), clean else { throw Failure.rejected("Read child did not end cleanly") }
    }

    func close() async -> Bool {
        guard let child = process else { return true }
        try? requests?.close()
        requests = nil
        try? captureDescendants()
        let stages: [(Int32, Double)] = [(SIGTERM, 3), (SIGKILL, 3)]
        for (number, wait) in stages {
            let alive = descendants.values.filter(sameProcess)
            if !child.isRunning && alive.isEmpty && groupAbsent() { break }
            // Signal the private group only while its exact leader is still ours.
            if let group, let leader, sameProcess(leader) {
                _ = Darwin.kill(-group, number); signals.append("group:" + String(group) + ":" + String(number))
            } else if child.isRunning {
                _ = Darwin.kill(child.processIdentifier, number); signals.append("child:" + String(child.processIdentifier) + ":" + String(number))
            }
            for item in alive where sameProcess(item) {
                _ = Darwin.kill(item.pid, number); signals.append("descendant:" + String(item.pid) + ":" + String(number))
            }
            let until = ProcessInfo.processInfo.systemUptime + wait
            while ProcessInfo.processInfo.systemUptime < until {
                if !child.isRunning && descendants.values.allSatisfy({ !sameProcess($0) }) && groupAbsent() { break }
                await Task.detached { try? await Task.sleep(nanoseconds: 25_000_000) }.value
            }
        }
        let descendantsExited = descendants.values.allSatisfy { !sameProcess($0) }
        let absent = groupAbsent()
        if !child.isRunning { child.waitUntilExit() }
        receipt = Receipt(leader: leader, observedDescendants: descendants.values.sorted { $0.pid < $1.pid },
            childReaped: !child.isRunning, observedDescendantsExited: descendantsExited,
            processGroupAbsent: absent, signals: signals)
        guard !child.isRunning, descendantsExited, absent else { return false }
        process = nil; group = nil; leader = nil; descendants = [:]
        stdoutURL = nil; stderrURL = nil; answered = 0
        return true
    }
}
