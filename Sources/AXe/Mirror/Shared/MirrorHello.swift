import Foundation
// Shared with the AXe Mirror app: this file is compiled into the Mac's `axe` and into the viewer.

// How the two sides of a pairing know what the other can do.
//
// A Mac's `axe`, the iPhone app and the Mac app are released apart, so any of them can meet an
// older or a newer one. Each says what it is when it pairs and again each time it connects: its
// product, its version and the features it has. A feature is asked for by name and never worked
// out from a version, because a version does not say it: an `axe` built without the Wireless
// Bridge has none at any version, and an app built without the VPN is the same version as one built with it.
//
// A side that says nothing is older than the first version that said anything, and has none of
// the features named here. That is the one rule for every older version; nothing else guesses.
//
// What a person is told never names the version a feature needs: each product is released on its
// own, so a number written into one of them is a guess about another, and an app on the App Store
// cannot take it back. It says what the other side runs, that it lacks the feature, and to update.
// The first version with a feature is kept only to tell a copy too old for it from one new enough
// and made without it.
//
// To add a feature: name it in `MirrorFeature`, give it its title and the first version of each
// product that has it, and have each side list it when it really has it.

/// One of the three things a person installs.
public enum MirrorProduct: String, Codable, Sendable {
    /// `axe` on a Mac: the host, whether it was started from a terminal or by AXe for Mac.
    case axe
    /// The app for iPhone and iPad.
    case mirror = "AXe Mirror"
    /// The Mac app, when it shows another Mac's simulators and builds.
    case mac = "AXe for Mac"

    /// As a sentence names it.
    public var title: String { self == .axe ? "AXe" : rawValue }

}

/// Something one side can do that the other may meet a version without.
public enum MirrorFeature: String, CaseIterable, Codable, Sendable {
    /// Xcode on the Mac reaching the device from another network: the Wireless Bridge on the Mac,
    /// the Developer VPN in the app.
    case developerVPN
    /// The device can reach a Mac's first-time Xcode pairing listener through the Developer VPN.
    case pairingRelay
    /// The device supplies its current public Xcode discovery record over the Developer VPN.
    case deviceDiscovery
    /// A build sent from a Mac to the devices connected to it: the host passes it on, the app
    /// shows it as a build that is ready.
    case buildOffers
    /// The device keeps its owner's App Store Connect key and hands it to the Mac, which signs
    /// builds for the owner's devices with it (`MirrorSigning.swift`).
    case signing

    public var title: String {
        switch self {
        case .developerVPN: "Developer VPN"
        case .pairingRelay: "First-time Xcode pairing"
        case .deviceDiscovery: "Remote device discovery"
        case .buildOffers: "Send to iPhone"
        case .signing: "Signing"
        }
    }

    /// The first version of `product` that has this, or nil if no version of it does.
    public func since(_ product: MirrorProduct) -> String? {
        switch (self, product) {
        case (.developerVPN, .axe), (.pairingRelay, .axe), (.deviceDiscovery, .axe), (.buildOffers, .axe): "2.4"
        case (.developerVPN, .mirror), (.pairingRelay, .mirror), (.deviceDiscovery, .mirror), (.buildOffers, .mirror): "1.3"
        case (.signing, .axe): "2.5"
        case (.signing, .mirror): "1.3.1"
        case (.signing, .mac): "1.1"
        // A Mac cannot install an iOS build, and Xcode reaches a Mac without a tunnel.
        case (.developerVPN, .mac), (.pairingRelay, .mac), (.deviceDiscovery, .mac), (.buildOffers, .mac): nil
        }
    }
}

/// What a Mac sends a paired device that connects: its hello, and its Developer VPN's identity
/// for a device that gave its own. The two are otherwise only exchanged when pairing, so a device
/// paired before its app had the Developer VPN would have to be paired again to use it.
/// It reads as a hello to an app that looks no further.
/// Whether the Mac's Wireless Bridge is running: a Developer VPN has nothing to connect to
/// while it is not.
///
/// While it runs, `state` and `step` say how far it has got with this device, as `axe remote
/// status` does: the Developer VPN being connected is the first of several steps, and the rest
/// are things to do on the device, so the device is where they are said.
public struct MirrorBridgeState: Codable, Equatable, Sendable {
    public var running: Bool
    /// "waiting", "connected", "ready", "failed" and others to come.
    public var state: String?
    /// What it waits for: "checking", "moving" and "xcode" (nothing to do), "unplug",
    /// "leaveNetwork" and "joinWiFi" (asked of the device's owner), "reconnect". "pairXcode"
    /// when Xcode on the Mac does not know the device and waits for it to be paired from the
    /// device's Settings, and "pairUnavailable" when that Mac cannot do so. None once ready, or
    /// "moved" when nothing was asked on the way.
    public var step: String?
    /// The device the bridge is running for, when that is not the one that asked: the bridge
    /// serves one device at a time, and its state is then no news for this one.
    public var other: String?
    /// While the step is "pairXcode" and a pairing is under way: the code Apple's pairing
    /// service on the Mac made, to type on the device. Only the device being paired is told.
    public var pairingCode: String?
    /// Whether Xcode on the Mac trusts this device, as far as its bridge knows: "unknown" while
    /// it is finding out, then "paired", "notPaired", "pairing" while a code waits to be typed,
    /// or "pairFailed" after a try that did not finish. None from a Mac that does not say, and
    /// from one that had nothing to find out.
    public var xcode: String?

    public init(running: Bool, state: String? = nil, step: String? = nil, other: String? = nil, pairingCode: String? = nil,
                xcode: String? = nil) {
        self.running = running
        self.state = state
        self.step = step
        self.other = other
        self.pairingCode = pairingCode
        self.xcode = xcode
    }
}

public struct MirrorGreeting: Codable, Equatable, Sendable {
    public var product: String
    public var version: String
    public var features: [String]
    public var vpnHostID: String?

    public init(_ hello: MirrorHello, vpnHostID: String? = nil) {
        product = hello.product
        version = hello.version
        features = hello.features
        self.vpnHostID = vpnHostID
    }
}

/// What one side tells the other about itself.
public struct MirrorHello: Codable, Equatable, Sendable {
    public var product: String
    public var version: String
    /// Names from `MirrorFeature`. One this version does not know is kept and passed over.
    public var features: [String]
    /// The hardware it runs on as Apple names the model, "iPhone19,4": how a Mac tells which of
    /// Xcode's devices a paired iPhone is. Nil from a Mac, a simulator and an app before 1.3.
    public var device: String?

    public init(product: MirrorProduct, version: String, features: [MirrorFeature], device: String? = nil) {
        self.product = product.rawValue
        self.version = Self.plain(version)
        self.features = features.map(\.rawValue)
        self.device = device
    }

    public func has(_ feature: MirrorFeature) -> Bool { features.contains(feature.rawValue) }

    /// "AXe 2.4.0", "AXe Mirror 1.3".
    public var title: String { "\(MirrorProduct(rawValue: product)?.title ?? product) \(version)" }

    /// A build made from source between releases: `axe` then names the last release and the
    /// commits since, "2.3.0-5-g003d0be". It is newer than the release it names by an amount its
    /// number does not say, so its version is never the reason it lacks something.
    var isDevelopmentBuild: Bool {
        version.range(of: #"-\d+-g[0-9a-f]+"#, options: .regularExpression) != nil
    }

    /// A version as a sentence gives it: `axe` calls its own "v2.4.0".
    static func plain(_ version: String) -> String {
        version.hasPrefix("v") ? String(version.dropFirst()) : version
    }

    /// Whether `version` is `other` or later, by the numbers each starts with: "2.4.0-beta.1" and
    /// "2.4.0-5-g003d0be" are both 2.4.0.
    static func version(_ version: String, isAtLeast other: String) -> Bool {
        func numbers(_ text: String) -> [Int] {
            let start = plain(text).prefix { $0.isNumber || $0 == "." }
            return start.split(separator: ".").map { Int($0) ?? 0 }
        }
        let have = numbers(version), need = numbers(other)
        for index in 0..<max(have.count, need.count) {
            let a = index < have.count ? have[index] : 0, b = index < need.count ? need[index] : 0
            if a != b { return a > b }
        }
        return true
    }
}

/// Why the other side cannot do something, said so that a person knows what to change. Every
/// place that tells someone the other side is too old says it with these words and no others:
/// what the feature requires, then what the other side runs, then what to do.
public struct MirrorGap: Equatable, Sendable {
    /// What the feature requires and what the other side runs, as whole sentences:
    /// "Signing requires AXe 2.5 or later. Studio runs AXe 2.4.1."
    public var text: String
    /// The same in a few words, for a row: "Requires AXe 2.5 or later".
    public var short: String
    /// True when a newer version would have it. False when the version is new enough and this
    /// copy was made without it, so that updating is not the answer.
    public var needsUpdate: Bool
    /// What to do about it when updating is the answer: "Update AXe on that Mac."
    public var fix: String?

    /// `text` with what to do about it.
    public var textAndFix: String { fix.map { "\(text) \($0)" } ?? text }

    private static func update(_ product: MirrorProduct) -> String {
        switch product {
        case .axe: "Update AXe on that Mac."
        case .mirror: "Update AXe Mirror on that device."
        case .mac: "Update AXe for Mac on that Mac."
        }
    }

    /// Nil when `hello` has the feature. `name` is the Mac's or the device's own name, and
    /// `expected` is what it is taken to run when it has not said.
    public static func find(_ feature: MirrorFeature, in hello: MirrorHello?, of name: String, expected: MirrorProduct) -> MirrorGap? {
        guard let hello else {
            // It said nothing of itself, so it is from before any version that has this.
            guard let since = feature.since(expected) else {
                return MirrorGap(text: "\(name) runs \(expected.title), which does not have \(feature.title).", short: "Not available", needsUpdate: false)
            }
            let requires = "equires \(expected.title) \(since) or later"
            return MirrorGap(text: "\(feature.title) r\(requires). \(name) runs an older version.", short: "R\(requires)",
                             needsUpdate: true, fix: update(expected))
        }
        if hello.has(feature) { return nil }
        let known = MirrorProduct(rawValue: hello.product)
        let product = known ?? expected
        if let since = feature.since(product), !hello.isDevelopmentBuild, !MirrorHello.version(hello.version, isAtLeast: since) {
            // A product this version has not heard of: its numbers are its own, so none is named.
            guard known != nil else {
                return MirrorGap(text: "\(name) runs \(hello.title), which has no \(feature.title).", short: "Not available", needsUpdate: true)
            }
            let requires = "equires \(product.title) \(since) or later"
            return MirrorGap(text: "\(feature.title) r\(requires). \(name) runs \(hello.title).", short: "R\(requires)",
                             needsUpdate: true, fix: update(product))
        }
        // New enough, and without it all the same.
        let why = feature == .developerVPN && product == .axe
            ? "That copy was built without the Wireless Bridge."
            : "That copy does not include \(feature.title)."
        return MirrorGap(text: "\(name) runs \(hello.title). \(why)", short: "Not available", needsUpdate: false)
    }
}
