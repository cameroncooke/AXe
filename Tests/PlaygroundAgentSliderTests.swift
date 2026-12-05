import Foundation
import Testing

@Suite("Playground Agent Slider E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundAgentSliderTests {
    /// One launch. The endpoint checks run from the launch value 50 (minimum takes 5 actions, maximum
    /// 10 from minimum); Reset puts the slider back at 50 before each interior move.
    @Test("Native endpoints and interior values reach the actual UISlider")
    func slider() async throws {
        let session = try await PlaygroundAgentFeatureSession.open(caseName: "slider")
        try await refuse("wrongPID: another process refuses contextChanged", session, code: "contextChanged") { arguments in
            let index = try #require(arguments.firstIndex(of: "--expected-pid"))
            arguments[index + 1] = String(session.pid + 1)
        }
        try await refuse("buttonReference: a Button ref refuses unsupportedSliderReference", session,
            identifier: "feature.tap", code: "unsupportedSliderReference") { _ in }
        try await refuse("mixedSelector: an agent slider with --id refuses", session,
            message: "Agent slider requires --snapshot-id, --ref and exactly one --endpoint or --value") {
            $0 += ["--id", "feature.slider"]
        }
        for selected in [false, true] {
            try await refuse((selected ? "selectedBatch" : "legacyBatch") + ": an agent slider batch step refuses", session,
                message: selected ? "Agent mode requires standalone commands" : "Unsupported batch step 'slider'") { arguments in
                arguments = ["batch", "--step", arguments.joined(separator: " ")] + (selected ? session.selectedFlags : [])
            }
        }
        try await endpoint("minimum: 5 accessibility actions reach minimum from 50 with no touch", session,
            endpoint: "minimum", calls: 5)
        try await endpoint("alreadyMinimum: an endpoint already reached dispatches nothing", session,
            endpoint: "minimum", calls: 0)
        try await endpoint("maximum: 10 accessibility actions reach maximum from minimum", session,
            endpoint: "maximum", calls: 10)
        try await selectedInterior("selectedFromMaximum: selected --value 63.25 moves down from 100", session)
        try await agentCheck("reset the slider to 50") { _ = try await session.resetControls() }
        try await agentCheck("agentInterior: agent --value 56.25 reaches the value with one owned drag") {
            let capture = try await session.capture()
            let arguments = ["slider", "--value", "56.25"] + (try session.contextArguments(capture, identifier: "feature.slider"))
            let before = try session.document.read()
            let output = try await session.command(arguments)
            let (after, receipt) = try await requireSliderValue(output, before: before, target: 56.25, session)
            let action = try #require(receipt.data?.action)
            try #require(action.kind == "sliderPercentage" && !action.replayed && action.cleanup == "notNeeded"
                && action.outcome == "reached")
            try requireInteriorDrag(receipt, before: before, after: after, target: 56.25, session)
            try capture.requireUnexpired("after slider action/refusal")
        }
        try await agentCheck("reset the slider to 50") { _ = try await session.resetControls() }
        try await selectedInterior("selectedInterior: selected --value 63.25 moves up from 50", session)
        try await agentCheck("stale: a page scroll and a newer capture make the old snapshot refuse snapshotMissing") {
            let capture = try await session.capture()
            let arguments = ["slider", "--endpoint", "minimum"] + (try session.contextArguments(capture, identifier: "feature.slider"))
            try await session.show("feature.showList")
            _ = try await session.capture()
            let before = try session.document.read()
            let output = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(output, before: before, code: "snapshotMissing")
            try capture.requireUnexpired("after slider action/refusal")
        }
    }

    /// A refusal before input on a fresh capture leaves the app's input state unchanged.
    private func refuse(_ name: String, _ session: PlaygroundAgentFeatureSession, identifier: String = "feature.slider",
                        code: String? = nil, message: String? = nil, _ change: (inout [String]) throws -> Void) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            var arguments = ["slider", "--endpoint", "minimum"] + (try session.contextArguments(capture, identifier: identifier))
            try change(&arguments)
            let before = try session.document.read()
            let output = try await session.command(arguments, allowFailure: true)
            try session.requireRefusal(output, before: before, code: code, message: message)
            try capture.requireUnexpired("after slider action/refusal")
        }
    }

    private func endpoint(_ name: String, _ session: PlaygroundAgentFeatureSession, endpoint: String, calls: Int) async throws {
        try await agentCheck(name) {
            let capture = try await session.capture()
            let arguments = ["slider", "--endpoint", endpoint] + (try session.contextArguments(capture, identifier: "feature.slider"))
            let before = try session.document.read()
            let output = try await session.command(arguments)
            let (after, receipt) = try await requireSliderValue(output, before: before, target: endpoint == "maximum" ? 100 : 0, session)
            let action = try #require(receipt.data?.action)
            try #require(action.kind == "sliderEndpoint" && !action.replayed && action.cleanup == "notNeeded")
            let value = try #require(action.slider)
            try #require(value.actionsReturned == calls && value.actionAttempts == calls)
            try #require(value.outcome == (calls == 0 ? "alreadyAtEndpoint" : "endpointObserved"))
            try #require(value.delivery == (calls == 0 ? "notDispatched" : "valueObserved"))
            try #require(after.count("sliderChanged") == before.count("sliderChanged") + calls)
            try #require(after.inputState.windowTouchTrace == before.inputState.windowTouchTrace)
            try capture.requireUnexpired("after slider action/refusal")
        }
    }

    private func selectedInterior(_ name: String, _ session: PlaygroundAgentFeatureSession) async throws {
        try await agentCheck(name) {
            let before = try session.document.read()
            let output = try await session.command(["slider", "--value", "63.25", "--id", "feature.slider",
                "--element-type", "Slider", "--expected-pid", String(session.pid)] + session.selectedFlags)
            let (after, receipt) = try await requireSliderValue(output, before: before, target: 63.25, session)
            let raw = try session.rawReceipt(output.output)
            try #require(receipt.ax?.kind == "sliderPercentage")
            try #require(raw.outcome == "reached" && raw.enqueuedEventCount > 0 && raw.cleanup == "notNeeded"
                && raw.error == nil && raw.quarantine == nil && raw.context == session.initialContext)
            try requireInteriorDrag(receipt, before: before, after: after, target: 63.25, session)
        }
    }

    /// The real UISlider and its accessibility value reached the target and nothing else changed.
    private func requireSliderValue(_ output: CommandOutput, before: PlaygroundControlsDocument, target: Double,
                                    _ session: PlaygroundAgentFeatureSession) async throws
        -> (PlaygroundControlsDocument, PlaygroundAgentSliderEnvelope) {
        let after = try await session.document.waitFor("real slider value and released input") {
            abs($0.slider - target) <= 0.07 && $0.activeWindowTouches == 0
        }
        let receipt = try PlaygroundAgentSliderEnvelope.decode(output.output)
        try #require(output.exitCode == 0)
        let state = try await session.core.state()
        let axValue = try #require(try session.core.element("feature.slider", in: state).value)
        let axPercent = try #require(session.core.sliderPercent(axValue))
        try #require(abs(axPercent - target) <= 0.07)
        try #require(after.text == before.text && after.switchOn == before.switchOn && after.count("tap") == before.count("tap"))
        return (after, receipt)
    }

    private func requireInteriorDrag(_ receipt: PlaygroundAgentSliderEnvelope, before: PlaygroundControlsDocument,
                                     after: PlaygroundControlsDocument, target: Double,
                                     _ session: PlaygroundAgentFeatureSession) throws {
        let value = try #require(receipt.data?.action?.sliderValue ?? receipt.ax?.sliderValue)
        let events = try #require(receipt.data?.action?.enqueuedEventCount ?? receipt.enqueuedEventCount)
        try value.requireReached(target: target, initial: before.slider, events: events)
        let contacts = try session.contacts(after: before, in: after, count: 1)
        let rows = try #require(contacts.first)
        try #require(rows.count >= 3 && rows.count <= events)
        try #require(after.count("sliderChanged") > before.count("sliderChanged"))
    }
}

struct PlaygroundAgentSliderEnvelope: Decodable {
    struct Payload: Decodable { let action: Action? }
    struct Action: Decodable {
        let kind: String
        let outcome: String
        let enqueuedEventCount: Int
        let cleanup: String
        let replayed: Bool
        let slider: Endpoint?
        let sliderValue: Percentage?
    }
    struct AX: Decodable { let kind: String; let sliderValue: Percentage? }
    struct Endpoint: Decodable {
        let outcome: String
        let delivery: String
        let actionAttempts: Int
        let actionsReturned: Int
    }
    struct Percentage: Decodable {
        let phase: String
        let outcome: String
        let reason: String?
        let delivery: String
        let requestedPercent: Double
        let initialValue: Double?
        let finalValue: Double?
        let nativeTarget: Double?
        let domainMinimum: Double?
        let domainMaximum: Double?
        let tolerance: Double?
        let moves: Int
        let pickupReadPhases: Int
        let elapsedSeconds: Double
        let replayed: Bool

        func requireReached(target: Double, initial: Double, events: Int) throws {
            try #require(phase == "physicalOwnedValue" && outcome == "reached" && reason == nil
                && delivery == "enqueuedAndDrained" && requestedPercent == target && !replayed)
            try #require(domainMinimum == 0 && domainMaximum == 100)
            let nativeTarget = try #require(self.nativeTarget)
            try #require(nativeTarget.isFinite && abs(nativeTarget - target) <= 0.000000001)
            let tolerance = try #require(self.tolerance)
            let initialValue = try #require(self.initialValue)
            let finalValue = try #require(self.finalValue)
            try #require(abs(tolerance - 0.07) < 0.000000001 && abs(initialValue - initial) <= tolerance
                && abs(finalValue - target) <= tolerance)
            try #require(moves > 0 && events == moves + 2 && pickupReadPhases == 6)
            try #require(elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds <= 15)
        }
    }
    let enqueuedEventCount: Int?
    let data: Payload?
    let ax: AX?
    static func decode(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") where line.first == "{" {
            if let value = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) { return value }
        }
        throw TestError.invalidJSON("No slider result: \(output)")
    }
}
