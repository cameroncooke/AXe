import Foundation

/// Devices that have reported one built-in display. A screenshot of such a device is of its default
/// display and need not ask first which display is active, as an iPhone Duo's must; the number of
/// displays a device is built with does not change.
struct DeviceSingleDisplayStore: Sendable {
    static let shared = DeviceSingleDisplayStore(fileURL: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.cameroncooke.axe", isDirectory: true)
        .appendingPathComponent("device-single-display.json"))

    let fileURL: URL

    func contains(_ deviceIdentifier: String) -> Bool {
        identifiers().contains(deviceIdentifier.uppercased())
    }

    func remember(_ deviceIdentifier: String) throws {
        var all = identifiers()
        guard all.insert(deviceIdentifier.uppercased()).inserted else { return }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(all.sorted()).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func identifiers() -> Set<String> {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(saved)
    }
}
