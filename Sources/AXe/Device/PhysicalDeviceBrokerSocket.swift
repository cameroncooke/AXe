import Darwin
import Dispatch
import Foundation

/// Owns one socket descriptor of a device's input service. Messages are the frames every input
/// service uses (`HIDBroker.frame`). A cancellation shuts it down but leaves close to the last owner.
final class PhysicalDeviceBrokerSocket: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "axe.physical-broker.io", attributes: .concurrent)
    let descriptor: Int32

    init(_ descriptor: Int32) throws {
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            Darwin.close(descriptor)
            throw PhysicalDeviceBrokerProtocol.unavailable
        }
        self.descriptor = descriptor
        HIDBroker.configureNoSignalPipe(descriptor)
    }

    deinit { Darwin.close(descriptor) }

    func interrupt() {
        _ = Darwin.shutdown(descriptor, SHUT_RDWR)
    }

    func verifiedPeerPID(executable: String) throws -> Int32 {
        var uid = uid_t.max
        var gid = gid_t.max
        guard getpeereid(descriptor, &uid, &gid) == 0, uid == geteuid() else {
            throw PhysicalDeviceBrokerProtocol.mismatch
        }
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
              length == MemoryLayout<pid_t>.size, pid > 0 else {
            throw PhysicalDeviceBrokerProtocol.mismatch
        }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else {
            throw PhysicalDeviceBrokerProtocol.mismatch
        }
        let peer = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        guard peer == executable else { throw PhysicalDeviceBrokerProtocol.mismatch }
        return pid
    }

    static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    func read<T: Decodable>(_ type: T.Type, timeoutMilliseconds: Int) throws -> T {
        try HIDBroker.configureReceiveTimeout(descriptor, milliseconds: timeoutMilliseconds)
        return try HIDBroker.readFrame(type, from: descriptor)
    }

    static func packet(_ value: some Encodable) throws -> Data {
        try HIDBroker.frame(value)
    }

    func write(_ packet: Data, timeoutMilliseconds: Int = PhysicalDeviceBrokerProtocol.frameTimeoutMilliseconds) throws {
        try HIDBroker.configureSocketTimeouts(descriptor, readMilliseconds: PhysicalDeviceBrokerProtocol.frameTimeoutMilliseconds,
                                              writeMilliseconds: timeoutMilliseconds)
        try HIDBroker.writeAll(packet, to: descriptor)
    }

    /// While the worker executes a request, any incoming byte or EOF ends the sequential lease.
    func peerIsWaiting(milliseconds: Int32) -> Bool {
        var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let count = Darwin.poll(&event, 1, milliseconds)
        return count == 0 || (count < 0 && errno == EINTR)
    }
}
