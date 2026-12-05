import Foundation
import Testing

/// Native activation through AXPress, every check in one launch on the reference iPhone. AXPress sends
/// no HID input and its target and outcome do not depend on the screen, so the Duo's inner and tabletop
/// copies of the switch check added nothing; selected acquisition on the inner screen stays proved by
/// the Duo suites that tap by ID there.
@Suite("Playground Semantic Switch E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundSemanticSwitchTests {
    @Test("Semantic press changes the real switch and runs a merged row's action, which an agent tap misses")
    func semanticPress() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "semantic-press")
        try await controlsCheck("semantic switch activation reports and causes a real state change") {
            try await verifySemanticSwitch(session)
        }
        try await controlsCheck("an agent tap misses a row exposed as one Button; an agent press runs its action and returns the screen") {
            try await session.show("feature.showText")
            let before = try session.document.read()
            // The tap is a real touch at the row's centre, which is empty space beside the trailing button.
            let tapped = try await session.command(["tap"] + (try session.contextArguments(try await session.capture(), identifier: "feature.mergedRow")))
            try #require(tapped.exitCode == 0)
            try await Task.sleep(nanoseconds: 700_000_000)
            try #require(try session.document.read().count("mergedRowAction") == before.count("mergedRowAction"))
            let pressed = try await session.command(["tap", "--semantic-press"]
                + (try session.contextArguments(try await session.capture(), identifier: "feature.mergedRow")))
            try #require(pressed.exitCode == 0)
            let reply = try session.decodeAgent(pressed.output)
            try #require(!reply.didError && reply.data.capture != nil)
            try #require(pressed.output.contains("\"kind\":\"press\"") && pressed.output.contains("\"outcome\":\"buttonPressAccepted\""))
            _ = try await session.document.waitFor("one merged row action") {
                $0.count("mergedRowAction") == before.count("mergedRowAction") + 1
            }
        }
        try await controlsCheck("selected semantic press runs the action of a row exposed as one Button") {
            try await session.show("feature.showText")
            let before = try session.document.read()
            let result = try await session.command(["tap", "--semantic-press", "--id", "feature.mergedRow",
                "--expected-pid", String(session.pid)] + session.selectedFlags)
            try #require(result.exitCode == 0)
            let value = try SemanticSwitchReceipt.decode(result.output)
            try #require(value.outcome == "buttonPressAccepted" && value.ax.press.targetRole == "Button")
            _ = try await session.document.waitFor("one merged row action") {
                $0.count("mergedRowAction") == before.count("mergedRowAction") + 1
            }
        }
    }
}

private func verifySemanticSwitch(_ session: PlaygroundAgentFeatureSession) async throws {
    try await session.show("feature.showText")
    let before = try session.document.read()
    try #require(!before.switchOn)
    let result = try await session.command(["tap", "--semantic-press", "--id", "feature.switch",
        "--expected-pid", String(session.pid)] + session.selectedFlags)
    try #require(result.exitCode == 0)
    let value = try SemanticSwitchReceipt.decode(result.output)
    try #require(value.outcome == "switchValueChangedObserved" && value.enqueuedEventCount == 0 && value.cleanup == "notNeeded")
    try #require(value.ax.kind == "semanticPress" && value.ax.expectedPID == session.pid)
    let press = value.ax.press
    try #require(press.outcome == "switchValueChangedObserved" && press.delivery == "nativeReplyAccepted"
        && press.targetRole == "CheckBox" && press.stateBefore == false && press.stateAfter == true && press.sendCount == 1 && press.callbackCount == 1)
    try #require(press.reply.nativeResponsePresent && press.reply.error == "0" && press.reply.value)
    let after = try await session.document.waitFor("actual switch value and one callback") {
        $0.switchOn && $0.count("switchChanged") == before.count("switchChanged") + 1 && $0.activeWindowTouches == 0
    }
    try #require(after.text == before.text && after.slider == before.slider && after.count("tap") == before.count("tap"))
    // Native AXPress can generate a guest contact. Zero AXe HID events is not a claim of zero guest touches.
    let oldIDs = Set(before.windowTouchTrace.map(\.contactID))
    let added = after.windowTouchTrace.filter { !oldIDs.contains($0.contactID) }
    for rows in Dictionary(grouping: added, by: \.contactID).values {
        try #require(rows.first?.phase == "windowTouchBegan" && rows.last?.phase == "windowTouchEnded")
    }
}

private struct SemanticSwitchReceipt: Decodable {
    struct AX: Decodable {
        struct Press: Decodable {
            struct Reply: Decodable { let nativeResponsePresent: Bool; let error: String; let value: Bool }
            let outcome: String
            let delivery: String
            let targetRole: String?
            let stateBefore: Bool?
            let stateAfter: Bool?
            let sendCount: Int
            let callbackCount: Int
            let reply: Reply
        }
        let kind: String
        let expectedPID: Int32
        let press: Press
    }
    let outcome: String
    let enqueuedEventCount: Int
    let cleanup: String
    let ax: AX
    static func decode(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) { return value }
        }
        throw TestError.invalidJSON("No semantic switch receipt: \(output)")
    }
}
