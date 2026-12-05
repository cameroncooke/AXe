import Foundation
import Testing

/// The measured display for the Controls page: the Duo's verified two-panel catalogue on the Duo, and
/// the one integrated panel anywhere else, where the Duo's two-panel checks cannot pass.
func controlsCatalogue(boot: String? = nil) async throws -> DuoCatalogue {
    if isDuoPlaygroundE2EEnabled { return try await DuoPlaygroundSession().catalogue(boot: boot) }
    let udid = try TestHelpers.requireSimulatorUDID()
    let command = [try TestHelpers.getAxePath(), "displays", "--verbose", "--udid", udid].map(shellQuote).joined(separator: " ")
    let output = try await CommandRunner.run(command, timeout: 35)
    let value = try JSONDecoder().decode(DuoCatalogue.self, from: Data(output.output.utf8))
    try #require(value.requestedSimulatorUDID == UUID(uuidString: udid) && !value.bootIdentity.isEmpty,
        "The display catalogue names another simulator or no boot.")
    try #require(value.panels == [value.activePanel], "A single-screen simulator reports one active integrated panel.")
    try #require(boot == nil || value.bootIdentity == boot, "The simulator rebooted during the check.")
    _ = try value.activePanel.rotationDegrees()
    return value
}

/// The active panel's size in points, as the app lays it out in the panel's current rotation.
func controlsLogicalSize(_ panel: DuoPanel) throws -> (width: Double, height: Double) {
    let scale = Double(panel.pointScale)
    let sideways = [90, 270].contains(try panel.rotationDegrees())
    return sideways ? (panel.nativePixelHeight / scale, panel.nativePixelWidth / scale)
        : (panel.nativePixelWidth / scale, panel.nativePixelHeight / scale)
}

/// Names each check of a shared launch in the log, so a failure says which check it belongs to.
func controlsCheck(_ name: String, _ body: () async throws -> Void) async throws {
    let started = ProcessInfo.processInfo.systemUptime
    func elapsed() -> String { String(format: "%.1f s", ProcessInfo.processInfo.systemUptime - started) }
    print("Controls check started: \(name)")
    do { try await body() } catch {
        print("Controls check failed after \(elapsed()): \(name)")
        throw error
    }
    print("Controls check passed after \(elapsed()): \(name)")
}

extension PlaygroundControlsSession {
    /// Returns the page to its launch state between the checks of one launch: no focus or keyboard,
    /// callback counts other than contact phases cleared, text empty, sliders at 50, switch off,
    /// the page scrolled to the top and delayed targets hidden with no timer. Contact history is kept, so each
    /// check still compares against its own `before` read.
    func resetForNextCheck() async throws {
        try await show("feature.reset")
        let value = try await documents.waitFor("reset page with no focus, keyboard or held contact") {
            $0.activeWindowTouches == 0 && !$0.textFocused && !$0.keyboardVisible && $0.text.isEmpty && !$0.switchOn
                && $0.slider == 50 && !$0.waitTargetVisible && !$0.waitDuplicateVisible
        }
        try value.requireClear()
        try #require(value.counts.keys.allSatisfy { $0.hasPrefix("windowTouch") }, "Reset kept a callback count.")
    }
}

extension PlaygroundAgentFeatureSession {
    /// The same reset for checks that drive the page through an agent session.
    func resetForNextCheck() async throws {
        try await show("feature.reset")
        let value = try await document.waitFor("reset page with no focus, keyboard or held contact") {
            $0.activeWindowTouches == 0 && !$0.textFocused && !$0.keyboardVisible && $0.text.isEmpty && !$0.switchOn
        }
        try value.requireClear()
        try #require(value.counts.keys.allSatisfy { $0.hasPrefix("windowTouch") }, "Reset kept a callback count.")
    }
}
