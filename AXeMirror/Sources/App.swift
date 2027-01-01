import AVFoundation
import CryptoKit
import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SwiftUI
import UIKit
import UserNotifications

/// AXe Mirror for iPhone and iPad. Everything the app does is in the MirrorKit modules, which a
/// Mac uses too. This layer is what only iOS has: the camera that scans a pairing code, the view a
/// finger touches the picture through, the trackpad, the folding Duo, the floating tutorial video,
/// and the home screen that ties the shared screens together.
@main
struct AXeMirrorApp: App {
    @State private var model: MirrorModel

    init() {
        IOSPlatform.install()
        let model = MirrorModel()
        _model = State(initialValue: model)
#if AXE_MIRROR_VPN
        PairingCodeBanner.model = model
        UNUserNotificationCenter.current().delegate = PairingCodeBanner.shared
#endif
    }

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
                .task { await model.loadSettings() }
#if AXE_MIRROR_VPN
                // The code of a pairing with Xcode is typed in Settings, so it has to be seen
                // there: in a notification. Asked when the app opens, once, and not at the
                // moment of pairing, where the question came up over the steps it was for.
                .task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
#endif
        }
    }
}

/// What iOS supplies to the shared modules.
@MainActor
enum IOSPlatform {
    /// `-MirrorSampleSigningKey YES` gives the app a made-up signing key, kept only while it
    /// runs: for pictures of the Signing screens. Not used in normal runs.
    private static func sampleSigningKeys() -> (any SigningKeyBox)? {
        guard UserDefaults.standard.bool(forKey: "MirrorSampleSigningKey"),
              let key = try? MirrorSigningKey(keyID: "SAMPLEX4Q9", issuerID: "57246542-96fe-1a63-e053-0824d011072a",
                                              privateKey: P256.Signing.PrivateKey().pemRepresentation) else { return nil }
        return MemorySigningKeyBox(KeptSigningKey(key: key))
    }

    static func install() {
        var platform = MirrorPlatform()
        platform.deviceName = { UIDevice.current.name }
        platform.copy = { UIPasteboard.general.string = $0 }
        platform.open = { url, done in UIApplication.shared.open(url) { done($0) } }
        platform.keepScreenAwake = { UIApplication.shared.isIdleTimerDisabled = $0 }
        platform.beginBackgroundWork = { expired in
            UIApplication.shared.beginBackgroundTask(expirationHandler: expired).rawValue
        }
        platform.endBackgroundWork = { token in
            guard token != UIBackgroundTaskIdentifier.invalid.rawValue else { return }
            UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
        }
        platform.makeSurface = { StreamSurfaceView() }
        platform.hasCamera = { AVCaptureDevice.default(for: .video) != nil }
        platform.deviceWord = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        platform.signingKeys = sampleSigningKeys() ?? KeychainSigningKeyBox()
#if AXE_MIRROR_VPN
        platform.vpn = AppVPN.shared
#endif
        MirrorPlatform.current = platform

        var views = MirrorPlatformViews()
        views.surface = { AnyView(SurfaceHost(session: $0)) }
        views.trackpad = { AnyView(Trackpad(pointer: $0)) }
        views.codeScanner = { active, onCode in AnyView(QRScanner(isActive: active, onCode: onCode)) }
        views.makeTutorial = { TutorialPlayer(resource: "trust-tutorial") }
        MirrorPlatformViews.current = views
    }
}
