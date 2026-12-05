import Foundation
import Testing

// Each suite runs its checks in one Playground launch on one focused field. A check's starting
// text is what the check before it left (or a plain seed), so expected values follow the chain.

@Suite("Playground Agent Key E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentKeyTests {
    @Test("Backspace effects, current focus and refusal compatibility")
    func key() async throws {
        let chain = try await AgentKeyboardChain.open(.key)
        try await chain.seed("AB")
        try await chain.sharedRefusals(durationMessage: "Agent key requires --snapshot-id and --ref")
        try await chain.agentEffect("normal: agent Backspace deletes one character", expected: "A", callbacks: 1)
        try await chain.agentEffect("freshReference: a ref taken after an agent Backspace deletes again",
            expected: "", callbacks: 1)
        try await chain.seed("AB")
        try await chain.rawEffect("rawCompatibility: plain key 42 keeps empty stdout and deletes",
            ["key", "42"], expected: "A", callbacks: 1)
        try await chain.selectedEffect("selectedCompatibility: selected key 42 validates one key-down",
            ["key", "42"], events: 2, validatedKeys: 1, expected: "", callbacks: 1)
        try await chain.seed("AB")
        try await chain.staleAfterRawEdit()
        try await chain.refusalsAfterDismissal(oldReference: true)
    }
}

@Suite("Playground Agent Shortcut E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentKeyComboTests {
    @Test("Shortcut effects, modifier release and guarded refusals")
    func shortcut() async throws {
        let chain = try await AgentKeyboardChain.open(.combo)
        try await chain.sharedRefusals(durationMessage: "Unknown option")
        for (name, modifiers, key) in [("duplicateModifiers", "225,225", "4"), ("targetIsModifier", "225", "225")] {
            try await chain.refuse("\(name): key-combo --modifiers \(modifiers) --key \(key) refuses",
                message: "1...8 unique modifiers") { arguments in
                let context = Array(arguments.drop { $0 != "--agent" })
                arguments = ["key-combo", "--modifiers", modifiers, "--key", key] + context
            }
        }
        try await chain.agentEffect("normal: agent Shift+a types A", expected: "A", callbacks: 1)
        try await chain.rawEffect("lowercaseAfterModifier: the agent shortcut released Shift, plain key 5 types b",
            ["key", "5"], expected: "Ab", callbacks: 1)
        try await agentCheck("freshReference: dismiss and refocus the field") {
            try await chain.session.dismissKeyboard()
            try await chain.session.focusField()
        }
        try await chain.agentEffect("freshReference: a ref taken after refocusing types A", expected: "AbA", callbacks: 1)
        try await chain.rawEffect("rawShift: plain key-combo 225+6 types C",
            ["key-combo", "--modifiers", "225", "--key", "6"], expected: "AbAC", callbacks: 1)
        try await chain.rawEffect("rawLowercase: the plain shortcut released Shift, plain key 7 types d",
            ["key", "7"], expected: "AbACd", callbacks: 1)
        try await chain.selectedEffect("selectedCompatibility: selected key-combo 225+8 validates two key-downs",
            ["key-combo", "--modifiers", "225", "--key", "8"], events: 4, validatedKeys: 2, expected: "AbACdE", callbacks: 1)
        try await chain.staleAfterRawEdit()
        try await chain.refusalsAfterDismissal(oldReference: true)
    }
}

@Suite("Playground Agent Key Sequence E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentKeySequenceTests {
    @Test("Ordered key effects and current focused references")
    func sequence() async throws {
        let chain = try await AgentKeyboardChain.open(.sequence)
        try await chain.seed("ABC")
        try await chain.refuse("wrongPID: another process refuses contextChanged", code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(chain.session.pid + 1)
        }
        try await chain.agentEffect("normal: agent 42,42 deletes two characters in order", expected: "A", callbacks: 2)
        try await chain.rawEffect("rawSequence: plain key-sequence 5,6 types bc in order",
            ["key-sequence", "--keycodes", "5,6"], expected: "Abc", callbacks: 2)
        try await chain.selectedEffect("selectedCompatibility: selected key-sequence 42,42 validates two key-downs",
            ["key-sequence", "--keycodes", "42,42"], events: 4, validatedKeys: 2, expected: "A", callbacks: 2)
        try await chain.staleAfterRawEdit()
        try await chain.refusalsAfterDismissal(oldReference: false)
    }
}

private enum PlaygroundAgentKeyboardAction: String {
    case key, combo, sequence
    var command: [String] {
        switch self {
        case .key: ["key", "42"]
        case .combo: ["key-combo", "--modifiers", "225", "--key", "4"]
        case .sequence: ["key-sequence", "--keycodes", "42,42"]
        }
    }
    var kind: String { self == .key ? "keyPress" : self == .combo ? "keyCombo" : "keySequence" }
    var events: Int { self == .key ? 2 : 4 }
}

private struct AgentKeyboardChain {
    let session: PlaygroundAgentFeatureSession
    let action: PlaygroundAgentKeyboardAction

    static func open(_ action: PlaygroundAgentKeyboardAction) async throws -> Self {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "keyboard-" + action.rawValue)
        try await session.focusField()
        return Self(session: session, action: action)
    }

    private func agentArguments(_ capture: AgentPlaygroundTimedCapture) throws -> [String] {
        action.command + (try session.contextArguments(capture, identifier: "feature.text"))
    }

    /// Plain typing that gives the next check its starting text; it is set-up, not a check.
    func seed(_ text: String) async throws {
        let current = try session.document.read().text
        _ = try await session.rawCommand(["type", text])
        _ = try await session.document.waitFor("exact keyboard seed") { $0.text == current + text }
    }

    /// The refusals every keyboard action shares. None sends input, so they use one focused field.
    func sharedRefusals(durationMessage: String) async throws {
        try await refuse("wrongPID: another process refuses contextChanged", code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
        }
        try await refuse("duration: an agent ref with --duration refuses", message: durationMessage) { $0 += ["--duration", "0.2"] }
        try await refuse("focusOverride: an agent ref with --focus-id refuses", message: "requires --snapshot-id and --ref") {
            $0 += ["--focus-id", "feature.text"]
        }
        for selected in [false, true] {
            try await refuse((selected ? "selectedBatch" : "legacyBatch") + ": an agent step in a batch refuses",
                message: "Agent mode requires standalone commands") { arguments in
                arguments = ["batch", "--step", arguments.joined(separator: " ")] + (selected ? session.selectedFlags : [])
            }
        }
    }

    /// A command refused before input leaves the app's input state unchanged.
    func refuse(_ name: String, code: String? = nil, message: String? = nil,
                _ change: (inout [String]) throws -> Void) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            var arguments = try agentArguments(capture)
            try change(&arguments)
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: code, message: message)
            try capture.requireUnexpired("after keyboard refusal")
        }
    }

    func agentEffect(_ name: String, expected: String, callbacks: Int) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            let arguments = try agentArguments(capture)
            let before = try session.document.read()
            let result = try await session.command(arguments)
            try #require(result.exitCode == 0)
            try session.requireHIDSuccess(result, kind: action.kind, events: action.events)
            try await requireFieldEffect(result, before: before, expected: expected, callbacks: callbacks, agent: true)
            try capture.requireUnexpired("after keyboard action")
        }
    }

    /// A plain command keeps its empty stdout (checked by `rawCommand`) and still edits the field.
    func rawEffect(_ name: String, _ arguments: [String], expected: String, callbacks: Int) async throws {
        try await agentCheck(name) {
            let before = try session.document.read()
            let result = try await session.rawCommand(arguments)
            try #require(result.exitCode == 0)
            try await requireFieldEffect(result, before: before, expected: expected, callbacks: callbacks, agent: false)
        }
    }

    func selectedEffect(_ name: String, _ command: [String], events: Int, validatedKeys: Int,
                        expected: String, callbacks: Int) async throws {
        try await agentCheck(name) {
            let before = try session.document.read()
            let result = try await session.command(command + session.selectedFlags
                + ["--expected-pid", String(session.pid), "--focus-id", "feature.text"])
            try #require(result.exitCode == 0)
            try session.requireSelectedSuccess(result, events: events, validatedKeys: validatedKeys)
            try await requireFieldEffect(result, before: before, expected: expected, callbacks: callbacks, agent: false)
        }
    }

    /// Only the field changed: its exact text and callback count, focus kept, no touch contact.
    private func requireFieldEffect(_ result: CommandOutput, before: PlaygroundControlsDocument,
                                    expected: String, callbacks: Int, agent: Bool) async throws {
        let after = try await session.document.waitFor("exact public keyboard effect") { $0.text == expected }
        try #require(after.count("textChanged") == before.count("textChanged") + callbacks)
        try #require(after.textFocused && after.activeWindowTouches == 0)
        try #require(after.inputState.windowTouchTrace == before.inputState.windowTouchTrace)
        try #require(after.slider == before.slider && after.switchOn == before.switchOn
            && after.count("tap") == before.count("tap"))
        if action == .sequence {
            if agent {
                try session.requireReturnedValueIfPresent(result, identifier: "feature.text", expected: expected, action: "typeText")
            }
            try await session.requireNativeFieldValue(expected)
        }
    }

    /// A plain edit and a newer capture supersede the old snapshot.
    func staleAfterRawEdit() async throws {
        try await agentCheck("stale: a raw edit and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = try agentArguments(capture)
            let current = try session.document.read().text
            _ = try await session.rawCommand(["key", "4"])
            _ = try await session.document.waitFor("real edit before stale-reference refusal") { $0.text == current + "a" }
            _ = try await session.capture()
            let before = try session.document.read()
            let result = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(result, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after stale keyboard refusal")
        }
    }

    /// Dismissing the keyboard supersedes the focused snapshot, and a current ref to the
    /// unfocused field is refused. This ends the chain: the field is no longer focused.
    func refusalsAfterDismissal(oldReference: Bool) async throws {
        let focused = try await session.capture()
        try await session.dismissKeyboard()
        if oldReference {
            try await agentCheck("oldReferenceAfterFocusLoss: dismissal makes the focused snapshot refuse snapshotMissing") {
                let arguments = try agentArguments(focused)
                let before = try session.document.read()
                let result = try await session.command(arguments, allowFailure: true)
                try session.requireRefusal(result, before: before, code: "snapshotMissing")
                try focused.requireUnexpired("after focus-loss refusal")
            }
        }
        try await refuse("currentUnfocused: a current ref to the unfocused field refuses unsupportedReference",
            code: "unsupportedReference") { _ in }
    }
}
