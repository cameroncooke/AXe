import Foundation

/// Whether this Mac has a valid Xcode selected.
///
/// AXe never chooses an Xcode: `DEVELOPER_DIR`, then `xcode-select`, do. That choice is often left
/// pointing at an Xcode an update has since replaced, or at the Command Line Tools, and then nothing
/// that needs Xcode runs. AXe says so, and leaves putting it right to the person.
enum XcodeSelection {
    static let message = "No valid Xcode is selected on this Mac. Select one with xcode-select in Terminal, "
        + "for example: sudo xcode-select -s /Applications/Xcode.app"

    /// The developer directory that is chosen, whether or not anything is there.
    static var selected: String {
        let named = ProcessInfo.processInfo.environment["DEVELOPER_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        // With nothing chosen, xcode-select takes /Applications/Xcode.app when there is one.
        return named ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
            ?? "/Applications/Xcode.app/Contents/Developer"
    }

    static var isValid: Bool {
        isValid(selected: selected, exists: FileManager.default.fileExists(atPath: selected + "/usr/bin/xcodebuild"))
    }

    /// The selected Xcode's version as it gives it, "27.3", or nil when it cannot be read.
    static var version: String? {
        let plist = URL(fileURLWithPath: selected).deletingLastPathComponent().appendingPathComponent("version.plist")
        guard let data = try? Data(contentsOf: plist),
              let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return read["CFBundleShortVersionString"] as? String
    }

    /// The first Xcode whose devices pair and connect over a network as the Wireless Bridge
    /// needs: Xcode 26 has no wireless pairing of this kind.
    static let wirelessPairing = 27

    /// Whether a selected Xcode of this version is too old for the Wireless Bridge. One whose
    /// version cannot be read is not called old: no valid Xcode has its own message.
    static func isTooOldForBridge(_ version: String?) -> Bool {
        guard let major = version?.split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return major < wirelessPairing
    }

    /// An Xcode that is still there: not one that has been removed, and not the Command Line Tools.
    static func isValid(selected: String, exists: Bool) -> Bool {
        exists && selected.contains(".app/Contents/Developer")
    }
}
