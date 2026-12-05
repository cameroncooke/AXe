import Foundation
import Testing

let isDuoPlaygroundE2EEnabled = {
    let value = ProcessInfo.processInfo.environment["AXE_DUO_E2E"]?.lowercased() ?? ""
    return isE2EEnabled && ["1", "true", "yes"].contains(value)
}()

/// Run alone on the dedicated Duo simulator. Every input uses a fresh measured panel.
@Suite("Playground Duo E2E", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoTests {
    /// The poses and rotations themselves need no case of their own: every Duo case's set-up reaches them,
    /// and the Duo layout suite taps at all seven positions. One case checks both changes: the rotation
    /// first on the open panel, then the fold in a fresh process, so the hinge opens only once.
    @Test("A rotation, then a fold, reject the old agent reference and a fresh reference changes the app")
    func layoutChangesInvalidateAgentReference() async throws {
        try await verifyAgentReferenceInvalidation(fold: false)
        try await verifyAgentReferenceInvalidation(fold: true)
    }

    private func verifyAgentReferenceInvalidation(fold: Bool) async throws {
        let app = try DuoPlaygroundSession()
        let agent = try AgentPlaygroundSession()
        let original = try await app.catalogue()
        let open = try await app.setPose(.open, boot: original.bootIdentity)
        let pid = try await app.launch()
        let launched = try await app.catalogue(boot: original.bootIdentity)
        try #require(launched.activePanel.identity == open.activePanel.identity)
        _ = try await app.waitForButtonState("Initial", catalogue: launched, pid: pid)
        let old = try await agent.timedCapture(pid: pid)
        let oldButton = try old.capture.target(id: "slider-value-button")

        let after: DuoCatalogue
        if fold {
            after = try await app.setPose(.closed, boot: original.bootIdentity)
            try #require(after.activePanel.identity != open.activePanel.identity, "The fold did not change the active panel.")
        } else {
            let before = try await app.catalogue(boot: original.bootIdentity)
            after = try await app.rotateRight(catalogue: before)
            try #require(after.activePanel.identity == open.activePanel.identity)
        }
        _ = try await app.waitForButtonState("Initial", catalogue: after, pid: pid)
        try await agent.requireRefusal(oldButton.ref, capture: old, pid: pid)
        _ = try await app.waitForButtonState("Initial", catalogue: after, pid: pid)

        let fresh = try await agent.timedCapture(pid: pid)
        try #require(fresh.capture.snapshotID != old.capture.snapshotID)
        try #require(fresh.capture.applicationPID == pid)
        let button = try fresh.capture.target(id: "slider-value-button")
        try old.requireUnexpired("before fresh reference input after Duo transition")
        try fresh.requireUnexpired("before fresh reference input after Duo transition")
        let result = try await agent.tap(button.ref, snapshot: fresh.capture.snapshotID, pid: pid)
        let action = try #require(result.data.action)
        #expect(action.kind == "tap")
        #expect(action.outcome == "enqueuedAndDrained")
        #expect(action.enqueuedEventCount > 0)
        #expect(action.cleanup != "uncertain")
        #expect(!action.replayed)
        _ = try await app.waitForButtonState("Tapped", catalogue: after, pid: pid)
        try old.requireUnexpired("after app recovery from Duo transition")
        try fresh.requireUnexpired("after app recovery from Duo transition")
        app.report(fold ? "agent reference recovered after fold" : "agent reference recovered after rotation", catalogue: after)
    }
}
