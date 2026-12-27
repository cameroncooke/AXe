import ArgumentParser
import Foundation

struct Wait: PhysicalDeviceCommand {
    static let configuration = CommandConfiguration(
        abstract: "Wait until an accessibility element appears or disappears.",
        discussion: """
        Pass one of --id, --label and --value; --element-type narrows the selector, as for tap. AXe reads the screen at once and then every --poll-interval until the element is there (--state present) or gone (--state absent), and sends no input. An element is present when the accessibility tree holds it; it can still be scrolled out of view or under another control. On a physical device, whose tree marks hidden elements, one that is hidden or inside a hidden one does not count. A state that already holds succeeds on the first read. When --timeout runs out the command fails with the timeout error code. With --agent it prints the settled screen as a capture, whose refs the next agent command acts on. The capture is read after the wait ends, so an element that was there only briefly can be missing from it.

        Examples:
          axe wait --id LoadingSpinner --state absent --udid <UDID>
          axe wait --label Saved --element-type StaticText --timeout 5 --udid <UDID>
          axe wait --id Checkout --agent --udid <UDID>
        """
    )

    @Option(name: [.customLong("id")], help: "Wait for the element with this accessibility identifier.")
    var elementID: String?

    @Option(name: [.customLong("label")], help: "Wait for the element with this accessibility label.")
    var elementLabel: String?

    @Option(name: [.customLong("value")], help: "Wait for the element with this accessibility value.")
    var elementValue: String?

    @Option(name: [.customLong("element-type")], help: "Only match elements of this accessibility type, such as Button or StaticText.")
    var elementType: String?

    @Option(name: .customLong("state"), help: "The state to wait for.")
    var state: ElementWait.State = .present

    @Option(name: .customLong("timeout"), help: "Seconds to wait, 0 to 30; 0 reads the screen once.")
    var timeout: Double = 10

    @Option(name: .customLong("poll-interval"), help: "Seconds between accessibility reads, 0.05 to 30.")
    var pollInterval: Double = 0.25

    @Option(name: .customLong("udid"), help: "UDID of the simulator or physical device.")
    var simulatorUDID: String

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions
    @OptionGroup var agentMode: AgentModeOptions

    func validate() throws {
        try agentMode.validate()
        guard agentMode.snapshotID == nil, agentMode.elementRef == nil else {
            throw ValidationError("wait takes a selector, not --snapshot-id or --ref. With --agent it returns a new capture.")
        }
        _ = try query()
        if let elementType, elementType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ValidationError("--element-type must not be empty.")
        }
        guard timeout.isFinite, (0...ElementWait.maximumTimeout).contains(timeout) else {
            throw ValidationError("--timeout must be 0 to 30 seconds.")
        }
        guard pollInterval.isFinite, ElementWait.pollIntervals.contains(pollInterval) else {
            throw ValidationError("--poll-interval must be 0.05 to 30 seconds.")
        }
    }

    private func query() throws -> AccessibilityQuery {
        let selectors = [elementID.map { AccessibilityQuery.id($0) }, elementLabel.map { AccessibilityQuery.label($0) },
                         elementValue.map { AccessibilityQuery.value($0) }].compactMap { $0 }
        guard selectors.count == 1, let query = selectors.first else {
            throw ValidationError("Use exactly one of --id, --label, or --value.")
        }
        guard !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError("\(query.kind) must not be empty.")
        }
        return query
    }

    /// A wait sends no input, so a device takes every option a simulator does.
    func validateOnDevice(inBatch: Bool) throws {}

    func runOnDevice(_ input: PhysicalDeviceInput) async throws -> ElementWait.Outcome {
        let query = try query()
        return try await ElementWait.observing(for: state, query: query, elementType: elementType, timeout: timeout,
                                               pollInterval: pollInterval) {
            try await input.readAccessibility().roots
        }
    }

    /// With --agent the capture is the result.
    func reportOnDevice(_ outcome: ElementWait.Outcome) throws {
        guard !agentMode.enabled else { return }
        let output = WaitOutput(udid: simulatorUDID, state: state, outcome: outcome)
        try DeviceState.emit(output, text: [output.text(for: try query())])
    }

    func run() async throws {
        if try await !runOnDeviceIfTargeted() {
            let logger = AxeLogger()
            try await performGlobalSetup(logger: logger)
            try reportOnDevice(try await ElementWait.onSimulator(simulatorUDID, for: state, query: query(),
                elementType: elementType, timeout: timeout, pollInterval: pollInterval, logger: logger))
        }
        guard agentMode.enabled else { return }
        try await AgentModeCommandAdapter.send(captureRequest(), simulatorUDID: simulatorUDID)
    }

    /// The settled screen, as `describe-ui --agent` captures it on a simulator and on a device: the
    /// active screen and the app in front. It is a read of its own, after the one that ended the wait:
    /// the wait reports that the state was seen, and the capture shows the screen just afterwards.
    func captureRequest() throws -> SelectedHIDRequest {
        try AgentModeCommandAdapter.request(AgentModeRequest(kind: .describe), input: SelectedInputOptions.parse([]))
    }
}

/// Polling for `axe wait`: reads the screen until a selector's element is there, or is gone.
@MainActor
enum ElementWait {
    enum State: String, CaseIterable, ExpressibleByArgument, Encodable, Sendable {
        case present, absent
    }

    struct Outcome: Sendable {
        let reads: Int
        /// Seconds from the start of the wait to the end of the read that found the state.
        let elapsed: TimeInterval
    }

    nonisolated static let maximumTimeout = SelectedAXWaitPolicy.maximumTimeout
    nonisolated static let pollIntervals = SelectedAXWaitPolicy.minimumPollInterval...SelectedAXWaitPolicy.maximumPollInterval

    /// Reads at once, then after every `pollInterval`, until `isPresent` agrees with `state`. The last
    /// read comes at the deadline, so an element that changed in the final interval still counts. A read
    /// is never cut short: the wait can end one read after `timeout`.
    static func poll(for state: State, query: AccessibilityQuery, timeout: TimeInterval, pollInterval: TimeInterval,
                     isPresent: () async throws -> Bool) async throws -> Outcome {
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start + .seconds(timeout)
        var reads = 0
        while true {
            try Task.checkCancellation()
            reads += 1
            if try await isPresent() == (state == .present) {
                return Outcome(reads: reads, elapsed: start.duration(to: clock.now).timeInterval)
            }
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { throw expired(state, query: query, timeout: timeout) }
            try await Task.sleep(for: min(.seconds(pollInterval), remaining))
        }
    }

    static func onSimulator(_ udid: String, for state: State, query: AccessibilityQuery, elementType: String?,
                            timeout: TimeInterval, pollInterval: TimeInterval, logger: AxeLogger) async throws -> Outcome {
        try await observing(for: state, query: query, elementType: elementType, timeout: timeout,
                            pollInterval: pollInterval) {
            try await AccessibilityFetcher.fetchSelectorTree(for: udid, logger: logger).roots
        }
    }

    /// Polls with reads of the whole tree, a simulator's or a device's. A tree without its content is
    /// no proof that the element is gone: the wait goes on, and a wait for `absent` whose last read was
    /// still empty fails with `treeUnavailable` instead of `timeout`.
    static func observing(for state: State, query: AccessibilityQuery, elementType: String?,
                          timeout: TimeInterval, pollInterval: TimeInterval,
                          read: () async throws -> [AccessibilityElement]) async throws -> Outcome {
        var lastReadWasEmpty = false
        // A device says `treeUnavailable` where a simulator returns an empty application: the app has no
        // elements yet, the app in front cannot be read, or the read took too long. The wait reads
        // again, and if that is still the answer when the time is up, it is the wait's error too.
        var unavailable: CLIOutputFailure?
        // Any other failed read ends the wait with its own error, a timeout of the reader included.
        var readFailed = false
        do {
            return try await poll(for: state, query: query, timeout: timeout, pollInterval: pollInterval) {
                let roots: [AccessibilityElement]
                do {
                    roots = try await read()
                    unavailable = nil
                } catch let failure as CLIOutputFailure where failure.code == CLIError.Code.treeUnavailable.rawValue {
                    unavailable = failure
                    roots = []
                } catch {
                    readFailed = true
                    throw error
                }
                if query.isPresent(in: roots, elementType: elementType) {
                    lastReadWasEmpty = false
                    return true
                }
                lastReadWasEmpty = !holdsContent(roots)
                return lastReadWasEmpty && state == .absent
            }
        } catch let error as CLIError where !readFailed && error.code == .timeout {
            if let unavailable { throw unavailable }
            guard lastReadWasEmpty, state == .absent else { throw error }
            throw CLIError(errorDescription: "The accessibility tree came back without its content, so AXe could not tell whether \(query.kind) '\(query.text)' is gone. Run axe describe-ui to see what is reported.", code: .treeUnavailable)
        }
    }

    /// Whether a read holds what is on screen. A read can come back as application elements alone
    /// while an app is starting, and of two apps side by side one can come back empty: a simulator's
    /// reader returns such a tree after its own retries (`AccessibilityFetcher.containsEmptyApplication`),
    /// and a device's accepts an empty application beside another. An element that is missing from such
    /// a tree may still be on screen. An application the split-view reader left out altogether
    /// (`FBAXSplitView.arrange`) leaves no trace in the roots and cannot be told from one that is not
    /// on screen: the wait sees what `describe-ui` reports.
    nonisolated static func holdsContent(_ roots: [AccessibilityElement]) -> Bool {
        guard roots.contains(where: { !($0.children ?? []).isEmpty }) else { return false }
        return roots.count < 2 || !roots.contains { $0.type == "Application" && ($0.children ?? []).isEmpty }
    }

    private static func expired(_ state: State, query: AccessibilityQuery, timeout: TimeInterval) -> CLIError {
        let selector = "\(query.kind) '\(query.text)'"
        let limit = String(format: "%g", timeout)
        let message: String
        switch (state, timeout > 0) {
        case (.present, true): message = "No accessibility element matched \(selector) within \(limit) s."
        case (.present, false): message = "No accessibility element matches \(selector)."
        case (.absent, true): message = "An accessibility element still matched \(selector) after \(limit) s."
        case (.absent, false): message = "An accessibility element matches \(selector)."
        }
        return CLIError(errorDescription: message, code: .timeout)
    }
}

extension AccessibilityQuery {
    /// Whether the tree holds an element the selector names that is not marked hidden, itself or by a
    /// parent. Only a physical device's read reports `hidden`; a simulator's selector read does not ask
    /// for it, and UIKit leaves hidden views out of that tree. The element can still be scrolled out of
    /// view or under another control: `wait` asks whether it exists, and a tap decides whether it can
    /// be touched.
    func isPresent(in elements: [AccessibilityElement], elementType: String?) -> Bool {
        elements.contains { element in
            element.hidden != true && (matches(element, elementType: elementType)
                || isPresent(in: element.children ?? [], elementType: elementType))
        }
    }
}

/// What a wait found: the state it waited for, how long that took and how many reads.
struct WaitOutput: Encodable, Sendable {
    let udid: String
    let state: ElementWait.State
    let elapsedSeconds: Double
    let reads: Int

    init(udid: String, state: ElementWait.State, outcome: ElementWait.Outcome) {
        self.udid = udid
        self.state = state
        elapsedSeconds = (outcome.elapsed * 1000).rounded() / 1000
        reads = outcome.reads
    }

    func text(for query: AccessibilityQuery) -> String {
        "\(query.kind) '\(query.text)' is \(state.rawValue) after \(DeviceStateText.number(elapsedSeconds)) s "
            + "(\(reads) \(reads == 1 ? "read" : "reads"))"
    }
}
