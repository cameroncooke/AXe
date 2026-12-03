import FBControlCore
import Foundation
import FBSimulatorControl

struct PhysicalAccessibilitySnapshot: Sendable {
    let json: Data
    let roots: [AccessibilityElement]
    let display: PhysicalDeviceDisplay
}

struct PhysicalSemanticPressReceipt: Codable, Sendable {
    let identifier: String
    let stateBefore: Bool
    let stateAfter: Bool
    let readbackCount: Int
    let outcome: String
    let delivery: String
}

enum PhysicalAccessibility {
    /// Upper bound for one tree read: the pushed tree pair plus any live translator lookups. A device takes
    /// about 0.9 s plus 44 ms per element (measured on an iPad Pro: 148 elements in 7.3 s, 188 in 9.1 s), so
    /// this allows about 330 elements; the 6 s it used to be failed every screen above about 115.
    static let readBudget: TimeInterval = 20

    static func projectionEntries(_ archive: PhysicalAXTreeArchive) -> [FBPhysicalAXTreeProjection.Entry] {
        archive.entries.map {
            FBPhysicalAXTreeProjection.Entry(requestType: $0.requestType, pid: $0.pid,
                                             objectID: $0.objectID, attribute: $0.attribute)
        }
    }

    /// An application outside the pushed tree, such as the right half's in split view, is read a level
    /// at a time: each level's whole-element reads go together and are answered in the order they went
    /// (iPhone Duo, iOS 27.3, 3 December 2026: 42 reads of five screens, each read both ways, gave the
    /// same tree every time, with up to 21 reads in flight answered in 0.1 s; one at a time they took
    /// 70 ms each). `AXE_LIVE_BATCH=off` reads one element at a time, and `compare` reads both ways and
    /// traces whether they matched. Read when the broker starts.
    static let liveBatch = ProcessInfo.processInfo.environment["AXE_LIVE_BATCH"].flatMap { $0.isEmpty ? nil : $0 }

    /// The one application a read wants in full: the process named, or the frontmost when none is.
    struct Bound: Sendable {
        let pid: Int32?
    }

    static func project(_ archive: PhysicalAXTreeArchive, display: PhysicalDeviceDisplay, windowed: Bool = false,
                        additionalKeys: Set<FBAXKeys> = [], whole: Bound? = nil,
                        forward: ((FBPhysicalAXTreeProjection.LiveRequest) throws -> Data)? = nil,
                        forwardMany: (([FBPhysicalAXTreeProjection.LiveRequest]) throws -> [Data])? = nil) throws -> PhysicalAccessibilitySnapshot {
        let json: Data
        let roots: [AccessibilityElement]
        do {
            if let forward, display.isSecondaryBuiltIn {
                // An iPhone Duo's inner screen can show a second app the pushed tree does not hold.
                json = try FBPhysicalAXTreeProjection.read(archive: archive.data, entries: projectionEntries(archive),
                                                           forward: forward, forwardMany: forwardMany,
                                                           additionalKeys: additionalKeys) { root, reader in
                    try PhysicalSplitView.merged(root: root, reader: reader, display: display, whole: whole)
                }
            } else if let forward, windowed {
                // An iPad's app is a window that can be anywhere on screen.
                json = try FBPhysicalAXTreeProjection.read(archive: archive.data, entries: projectionEntries(archive),
                                                           forward: forward, additionalKeys: additionalKeys) { root, reader in
                    try PhysicalSplitView.placedInWindow(root: root, reader: reader, display: display)
                }
            } else {
                json = try FBPhysicalAXTreeProjection.json(archive: archive.data, entries: projectionEntries(archive),
                                                             forward: forward, additionalKeys: additionalKeys)
            }
            roots = try JSONDecoder().decode([AccessibilityElement].self, from: json)
        } catch let failure as CLIOutputFailure {
            // A live lookup that timed out or did not match keeps its own code and message.
            throw failure
        } catch {
            try Task.checkCancellation()
            throw Self.unavailable
        }
        // The pushed application, and in split view the one beside it. Split view can leave the pushed
        // one out, when SpringBoard no longer names it as on screen.
        guard let pushed = archive.rootIdentity?.pid, !roots.isEmpty,
              roots.count > 1 || roots[0].pid != pushed || roots[0].children?.isEmpty == false,
              roots.contains(where: { $0.pid == pushed }) || display.isSecondaryBuiltIn else {
            throw unavailable
        }
        return PhysicalAccessibilitySnapshot(json: json, roots: roots, display: display)
    }

    private static var unavailable: CLIOutputFailure {
        CLIOutputFailure(code: "treeUnavailable",
            message: "AXe could not read a complete accessibility tree. Close any blocking alert on the device and retry.")
    }
}
