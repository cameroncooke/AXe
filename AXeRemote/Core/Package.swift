// swift-tools-version: 6.0
import PackageDescription

// Everything the AXe app decides, with no window in it: what `axe` reported, what should be
// running, when to try again and what the menu says. The app draws it; `swift test` proves it.
let package = Package(
    name: "RemoteCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RemoteCore", targets: ["RemoteCore"])],
    targets: [
        .target(name: "RemoteCore"),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"], resources: [.copy("Fixtures")]),
    ]
)
