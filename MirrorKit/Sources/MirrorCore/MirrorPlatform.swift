import AVFoundation
import CoreGraphics
import Foundation
import MirrorProtocol

/// What the shared code asks of the platform it runs on. The iOS app and the Mac app each set
/// `MirrorPlatform.current` once, as they start; nothing in the modules reaches for UIKit or
/// AppKit itself. The defaults do nothing, which is what a test wants.
@MainActor
public struct MirrorPlatform {
    public static var current = MirrorPlatform()

    /// The name this device gives a Mac it is paired with.
    public var deviceName: () -> String = { ProcessInfo.processInfo.hostName }
    /// Puts text on the pasteboard.
    public var copy: (String) -> Void = { _ in }
    /// Opens a link outside the app and says whether the system took it.
    public var open: (URL, @escaping (Bool) -> Void) -> Void = { _, done in done(false) }
    /// Keeps the screen from sleeping while a picture is on it.
    public var keepScreenAwake: (Bool) -> Void = { _ in }
    /// Asks for time to finish something after the app leaves the front. Returns a token for
    /// `endBackgroundWork`, and calls `expired` if the time runs out first.
    public var beginBackgroundWork: (_ expired: @escaping () -> Void) -> Int = { _ in 0 }
    public var endBackgroundWork: (Int) -> Void = { _ in }
    /// Makes the surface a stream's picture is drawn on and touched through.
    public var makeSurface: () -> any StreamSurface = { NoSurface() }
    /// The Developer VPN, in a build that has it. With it come first-time Xcode pairing through
    /// it and this device's public Xcode discovery record, which a Mac is told of by name.
    public var vpn: (any MirrorVPN)?
    /// Which app this is, and its version, for what a Mac is told when this device pairs and connects.
    public var product = MirrorProduct.mirror
    public var version: () -> String = { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    /// Whether there is a camera to scan a pairing code with.
    public var hasCamera: () -> Bool = { false }
    /// What a person does to choose something on this device: "Tap" on a touch screen, "Click" with
    /// a mouse. For the few sentences that say so.
    public var tapWord = "Tap"
    /// Whether this device can install the app builds a Mac publishes. A Mac cannot: it lists
    /// them, to read about and to pass on to a device that can.
    public var installsBuilds = true
    /// Whether the picture's room takes the picture's shape, as a Mac window does. There is then
    /// nothing to turn a simulator to fit: Fit to Screen is not offered, and an iPhone Duo opened
    /// flat is held the way its 3D drawing is.
    public var roomFollowsPicture = false
    /// The folder the paired Macs are recorded in. An iOS app's Application Support is its own; a
    /// Mac app shares that folder with every other app, so it names a folder inside it.
    public var storage: () -> URL = { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    /// This device's lasting identity, 32 bytes. On iOS it is kept in the Keychain; a Mac app keeps
    /// it where `axe` keeps its own keys, in a file only this account can read.
    public var identity: () -> Data = { Identity.load() }
    /// Where the owner's signing key is kept, for the Macs this one is paired with to sign with.
    public var signingKeys: (any SigningKeyBox)?
    /// Where in this app a key is added, as a sentence ends: "under Signing".
    public var signingPlace = "under Signing"
    /// Tells the owner that something waits for them in this app while they are looking
    /// elsewhere: a title and a line. Does nothing where the app cannot.
    public var notify: (_ title: String, _ text: String) -> Void = { _, _ in }
    /// What this device is called in a sentence: "iPhone", "iPad".
    public var deviceWord = "device"
    /// Where signing in to Apple happens (`AppleKeys`): App Store Connect, or a stand-in on this
    /// machine when the app is started for a test.
    public var appleSite = AppleKeys.site(from: ProcessInfo.processInfo.arguments)

    public init() {}

    /// What this app tells a Mac it is and can do: the features this build really has.
    public var hello: MirrorHello {
        var features: [MirrorFeature] = []
        if installsBuilds { features.append(.buildOffers) }
        if vpn != nil { features += [.developerVPN, .pairingRelay, .deviceDiscovery] }
        if signingKeys != nil { features.append(.signing) }
        return MirrorHello(product: product, version: version(), features: features, device: Self.deviceModel)
    }

    /// The hardware's model as Apple names it, "iPhone19,4". Nil on a Mac and in a simulator,
    /// which say only what processor they have.
    static var deviceModel: String? {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &bytes, &size, nil, 0) == 0 else { return nil }
        let model = String(cString: bytes)
        return model.hasPrefix("iPhone") || model.hasPrefix("iPad") ? model : nil
    }
}

/// The Developer VPN's part in pairing: its device ID goes to the Mac, and a Mac's profile is
/// removed with the Mac.
public protocol MirrorVPN: AnyObject {
    func publicDeviceID() async throws -> String
    func removeProfile(for hostID: String) async throws
    /// Turns the VPN off for as long as it takes iOS to replace this app, and has the new copy
    /// turn it on again. iOS will not install over an app whose VPN is running: it waits for the
    /// extension ("plugins are busy"), asks again every five seconds, and says nothing.
    @MainActor func makeWayForUpdate()
}

/// Where a stream's picture is drawn and its input comes from. A session owns one and never
/// knows what kind of view it is.
@MainActor
public protocol StreamSurface: AnyObject {
    /// Takes the flat picture's frames.
    var renderer: AVSampleBufferVideoRenderer { get }
    /// The video's size in pixels, which sets the picture's shape.
    var videoSize: CGSize { get set }
    /// The picture's size on screen, in points.
    var pictureSize: CGSize { get }
    /// A touch on the picture: its kind (1 down, 2 up, 3 cancel, 4 move, 5 a second finger
    /// joining), the points, the picture's size and the time.
    var onTouch: ((UInt8, [CGPoint], CGSize, TimeInterval) -> Void)? { get set }
    /// A key of a keyboard this device has: its number on the USB keyboard page, and whether it
    /// went down. A surface with no keyboard never calls it.
    var onKey: ((UInt32, Bool) -> Void)? { get set }
    /// The whole area the picture may use, in pixels, and the screen's refresh rate.
    var onPane: ((CGSize, Int) -> Void)? { get set }
    /// Draws the trackpad's pointer at a share of the picture; nil hides it.
    func showPointer(at place: CGPoint?, pressed: Bool)

    /// The folding device this surface can turn the picture into, where it has one.
    var fold: (any FoldSurface)? { get }
    var isFolding: Bool { get }
    func beginFolding(at degrees: Double, outerLit: Bool)
    func endFolding(outerLit: Bool, done: @escaping () -> Void)
}

/// An iPhone Duo drawn as a device that can be folded by hand.
@MainActor
public protocol FoldSurface: AnyObject {
    var renderers: [AVSampleBufferVideoRenderer] { get }
    var bottomReserve: CGFloat { get set }
    /// The angle the person let go at.
    var onFold: ((Double) -> Void)? { get set }
    /// The angle while it is being moved.
    var onFolding: ((Double) -> Void)? { get set }
    var onDragging: ((Bool) -> Void)? { get set }
    var hingeIsUpright: Bool { get }
    func turnWhenFolded(upright: Bool)
    func set(_ degrees: Double)
    func show(outerLit: Bool, pictureIsWide: Bool)
}

/// The angles an iPhone Duo can be left at.
public enum DuoFold {
    /// The lowest angle at which iOS lights the inner screen however the hinge got there. Measured
    /// on an iOS 27.3 Duo simulator (22 November 2026), held upright, on its left side and on its
    /// right side alike: opened from closed it lights from 83 degrees; folded down from flat it stays
    /// lit to 88 and goes dark at 87; folded down from 120 it stays lit to 86. Below, the outer screen
    /// is lit, facing away from whoever looks at the inner one.
    public static let lowestOpen = 90.0

    /// Where the device can rest with a screen in use: closed, on its outer screen, or open from
    /// `lowestOpen` to flat, on its inner screen. An angle in between goes to whichever is nearer.
    public static func usable(_ degrees: Double) -> Double {
        guard degrees > 0, degrees < lowestOpen else { return degrees }
        return degrees < lowestOpen / 2 ? 0 : lowestOpen
    }
}

/// The surface of a platform that has set none: it shows nothing and reports nothing.
@MainActor
private final class NoSurface: StreamSurface {
    let layer = AVSampleBufferDisplayLayer()
    var renderer: AVSampleBufferVideoRenderer { layer.sampleBufferRenderer }
    var videoSize = CGSize.zero
    var pictureSize: CGSize { .zero }
    var onTouch: ((UInt8, [CGPoint], CGSize, TimeInterval) -> Void)?
    var onKey: ((UInt32, Bool) -> Void)?
    var onPane: ((CGSize, Int) -> Void)?
    func showPointer(at place: CGPoint?, pressed: Bool) {}
    var fold: (any FoldSurface)? { nil }
    var isFolding: Bool { false }
    func beginFolding(at degrees: Double, outerLit: Bool) {}
    func endFolding(outerLit: Bool, done: @escaping () -> Void) { done() }
}
