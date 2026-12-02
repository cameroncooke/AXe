import FBSimulatorControl
import Foundation

/// A developer's record of what the device broker did and how long each step took. Off unless
/// `AXE_DEVICE_TRACE` names a file when the broker starts; the broker then appends one line a step.
/// It is how the costs in `docs/device-support.md` were measured.
enum PhysicalDeviceTrace {
    private static let path = ProcessInfo.processInfo.environment["AXE_DEVICE_TRACE"].flatMap { $0.isEmpty ? nil : $0 }
    private static let lock = NSLock()

    static var isOn: Bool { path != nil }

    static func note(_ step: String, seconds: Double? = nil, _ detail: String = "") {
        guard let path else { return }
        var line = String(format: "%.3f\t%@", Date().timeIntervalSince1970, step)
        if let seconds { line += String(format: "\t%.3f", seconds) } else { line += "\t" }
        line += "\t" + detail.replacingOccurrences(of: "\n", with: " ") + "\n"
        lock.withLock {
            guard let handle = FileHandle(forWritingAtPath: path) ?? {
                FileManager.default.createFile(atPath: path, contents: nil)
                return FileHandle(forWritingAtPath: path)
            }() else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    /// Runs `work`, recording how long it took and whether it failed.
    static func measure<T>(_ step: String, _ work: () async throws -> T) async rethrows -> T {
        guard isOn else { return try await work() }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let value = try await work()
            note(step, seconds: ProcessInfo.processInfo.systemUptime - started)
            return value
        } catch {
            note(step, seconds: ProcessInfo.processInfo.systemUptime - started, "failed: \(error)")
            throw error
        }
    }

    /// One live request to the device made while a tree was being projected.
    static func forwarded<T>(_ request: FBPhysicalAXTreeProjection.LiveRequest, _ work: () throws -> T) rethrows -> T {
        guard isOn else { return try work() }
        let started = ProcessInfo.processInfo.systemUptime
        defer {
            note("live", seconds: ProcessInfo.processInfo.systemUptime - started,
                 "type \(request.requestType) attribute \(request.attribute) pid \(request.pid)")
        }
        return try work()
    }
}
