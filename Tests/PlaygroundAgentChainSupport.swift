import Foundation
import Testing

/// One named check inside a session that many checks share. Each check reads its own `before`
/// state, so a failure names the check and the checks before it are not repeated.
func agentCheck(_ name: String, _ body: () async throws -> Void) async throws {
    let started = ProcessInfo.processInfo.systemUptime
    print("Agent check started: \(name)")
    do {
        try await body()
    } catch {
        print("Agent check failed: \(name): \(error)")
        throw error
    }
    print(String(format: "Agent check passed: %@ (%.1f s)", name, ProcessInfo.processInfo.systemUptime - started))
}

extension PlaygroundAgentFeatureSession {
    /// Taps the page's Reset button. It ends editing and puts the slider, switch, text, gesture
    /// values and scroll offsets back to their launch values; contact history stays, and every count
    /// other than the contact phases starts again at zero.
    @discardableResult
    func resetControls() async throws -> PlaygroundControlsDocument {
        let result = try await command(["tap", "--agent", "--expected-pid", String(pid), "--id", "feature.reset",
            "--element-type", "Button"])
        try requireHIDSuccess(result, kind: "tap", events: 2)
        let reset = try await document.waitFor("controls back at launch values and input released") {
            $0.text.isEmpty && !$0.textFocused && !$0.keyboardVisible && $0.slider == 50 && !$0.switchOn
                && $0.pinchScale == 1 && $0.rotationRadians == 0 && $0.panX == 0 && $0.panY == 0
                && $0.pageOffsetY == 0 && $0.listOffsetY == 0 && $0.canvasOffsetX == 0 && $0.canvasOffsetY == 0
                && $0.counts.keys.allSatisfy { $0.hasPrefix("windowTouch") } && $0.activeWindowTouches == 0
        }
        try reset.requireClear()
        return reset
    }
}

extension PlaygroundAgentExamplesSession {
    /// Taps the examples page's Reset button and waits for the accessibility tree to stop changing:
    /// Reset ends editing, and the keyboard leaves the tree over its dismissal animation.
    @discardableResult
    func resetExamples() async throws -> PlaygroundAgentExamplesDocument {
        try await tap("agent-examples.reset")
        _ = try await document.waitFor("examples back at launch values and input released") {
            $0.text.isEmpty && !$0.focused && $0.taps == 0 && $0.textChanges == 0 && $0.status == "a"
                && !$0.longVisible && $0.longLength == 0 && $0.outerOffset == 0 && $0.listOffset == 0
                && $0.activeWindowTouches == 0
        }
        try await app.waitForSettledHierarchy("agent examples after Reset")
        let reset = try document.read()
        try #require(reset.text.isEmpty && !reset.focused && reset.activeWindowTouches == 0 && reset.windowTraceDropped == 0)
        return reset
    }
}
