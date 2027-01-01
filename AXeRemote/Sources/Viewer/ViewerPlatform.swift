import AppKit
import MirrorCore
import MirrorUI
import SwiftUI

/// What a Mac supplies to the shared modules that show another Mac's simulators (MirrorKit). The
/// screens, the session and the pairing are the ones AXe Mirror uses on an iPhone; this is only
/// what differs here: the pasteboard, the picture's view with a mouse and a keyboard, and where
/// this Mac's records are kept.
@MainActor
enum ViewerPlatform {
    private static var awake: NSObjectProtocol?

    /// `home` is the folder `axe` keeps its own records in; the viewer's go in a folder inside it.
    /// `signingKeys` is the key this Mac hands to another Mac that asks to sign with it.
    static func install(home: URL, signingKeys: any SigningKeyBox) {
        let folder = home.appending(path: "viewer")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var platform = MirrorPlatform()
        platform.deviceName = { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }
        platform.copy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        platform.open = { url, done in done(NSWorkspace.shared.open(url)) }
        platform.keepScreenAwake = { on in
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = on ? ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated],
                                                              reason: "Showing a simulator from another Mac") : nil
        }
        platform.makeSurface = { SurfaceView() }
        platform.installsBuilds = false
        platform.product = .mac
        platform.tapWord = "Click"
        // The window takes the picture's shape, so there is no room to turn a simulator to fit.
        platform.roomFollowsPicture = true
        platform.signingKeys = signingKeys
        platform.signingPlace = "in Settings, under Signing"
        platform.storage = { folder }
        platform.identity = { identity(in: folder) }
        MirrorPlatform.current = platform

        var views = MirrorPlatformViews()
        views.surface = { AnyView(SurfaceHost(session: $0)) }
        MirrorPlatformViews.current = views
    }

    /// This Mac's lasting identity as a viewer: 32 random bytes in a file only this account can
    /// read, beside the keys `axe` keeps. The public half is the ID another Mac stores when paired.
    private static func identity(in folder: URL) -> Data {
        let file = folder.appending(path: "viewer-key")
        if let found = try? Data(contentsOf: file), found.count == 32 { return found }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let fresh = Data(bytes)
        FileManager.default.createFile(atPath: file.path, contents: fresh, attributes: [.posixPermissions: 0o600])
        return fresh
    }
}
