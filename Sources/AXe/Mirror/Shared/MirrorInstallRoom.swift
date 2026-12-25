import Foundation
// Shared with the AXe Mirror app: this file is compiled into the Mac's `axe` and into the viewer.

/// What installing a build takes of the device's storage, judged before anything is fetched.
///
/// While iOS installs a build it is on the device three times over: the copy this app fetched from
/// the Mac and serves, the copy iOS's installer downloads from this app, and the app itself,
/// unpacked. iOS removes its own copy when it is done, and this app keeps its copy until the next
/// install (`MirrorViewerRules.tidyBuilds`). So an install needs more room than it ends up taking,
/// and iOS says nothing useful when there is not enough: the install just fails.
public struct MirrorInstallRoom: Equatable, Sendable {
    /// The build's file, in bytes: what is fetched from the Mac.
    public var package: Int
    /// The app once installed, in bytes, when the Mac says (`MirrorBuild.installedSize`).
    public var installed: Int?
    /// How much of the file this device already holds: all of it after an install before, part of
    /// it after a fetch that stopped.
    public var held: Int = 0
    /// The room the device has, in bytes. Nil when it does not say, and then nothing is judged by it.
    public var free: Int?

    /// A fetch of more than this is asked about first: 250 MB as iOS counts a file's size.
    public static let largeDownload = 250_000_000
    /// With less than this left once the app is installed, that is asked about first.
    public static let tight = 1_000_000_000

    /// What is still to come from the Mac.
    public var toFetch: Int { max(0, package - max(0, held)) }
    /// The app on the device. Without the Mac's figure, the package's own size: packed, an app is
    /// never larger than unpacked, so this is the least it can be.
    public var unpacked: Int { max(installed ?? package, 0) }
    /// The room the install needs while it runs.
    public var needed: Int { toFetch + package + unpacked }
    /// The room left when it is done, with this app's copy still kept.
    public var leftAfter: Int? { free.map { $0 - toFetch - unpacked } }

    public enum Verdict: Equatable {
        /// Nothing to say: fetch it.
        case install
        /// Fetch it if the person agrees.
        case ask(title: String, message: String)
        /// It cannot fit.
        case refuse(title: String, message: String)
    }

    /// Whether to go ahead, for a build called `name` ("Example 1.2 (7)").
    public func verdict(for name: String) -> Verdict {
        if let free, free < needed {
            return .refuse(title: "Not enough storage",
                           message: "Installing \(name) needs about \(Self.size(needed)) free, and this device has \(Self.size(max(0, free))). Free some space, then try again.")
        }
        let large = toFetch > Self.largeDownload
        let left = leftAfter.flatMap { $0 < Self.tight ? $0 : nil }
        guard large || left != nil else { return .install }
        // "is 800 MB to download", not "a 800 MB download": the size starts with any number.
        var message = "\(name) is \(Self.size(package)) to download"
        if let installed { message += " and takes \(Self.size(installed)) once installed" }
        message += "."
        if held > 0, toFetch > 0 { message += " \(Self.size(toFetch)) of it is still to come." }
        if let left { message += " That leaves about \(Self.size(max(0, left))) free on this device." }
        return .ask(title: large ? "This is a large download" : "Storage will be nearly full", message: message)
    }

    /// A number of bytes as iOS writes a file's size: "312 MB".
    public static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    public init(package: Int, installed: Int? = nil, held: Int = 0, free: Int? = nil) {
        self.package = package
        self.installed = installed
        self.held = held
        self.free = free
    }
}
