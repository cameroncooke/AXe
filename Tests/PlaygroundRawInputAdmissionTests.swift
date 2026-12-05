import Foundation
import Testing

/// Plain (raw) input against plain input in one launch of the Controls page: while one command owns
/// input, every other plain action is refused before input and never replays later.
@Suite("Ordinary raw input refuses concurrent commands", .serialized,
       .enabled(if: isE2EEnabled && !isDuoPlaygroundE2EEnabled))
struct PlaygroundRawInputAdmissionTests {
    enum HeldOwner: String, CaseIterable { case key, touch }
    enum CompetingAction: String, CaseIterable { case tap, touch, key }

    private static let knownBusy = "Error: Another AXe command is using the simulator. Try again when it finishes."

    @Test("A held raw input refuses every other raw action without a late replay")
    func heldInputRefusesOtherInput() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "raw-admission")
        for owner in HeldOwner.allCases {
            for action in CompetingAction.allCases {
                try await controlsCheck("a held \(owner.rawValue) refuses a raw \(action.rawValue)") {
                    try await concurrentInput(session, owner: owner, action: action)
                }
                try await session.resetForNextCheck()
            }
        }
        try await controlsCheck("a held raw touch refuses a key, then UP permits one Backspace") {
            try await retainedTouchBlocksKeyboardUntilRelease(session)
        }
    }

    /// Focuses the field and enters `seed`, then brings the Tap counter back into view: on a phone the
    /// keyboard scrolls the page so that the counter sits under the toolbar, where a touch at its centre
    /// lands on the toolbar instead. The field keeps focus and the keyboard stays up.
    private func seededField(_ session: PlaygroundAgentFeatureSession, seed: String) async throws -> PlaygroundControlsDocument {
        try await session.focusField()
        _ = try await session.rawCommand(["type", seed])
        _ = try await session.document.waitFor("exact focused input seed") {
            $0.text == seed && $0.textFocused && $0.activeWindowTouches == 0
        }
        try await session.show("feature.showPad")
        let shown = try await session.document.waitFor("focused seed with the Tap counter in view") {
            $0.text == seed && $0.textFocused && $0.activeWindowTouches == 0
        }
        let button = try #require(shown.geometry["feature.tap"])
        let scroll = try #require(shown.geometry["feature.mainScroll"])
        try #require(button.y >= scroll.y && button.y + button.height <= scroll.y + scroll.height,
            "The Tap counter is not inside the visible page after Show pad.")
        return shown
    }

    private func buttonCoordinates(_ session: PlaygroundAgentFeatureSession) async throws -> (point: (x: Double, y: Double), arguments: [String]) {
        // Read the real control position before the held command. No AX reads run during input.
        let state = try await session.core.state()
        let frame = try session.core.frame(of: session.core.element("feature.tap", in: state))
        try #require(frame.width > 0 && frame.height > 0)
        let point = (x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        return (point, ["-x", String(point.x), "-y", String(point.y)])
    }

    private func concurrentInput(_ session: PlaygroundAgentFeatureSession, owner: HeldOwner, action: CompetingAction) async throws {
        // A 4-second Backspace hold deleted 37 characters on the iPhone (iOS key repeat); 128 leaves
        // over three times that, so the field is never emptied, and types in half the time 256 took.
        let seed = owner == .key ? String(repeating: "A", count: 128) : "AAAAAA"
        let initial = try await seededField(session, seed: seed)
        let coordinates = try await buttonCoordinates(session).arguments
        let heldArguments: [String]
        switch owner {
        case .key: heldArguments = ["key", "42", "--duration", "4"]
        case .touch: heldArguments = ["touch", "--down", "--up", "--delay", "4"] + coordinates
        }
        let name = "held-" + owner.rawValue + "-" + action.rawValue
        let argv = heldArguments + ["--udid", session.agent.udid]
        try JSONEncoder().encode(argv).write(to: session.artifacts.appendingPathComponent(name + "-argv.json"))
        let held = try PlaygroundTestProcess(executable: TestHelpers.getAxePath(), arguments: argv,
            directory: session.artifacts, name: name)
        do {
            try held.start()
            _ = try await session.document.waitFor("real held input began") { observed in
                switch owner {
                case .key:
                    return observed.text != seed && observed.textFocused
                        && observed.activeWindowTouches == 0
                case .touch:
                    return observed.activeWindowTouches == 1
                        && observed.windowTouchTrace.count > initial.windowTouchTrace.count
                }
            }
            try #require(held.isRunning, "The owner finished before the concurrent command.")
            let rejected = try await session.command(arguments(action, coordinates: coordinates), allowFailure: true)
            let refusal = rejected.output.trimmingCharacters(in: .whitespacesAndNewlines)
            try #require(rejected.exitCode == 1 && refusal == Self.knownBusy,
                "Expected a known refusal before input, got: \(rejected.output)")
            try #require(held.isRunning, "Refusal arrived after the owner finished; admission was not proved.")
            try await held.wait(timeout: 15)
            let diagnostics = try held.diagnostics()
            let stdout = try held.output()
            try #require(held.exitCode == 0, "The original held input failed: \(diagnostics)")
            try #require(stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let released = try await session.document.waitFor("original held input released") {
                $0.activeWindowTouches == 0 && (owner == .key || $0.count("tap") == initial.count("tap") + 1)
            }
            switch owner {
            case .key:
                try #require(!released.text.isEmpty && released.text.count < seed.count
                    && released.text.allSatisfy { $0 == "A" })
                // Each ordinary one-character Backspace has one editingChanged callback.
                // An inserted character, even if later erased, adds two extra callbacks.
                try #require(released.count("textChanged") - initial.count("textChanged")
                    == seed.count - released.text.count,
                    "Text callbacks include input other than the original Backspace deletions.")
                try #require(released.count("tap") == initial.count("tap")
                    && released.inputState.windowTouchTrace == initial.inputState.windowTouchTrace)
            case .touch:
                try await session.requireButtonTap(after: initial)
                _ = try session.contacts(after: initial, in: released, count: 1, minimumHold: 3.5)
                try #require(released.text == seed)
            }
            try #require(released.textFocused && released.activeWindowTouches == 0)
            try #require(released.slider == initial.slider && released.switchOn == initial.switchOn)

            // Observe the end of the old command before sending any new input.
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let quiet = try session.document.read()
            try #require(quiet.inputState == released.inputState,
                "A refused command ran after the held input ended, or held input was not released.")
            switch action {
            case .tap:
                _ = try await session.command(arguments(action, coordinates: coordinates))
                try await session.requireButtonTap(after: quiet)
            case .touch:
                _ = try await session.rawCommand(arguments(action, coordinates: coordinates))
                try await session.requireButtonTap(after: quiet)
            case .key:
                _ = try await session.rawCommand(["key", "5"])
                let edited = try await session.document.waitFor("one fresh lowercase key after refusal") {
                    $0.text == quiet.text + "b" && $0.count("textChanged") == quiet.count("textChanged") + 1
                }
                try #require(edited.textFocused && edited.activeWindowTouches == 0)
                try #require(edited.count("tap") == quiet.count("tap")
                    && edited.inputState.windowTouchTrace == quiet.inputState.windowTouchTrace)
            }
            await held.finish()
        } catch {
            // Wait for this original complete command. Never repeat its DOWN, key or UP.
            await held.finish()
            throw error
        }
    }

    private func arguments(_ action: CompetingAction, coordinates: [String]) -> [String] {
        switch action {
        case .tap: return ["tap", "--tap-style", "physical"] + coordinates
        case .touch: return ["touch", "--down", "--up"] + coordinates
        case .key: return ["key", "5"]
        }
    }

    // MARK: - Retained touch against a key (formerly PlaygroundRawKeyboardBrokerTests)

    private func retainedTouchBlocksKeyboardUntilRelease(_ session: PlaygroundAgentFeatureSession) async throws {
        let initial = try await seededField(session, seed: "lockproof")
        let (point, coordinates) = try await buttonCoordinates(session)
        var downAttempted = false
        var upAttempted = false
        do {
            downAttempted = true
            _ = try await session.rawCommand(["touch", "--down"] + coordinates)
            let held = try await session.document.waitFor("one actual raw button touch") {
                $0.activeWindowTouches == 1 && $0.windowTouchTrace.count > initial.windowTouchTrace.count
            }
            let oldIDs = Set(initial.windowTouchTrace.map(\.contactID))
            let added = held.windowTouchTrace.filter { !oldIDs.contains($0.contactID) }
            try #require(added.count == 1 && added[0].phase == "windowTouchBegan"
                && added[0].hitView == "feature.tap")
            try #require(hypot(added[0].x - point.x, added[0].y - point.y) <= 2)
            try #require(held.text == "lockproof" && held.textFocused
                && held.count("tap") == initial.count("tap"))

            // A held raw touch must prevent keyboard input through the shared owner.
            // Require its exact busy receipt; a generic transport error cannot pass.
            let refused = try await session.command(["key", "42"], allowFailure: true)
            try #require(refused.exitCode == 1
                && refused.output.trimmingCharacters(in: .whitespacesAndNewlines) == Self.knownBusy,
                "Raw key did not return the shared-owner busy refusal: \(refused.output)")
            try #require(try session.document.read().inputState == held.inputState,
                "The refused key changed app input or its held contact.")

            upAttempted = true
            _ = try await session.rawCommand(["touch", "--up"] + coordinates)
            try await session.requireButtonTap(after: initial)
            let released = try session.document.read()
            let contacts = try session.contacts(after: initial, in: released, count: 1)
            let contact = try #require(contacts.first)
            try #require(contact.first?.contactID == added[0].contactID
                && contact.last?.contactID == added[0].contactID)
            try #require(released.text == "lockproof" && released.textFocused
                && released.activeWindowTouches == 0)

            // Send once, after the actual release. Do not retry an uncertain keyboard command.
            _ = try await session.rawCommand(["key", "42"])
            let edited = try await session.document.waitFor("one Backspace after raw UP") {
                $0.text == "lockproo" && $0.count("textChanged") == released.count("textChanged") + 1
            }
            try #require(edited.textFocused && edited.activeWindowTouches == 0)
            try #require(edited.inputState.windowTouchTrace == released.inputState.windowTouchTrace)
            try #require(edited.count("tap") == released.count("tap")
                && edited.slider == released.slider && edited.switchOn == released.switchOn)
        } catch {
            let primary = error
            if downAttempted {
                await cleanup(session, initial: initial, coordinates: coordinates,
                    point: point, upAttempted: upAttempted)
            }
            throw primary
        }
    }

    /// Cleanup cannot supply acceptance or repeat DOWN, key input or an attempted UP. A contact that
    /// landed somewhere other than the Tap counter is still this check's own: release it too, or it is
    /// held until the broker's idle limit and every later command is refused.
    private func cleanup(_ session: PlaygroundAgentFeatureSession, initial: PlaygroundControlsDocument,
                         coordinates: [String], point: (x: Double, y: Double), upAttempted: Bool) async {
        do {
            if !upAttempted {
                let current = try session.document.read()
                if current.activeWindowTouches != 0 {
                    let oldIDs = Set(initial.windowTouchTrace.map(\.contactID))
                    let added = current.windowTouchTrace.filter { !oldIDs.contains($0.contactID) }
                    try #require(current.activeWindowTouches == 1 && added.count == 1
                        && added[0].phase == "windowTouchBegan"
                        && hypot(added[0].x - point.x, added[0].y - point.y) <= 2,
                        "Cannot identify the test's possible contact; no cleanup input was sent.")
                    _ = try await session.rawCommand(["touch", "--up"] + coordinates)
                }
            }
            _ = try await session.document.waitFor("release after the one owned UP attempt") {
                $0.activeWindowTouches == 0
            }
        } catch {
            Issue.record("Owned touch cleanup did not prove release; no input was repeated: \(error)")
        }
    }
}
