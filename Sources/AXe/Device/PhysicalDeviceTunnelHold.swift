import Foundation

/// Keeps CoreDevice's tunnel to a device on the network open while the broker works.
///
/// AXe does not make its own tunnel: it talks to the device over the one CoreDevice opens. For a device
/// on a cable that tunnel stays. For a device on Wi-Fi, CoreDevice closes it about ten seconds after the
/// last CoreDevice client finishes, whatever AXe is still sending through it (iPhone Duo and iPad Pro,
/// iOS 27, Xcode 27.3 beta 2, 2 December 2026: `devicectl list devices` went from "connected" to
/// "available (paired)" 8 to 14 seconds after a `devicectl` call). Every request then goes unanswered
/// until something asks CoreDevice for the device again: reads failed after their whole time limit,
/// `split-view` reported a time-out after it had acted, and an agent action that reads twice lost its
/// tunnel part way. It did not show while Xcode's Device Hub was open, which holds the tunnel itself.
///
/// A `devicectl` command that is waiting counts as a client. `device notification observe`, waiting for
/// a notification nobody posts, held the tunnel "connected" for the 45 seconds it ran and the tunnel
/// closed ten seconds after it exited. The broker runs one for as long as it holds a network device,
/// and starts the next when one ends. It sends nothing to the screen and does not keep the device awake.
final class PhysicalDeviceTunnelHold: @unchecked Sendable {
    /// How long one waiting command runs before the next replaces it; a broker that died leaves one for
    /// at most this long.
    static let sessionSeconds = 120
    private static let notification = "com.cameroncooke.axe.tunnel-hold"

    private let device: String
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false

    /// Nil for a device on a cable, whose tunnel CoreDevice keeps.
    init?(device: CoreDevice) {
        guard Self.isNetwork(transport: device.transport) else { return nil }
        self.device = device.identifier
    }

    static func isNetwork(transport: String?) -> Bool {
        guard let transport = transport?.lowercased() else { return false }
        return transport.contains("network") || transport.contains("wifi") || transport.contains("wireless")
    }

    /// Starts the waiting command, or the next one when the last has ended. Never throws: a hold that
    /// cannot start leaves the broker as it was before.
    func ensureRunning() {
        lock.withLock {
            guard !stopped, process?.isRunning != true else { return }
            let next = Process()
            next.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            next.arguments = ["devicectl", "device", "notification", "observe", "--device", device,
                              "--name", Self.notification, "--session-timeout", String(Self.sessionSeconds),
                              "--timeout", String(Self.sessionSeconds + 10), "--quiet"]
            next.standardInput = FileHandle.nullDevice
            next.standardOutput = FileHandle.nullDevice
            next.standardError = FileHandle.nullDevice
            // One that ended at once could not reach the device; the next lease tries again, not a loop.
            let started = ProcessInfo.processInfo.systemUptime
            next.terminationHandler = { [weak self] _ in
                guard ProcessInfo.processInfo.systemUptime - started >= 10 else { return }
                self?.ensureRunning()
            }
            do {
                try next.run()
                process = next
                PhysicalDeviceTrace.note("tunnel.hold", seconds: nil, "started, pid \(next.processIdentifier)")
            } catch {
                process = nil
                PhysicalDeviceTrace.note("tunnel.hold", seconds: nil, "could not start: \(error)")
            }
        }
    }

    func stop() {
        let running: Process? = lock.withLock {
            stopped = true
            defer { process = nil }
            return process
        }
        guard let running, running.isRunning else { return }
        running.terminationHandler = nil
        running.terminate()
    }

    deinit { stop() }
}
