import Foundation
import FBSimulatorControl
import Testing
@testable import AXe

@Suite("Agent replacement capture while an app takes the screen over")
struct AgentAppHandOverTests {
    @Test("SpringBoard's tree with only an app's full-screen card is an app that has not answered yet")
    func cardOnlyTreeAwaitsTheApp() throws {
        #expect(AgentAppHandOver.isAwaitingApp(try springBoard()))
        // Recorded on iPhone 17, iOS 27.3: the card's frame can differ from the screen by a rounding step.
        #expect(AgentAppHandOver.isAwaitingApp(try springBoard(card: frame(y: 0.33, width: 402, height: 873.67))))
        // Recorded with Reminders opened from Settings: the status bar's breadcrumb is inside the card.
        let breadcrumb = AXNodeFixture(type: "Button", identifier: "breadcrumb", label: "Return to Settings",
            frame: frame(x: 12, y: 33, width: 57, height: 13), pid: 92529)
        #expect(AgentAppHandOver.isAwaitingApp(try springBoard(inCard: [breadcrumb])))
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard(extra: [breadcrumb])))
    }

    @Test("SpringBoard in use is not a hand-over", arguments: [
        // A system alert over the app: the card is still there, with a sheet and its buttons.
        [group("alert", children: [AXNodeFixture(type: "Sheet", identifier: "kTCCServiceAddressBook-staged-alert",
            frame: frame(x: 60, y: 300, width: 280, height: 200), pid: 92529, children: [
                AXNodeFixture(type: "Button", label: "Don’t Allow", frame: frame(x: 60, y: 450, width: 140, height: 44), pid: 92529)])])],
        // Control Centre's sliders, or anything else that can be pressed.
        [AXNodeFixture(type: "Slider", label: "Brightness", frame: frame(x: 20, y: 200, width: 60, height: 160), pid: 92529)],
        [AXNodeFixture(type: "TextField", label: "Search", frame: frame(x: 20, y: 60, width: 360, height: 44), pid: 92529)],
        [AXNodeFixture(type: nil, label: "Unknown", frame: frame(x: 20, y: 60, width: 10, height: 10), pid: 92529)],
    ])
    func springBoardInUse(_ extra: [AXNodeFixture]) throws {
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard(extra: extra)))
    }

    @Test("The App Switcher, the Home screen and an app's own tree are not a hand-over")
    func otherScreens() throws {
        // The switcher shows cards smaller than the screen, and usually more than one.
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard(card: frame(x: 60, y: 150, width: 282, height: 612))))
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard(extra: [card(frame(width: 402, height: 874), bundle: "com.example.other")])))
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard(card: nil)))
        let home = AXNodeFixture(type: "Application", label: " ", frame: frame(width: 402, height: 874), pid: 92529, children: [
            AXNodeFixture(type: "Button", identifier: "Settings", label: "Settings", frame: frame(x: 30, y: 90, width: 64, height: 64), pid: 92529)])
        #expect(!AgentAppHandOver.isAwaitingApp(try AXNodeFixture.decode([home])))
        let app = AXNodeFixture(type: "Application", label: "Example", frame: frame(width: 402, height: 874), pid: 77, children: [
            AXNodeFixture(type: "StaticText", label: "Loading", frame: frame(x: 150, y: 400, width: 100, height: 20), pid: 77)])
        #expect(!AgentAppHandOver.isAwaitingApp(try AXNodeFixture.decode([app])))
        #expect(!AgentAppHandOver.isAwaitingApp([]))
        // No frame for the application, or two roots: nothing to compare the card with.
        var noFrame = try #require(try springBoardFixture().first); noFrame.frame = nil
        #expect(!AgentAppHandOver.isAwaitingApp(try AXNodeFixture.decode([noFrame])))
        #expect(!AgentAppHandOver.isAwaitingApp(try springBoard() + springBoard()))
    }

    @Test("Only a read refused because another application is in front counts as a changed front application")
    func frontApplicationChanged() throws {
        let udid = "U"
        #expect(AgentAppHandOver.frontApplicationChanged(try failure(outcome: "processChanged", expected: 1234, observed: 77), udid: udid))
        #expect(!AgentAppHandOver.frontApplicationChanged(try failure(outcome: "processChanged", expected: 1234, observed: 1234), udid: udid))
        #expect(!AgentAppHandOver.frontApplicationChanged(try failure(outcome: "processChanged", expected: 1234, observed: 0), udid: udid))
        #expect(!AgentAppHandOver.frontApplicationChanged(try failure(outcome: "notReady", expected: 1234, observed: 77), udid: udid))
        #expect(!AgentAppHandOver.frontApplicationChanged(try failure(outcome: "processChanged", expected: 1234, observed: 77, quarantined: true), udid: udid))
        #expect(!AgentAppHandOver.frontApplicationChanged(AgentModeFailure("processEvidenceMissing", "x"), udid: udid))
    }

    @Test("An asserted PID or a split view keeps the capture with the application that was acted on")
    func pinnedCases() {
        #expect(AgentAppHandOver.follows(assertedPID: nil, splitView: false))
        #expect(!AgentAppHandOver.follows(assertedPID: 1234, splitView: false))
        #expect(!AgentAppHandOver.follows(assertedPID: nil, splitView: true))
    }

    private func failure(outcome: String, expected: Int32, observed: Int32, quarantined: Bool = false) throws -> AgentModeNativeFailure {
        var ax = SelectedAXResult(kind: .describe, expectedPID: expected)
        ax.acquisition = try JSONDecoder().decode(SelectedAXAcquisition.self, from: Data("""
        {"outcome":"\(outcome)","attempts":[{"index":1,"startUptime":0,"endUptime":1,"rootPID":\(observed),"outcome":"\(outcome)"}],"phases":[]}
        """.utf8))
        var response = SelectedHIDResponse(version: SelectedHIDRequest.version, requestID: UUID(), brokerID: UUID(),
            outcome: "failedBeforeInput", token: nil, enqueuedEventCount: 0, cleanup: "notNeeded",
            error: "Selected AX acquisition ended with \(outcome)", context: nil, ax: ax)
        if quarantined {
            response.quarantine = SelectedHIDQuarantine(recordPath: nil, persisted: true, error: nil)
        }
        return AgentModeNativeFailure(response: response)
    }
}

private func frame(x: Double = 0, y: Double = 0, width: Double, height: Double) -> AXNodeFixture.Frame {
    .init(x: x, y: y, width: width, height: height)
}

private func group(_ identifier: String, frame: AXNodeFixture.Frame = frame(width: 402, height: 874),
                   children: [AXNodeFixture] = []) -> AXNodeFixture {
    AXNodeFixture(type: "Group", identifier: identifier, frame: frame, pid: 92529, children: children)
}

private func card(_ frame: AXNodeFixture.Frame, bundle: String = "com.example.app",
                  children: [AXNodeFixture] = []) -> AXNodeFixture {
    AXNodeFixture(type: "Group", identifier: "card:\(bundle):sceneID:\(bundle)-default", label: "Example",
        frame: frame, pid: 92529, children: children)
}

/// The shape SpringBoard reported for 0.5 to 1 s after a system alert's button or an app icon was
/// tapped (iPhone 17, iOS 27.3): the switcher window, its content view, one card and passive leaves.
private func springBoardFixture(card cardFrame: AXNodeFixture.Frame? = frame(width: 402, height: 874),
                                inCard: [AXNodeFixture] = [], extra: [AXNodeFixture] = []) throws -> [AXNodeFixture] {
    let content = group("AppSwitcherContentView", children: cardFrame.map { [card($0, children: inCard)] } ?? [])
    return [AXNodeFixture(type: "Application", label: " ", frame: frame(width: 402, height: 874), pid: 92529, children: [
        group("SBSwitcherWindow:Main", children: [content,
            AXNodeFixture(type: "ScrollArea", frame: frame(width: 402, height: 874), pid: 92529),
            AXNodeFixture(type: "StaticText", label: "9:41", frame: frame(x: 30, y: 20, width: 40, height: 16), pid: 92529),
            AXNodeFixture(type: "Image", frame: frame(x: 340, y: 20, width: 24, height: 12), pid: 92529),
            AXNodeFixture(type: "GenericElement", frame: frame(x: 130, y: 860, width: 140, height: 5), pid: 92529)]),
    ] + extra)]
}

private func springBoard(card cardFrame: AXNodeFixture.Frame? = frame(width: 402, height: 874),
                         inCard: [AXNodeFixture] = [], extra: [AXNodeFixture] = []) throws -> [FBSimulatorAXNode] {
    try AXNodeFixture.decode(try springBoardFixture(card: cardFrame, inCard: inCard, extra: extra))
}
