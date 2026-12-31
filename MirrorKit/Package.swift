// swift-tools-version:5.10
import PackageDescription

// Everything AXe's viewer apps share. Each feature is a module that knows nothing of the platform
// it runs on; the iOS and macOS apps are thin layers that supply the few platform pieces a feature
// asks for (see `MirrorPlatform`) and decide how the screens are presented.
//
//   MirrorProtocol   what the viewer and `axe remote` say to each other (the CLI compiles the same files)
//   MirrorCore       this device's identity, the Macs it is paired with, and the connection to one
//   MirrorSession    one visit to a Mac: its simulators, its builds and the live picture
//   MirrorUI         drawings, layout helpers and the seam to the platform's own views
//   …Feature         one screen or flow each, in SwiftUI

// The protocol files keep what only a viewer needs behind this, as the command's own package does.
let shared: [SwiftSetting] = [.define("AXE_MIRROR")]

func feature(_ name: String, _ dependencies: [Target.Dependency] = []) -> Target {
    .target(name: name, dependencies: ["MirrorProtocol", "MirrorCore", "MirrorSession", "MirrorUI"] + dependencies, swiftSettings: shared)
}

let package = Package(
    name: "MirrorKit",
    platforms: [.iOS("17.5"), .macOS("14.5")],
    products: [
        .library(name: "MirrorKit", targets: [
            "MirrorProtocol", "MirrorCore", "MirrorSession", "MirrorUI",
            "PairingFeature", "SimulatorsFeature", "BuildsFeature", "HubFeature", "StreamFeature", "SigningFeature",
        ]),
    ],
    dependencies: [
        .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0"),
    ],
    targets: [
        .target(name: "MirrorProtocol", dependencies: [.product(name: "IrohLib", package: "iroh-ffi")], swiftSettings: shared),
        .target(name: "MirrorCore", dependencies: ["MirrorProtocol", .product(name: "IrohLib", package: "iroh-ffi")], swiftSettings: shared),
        .target(name: "MirrorSession", dependencies: ["MirrorProtocol", "MirrorCore"], swiftSettings: shared),
        .target(name: "MirrorUI", dependencies: ["MirrorProtocol", "MirrorCore", "MirrorSession"], swiftSettings: shared),
        feature("PairingFeature"),
        feature("SimulatorsFeature"),
        feature("BuildsFeature"),
        feature("HubFeature", ["SimulatorsFeature", "BuildsFeature"]),
        feature("StreamFeature", ["SimulatorsFeature", "BuildsFeature", "HubFeature"]),
        feature("SigningFeature"),
        .testTarget(name: "MirrorKitTests", dependencies: ["MirrorProtocol", "MirrorCore", "MirrorSession", "PairingFeature"], swiftSettings: shared),
    ]
)
