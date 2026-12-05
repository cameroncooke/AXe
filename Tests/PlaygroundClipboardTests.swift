import CryptoKit
import Darwin
import Foundation
import Testing

enum PlaygroundClipboardVariant: String, Sendable {
    case empty, invalidUTF8, oversized, invalidUDID, unsupportedAgent, stagedOnly, unicodePaste, interrupt, terminate
}

@Suite("Playground Clipboard E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundClipboardTests {
    /// One launch. The refused and cancelled copies leave the clipboard and the app alone; the one
    /// accepted copy is then pasted by a separate native Paste.
    @Test("Clipboard copy validates bytes and only a separate native Paste inserts them")
    func copy() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "clipboard")
        for variant in [PlaygroundClipboardVariant.empty, .invalidUTF8, .oversized, .invalidUDID, .unsupportedAgent,
                        .interrupt, .terminate] {
            try await agentCheck(variant.rawValue) { try await verify(variant, session) }
        }
        try await agentCheck("stagedOnly: an accepted copy reports its bytes and digest and sends no input") {
            try await verify(.stagedOnly, session)
        }
        try await agentCheck("unicodePaste: a native Paste inserts exactly the copied bytes") {
            try await paste(session)
        }
    }

    private static let unicode = "AXe 日本語 😀 e\u{0301}"

    private func verify(_ variant: PlaygroundClipboardVariant, _ session: PlaygroundAgentFeatureSession) async throws {
        let cli = try TestHelpers.getAxePath()
        let payload: Data
        switch variant {
        case .empty: payload = Data()
        case .invalidUTF8: payload = Data([0xff, 0xfe])
        case .oversized: payload = Data(repeating: 65, count: 65_537)
        default: payload = Data(Self.unicode.utf8)
        }
        var args = ["--output", "json", "clipboard", "copy", "--stdin", "--udid", variant == .invalidUDID ? "not-a-uuid" : session.agent.udid]
        if variant == .unsupportedAgent { args += ["--agent"] }
        let cancelled = variant == .interrupt || variant == .terminate
        let input = try PlaygroundStdinProcess(executable: cli, arguments: args, data: cancelled ? nil : payload,
            directory: session.artifacts, name: "clipboard-" + variant.rawValue)
        let before = try session.document.read()
        do {
            try input.start()
            if cancelled {
                try await Task.sleep(nanoseconds: 300_000_000)
                try #require(input.isRunning && !input.inputClosed)
                try input.signal(variant == .interrupt ? SIGINT : SIGTERM)
            }
            let result = try await input.wait(timeout: cancelled ? 5 : 40)
            if cancelled {
                try #require(result.exitCode != 0 && !input.inputClosed)
                let output = try input.stdoutBytes()
                // One coded JSON failure and no copy result.
                try OutputSchemas.validate(output: String(decoding: output, as: UTF8.self))
                try #require(!String(decoding: output, as: UTF8.self).contains("\"result\""))
                let after = try session.document.read()
                try #require(after.inputState == before.inputState)
            } else if [.empty, .invalidUTF8, .oversized, .invalidUDID, .unsupportedAgent].contains(variant) {
                try #require(result.exitCode != 0)
                let expected = variant == .oversized ? "exceeds 64 KiB" : variant == .invalidUDID ? "valid simulator UUID"
                    : variant == .unsupportedAgent ? "Unknown option" : "valid UTF-8 bytes"
                try #require(result.output.contains(expected))
                let after = try session.document.read()
                try #require(after.inputState == before.inputState)
            } else {
                try #require(result.exitCode == 0)
                let stdout = try input.stdoutBytes()
                try OutputSchemas.validate(output: String(decoding: stdout, as: UTF8.self))
                let envelope = try JSONDecoder().decode(ClipboardAcceptanceEnvelope.self, from: stdout)
                let receipt = envelope.data.result
                try #require(envelope.command == "clipboard copy" && !envelope.didError)
                try #require(UUID(uuidString: receipt.udid) == UUID(uuidString: session.agent.udid))
                try #require(receipt.bytes == payload.count && receipt.sha256 == Self.digest(payload))
                let staged = try session.document.read()
                try #require(staged.inputState == before.inputState)
            }
            await input.finish()
        } catch { await input.finish(); throw error }
    }

    /// Pastes what the accepted copy staged: agent key 101 opens the edit menu, and its Paste
    /// inserts the exact bytes with one text change.
    private func paste(_ session: PlaygroundAgentFeatureSession) async throws {
        let payload = Data(Self.unicode.utf8)
        try await session.focusField()
        let capture = try await session.capture()
        let menu = try await session.command(["key", "101"] + (try session.contextArguments(capture, identifier: "feature.text")))
        try session.requireHIDSuccess(menu, kind: "keyPress", events: 2)
        _ = try await session.core.waitFor("native Paste control") { state in
            session.core.elements(in: state).contains { $0.type == "Button" && $0.label == "Paste" }
        }
        let beforePaste = try session.document.read()
        let pasted = try await session.command(["tap", "--agent", "--expected-pid", String(session.pid),
            "--label", "Paste", "--element-type", "Button"])
        try session.requireHIDSuccess(pasted, kind: "tap", events: 2)
        let after = try await session.document.waitFor("exact Unicode after a native Paste") {
            Array($0.text.utf8) == Array(payload) && $0.activeWindowTouches == 0
        }
        try #require(after.count("textChanged") == beforePaste.count("textChanged") + 1)
        // The page observer does not provide an edit-menu contact count.
        try after.requireClear()
        let fresh = try await session.capture()
        try requireAgentCaptureValue(fresh.capture, identifier: "feature.text", expected: Self.unicode,
            action: "typeText", pid: session.pid, udid: session.agent.udid)
        let rows = fresh.capture.targets.map { $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init) }
        let field = try #require(rows.first { $0.count == 6 && $0[5] == "feature.text" })
        try #require(Self.digest(Data(field[4].utf8)) == Self.digest(payload))
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
private struct ClipboardAcceptanceEnvelope: Decodable {
    struct Payload: Decodable { let result: Receipt }
    struct Receipt: Decodable {
        let udid: String
        let bytes: Int
        let sha256: String
    }
    let command: String
    let didError: Bool
    let data: Payload
}
