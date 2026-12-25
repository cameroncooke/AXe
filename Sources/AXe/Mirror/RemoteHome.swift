import Foundation

/// Where `axe remote` keeps what it owns: the host key, the paired devices, the builds on offer,
/// the bridge's device records and the state of the background services.
///
/// `AXE_REMOTE_HOME` names another folder. A test, or a second copy of the AXe app, then has its own
/// key, its own paired devices and its own services, and never touches the user's.
enum RemoteHome {
    static var override: URL? {
        guard let path = ProcessInfo.processInfo.environment["AXE_REMOTE_HOME"], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var root: URL {
        override ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AXe", isDirectory: true)
    }

    /// With a folder of its own, everything that shares it takes its locks, so a host that some
    /// other AXe started elsewhere is none of its business.
    static var isOwn: Bool { override != nil }
}
