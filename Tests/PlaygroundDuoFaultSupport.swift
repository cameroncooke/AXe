import Foundation
import Testing

/// Opens the phone and keeps the inner panel landscape, at 90 or 270, whichever is fewer turns from
/// where the previous case left it: a turn case leaves the panel one step on, and the next case need not
/// turn it back. The case changes the layout itself, so it verifies the new target separately.
func prepareDuoLandscapeChangingScreen(check: () async throws -> Void) async throws {
    let device = try DuoPlaygroundSession()
    let original = try await device.catalogue()
    var current = try await device.setPose(.open, boot: original.bootIdentity)
    for _ in 0..<2 {
        if [90, 270].contains(try current.activePanel.rotationDegrees()) { break }
        current = try await device.rotateRight(catalogue: current)
    }
    try #require([90, 270].contains(try current.activePanel.rotationDegrees()))
    let target = DuoPlaygroundLaunchTarget(bootIdentity: current.bootIdentity, panel: current.activePanel)
    try await DuoPlaygroundLaunchTarget.$current.withValue(target) { try await check() }
}
