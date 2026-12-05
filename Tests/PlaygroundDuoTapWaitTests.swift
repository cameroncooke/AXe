import Foundation
import Testing

/// The waits a Duo layout change interrupts: fold, open and rotate, standalone and as the first
/// step of a batch, and a hinge move that keeps the same screen. The other kinds need no Duo and
/// run once on the reference iPhone in PlaygroundTapWaitTests.
@Suite("Playground Duo Tap Wait", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoTapWaitTests {
    @Test("Selected waits observe real delayed controls and never send late input", arguments: PlaygroundTapWaitCase.duoCases)
    func waitForTarget(test: PlaygroundTapWaitCase) async throws {
        let app = try await prepareDuoControls(test.kind == .open ? .outer0 : .inner90)
        try await verifyTapWait(app, test: test)
    }
}

func changeSamePanelHinge(_ app: PlaygroundControlsSession) async throws {
    let executable = try #require(ProcessInfo.processInfo.environment["AXE_DUO_STATE_CHANGE_PATH"])
    let panel = app.catalogue.activePanel.identity
    let operation = try PlaygroundTestProcess(executable: executable, arguments: ["fold", app.catalogue.bootIdentity,
        String(panel.displayID), panel.uniqueID.uuidString, "90", app.artifacts.appendingPathComponent("hinge90-marker.json").path,
        app.app.udid],
        directory: app.artifacts, name: "same-panel-hinge")
    do {
        try operation.start()
        try await operation.wait(timeout: 20)
        try #require(operation.exitCode == 0)
        let response = try JSONDecoder().decode(PlaygroundWaitHingeChange.self, from: Data(try operation.output().utf8))
        try #require(response.mode == "fold" && response.hinge.requestedDegrees == 90 && response.hinge.outcome == "observedMechanicalTarget")
        try #require(response.hinge.matchingSamples.count == 2 && response.hinge.matchingSamples.allSatisfy { abs($0.mechanicalDegrees - 90) <= 0.5 })
        let current = try await DuoPlaygroundSession().catalogue(boot: app.catalogue.bootIdentity)
        try #require(current.activePanel.identity == panel)
    } catch { await operation.finish(); throw error }
    await operation.finish()
}
private struct PlaygroundWaitHingeChange: Decodable {
    let mode: String; let hinge: Hinge
    struct Hinge: Decodable { let outcome: String; let requestedDegrees: Double; let matchingSamples: [DuoCLIResponse.HingeSample] }
}
