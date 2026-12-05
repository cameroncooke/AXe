import Foundation
import Testing

/// Every hardware button check in one launch at closed outer0. Each press returns to the same app
/// process and ends with a fresh physical tap, so the next check starts from the app in front, as a
/// fresh launch did. The timed selected Siri press is the selected Siri activation's press.
@Suite("Playground Duo Hardware E2E", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoHardwareTests {
    @Test("Siri, Lock, side-button and Apple Pay presses complete, release and leave the app usable")
    func hardwareButtons() async throws {
        try await preparePlaygroundChangingScreen(pose: .closed, rotation: 0) {
            let check = try await HardwareAcceptanceSession()
            try await controlsCheck("a wrong boot rejects selected Siri before any hardware input") {
                let before = try check.controls.documents.read()
                let receipt = try await check.selected(["button", "siri", "--expected-boot", "wrong-boot"], allowFailure: true)
                try #require(receipt.outcome == "failedNoReplay" && receipt.enqueuedEventCount == 0)
                try #require(receipt.cleanup == "notNeeded" && receipt.quarantine == nil
                    && receipt.error?.contains("Selected siri boot identity differs; no input") == true)
                let after = try check.controls.documents.read()
                try #require(before.counts == after.counts && before.text == after.text
                    && before.slider == after.slider && before.switchOn == after.switchOn)
                try after.requireClear()
                try await check.controls.freshTap()
            }
            try await controlsCheck("selected Siri with the default duration completes and releases") {
                let receipt = try await check.selected(["button", "siri", "--expected-boot", check.controls.catalogue.bootIdentity])
                try receipt.requireComplete(kind: "siri", events: 2, controls: check.controls)
                try await check.returnToSameApp()
                try await check.controls.freshTap()
            }
            try await controlsCheck("selected Siri exposes its real window and enabled listening control") {
                try await siriActivation(check, selected: true)
            }
            try await controlsCheck("legacy Siri exposes its real window and enabled listening control") {
                try await siriActivation(check, selected: false)
            }
            try await controlsCheck("selected Lock shows the locked screen and changes the backlight state") {
                _ = try await check.waitForBacklight("activeOn")
                let receipt = try await check.selected(["button", "lock",
                    "--expected-boot", check.controls.catalogue.bootIdentity])
                try receipt.requireComplete(kind: "lock", events: 2, controls: check.controls)
                _ = try await check.waitForBacklight("inactiveOn")
                _ = try await check.waitForLockScreen(.dimmed)
                try await check.returnToSameApp()
                try await check.controls.freshTap()
            }
            try await controlsCheck("selected side-button locks, then wakes the display with the real clock visible") {
                let lock = try await check.selected(["button", "side-button", "--duration", "0.2",
                    "--expected-boot", check.controls.catalogue.bootIdentity])
                try lock.requireComplete(kind: "side-button", events: 2, controls: check.controls)
                _ = try await check.waitForBacklight("inactiveOn")
                let locked = try await check.waitForLockScreen(.dimmed)
                let clockOwner = try #require(locked.pid)
                let wake = try await check.selected(["button", "side-button", "--duration", "0.2",
                    "--expected-boot", check.controls.catalogue.bootIdentity])
                try wake.requireComplete(kind: "side-button", events: 2, controls: check.controls)
                _ = try await check.waitForBacklight("activeOn")
                _ = try await check.waitForLockScreen(.lit, expectedOwner: clockOwner)
                try await check.returnToSameApp()
                try await check.controls.freshTap()
            }
            for batch in [false, true] {
                try await controlsCheck("Apple Pay sends four released hardware events" + (batch ? " from a batch" : "")) {
                    try await applePay(check, batch: batch)
                }
            }
        }
    }

    private func applePay(_ check: HardwareAcceptanceSession, batch: Bool) async throws {
        let receipt: HardwareAcceptanceReceipt
        if batch {
            let output = try await check.command(["batch", "--step", "button apple-pay --duration 0.2 --expected-boot "
                + check.controls.catalogue.bootIdentity] + check.controls.selection())
            let line = output.output.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
            let step = try JSONDecoder().decode(HardwareBatchReceipt.self, from: Data(line.utf8))
            try #require(step.index == 1 && step.totalSteps == 1 && step.command == "button" && step.status == "completed")
            receipt = try #require(step.response)
        } else {
            receipt = try await check.selected(["button", "apple-pay", "--expected-boot", check.controls.catalogue.bootIdentity])
        }
        try receipt.requireComplete(kind: "apple-pay", events: 4, controls: check.controls)
        // With no payment UI the double press locks the simulator about 0.6 s after the command
        // returns. Returning to the app reads the display once, and a read during that change sent
        // its wake press into it, which stopped the press. So let a lock that starts finish first, as
        // the Lock check does; a runtime that has not locked within 4 s goes straight on.
        if try await check.pollBacklight("inactiveOn", seconds: 4) != nil {
            _ = try await check.waitForLockScreen(.dimmed)
        }
        try await check.returnToSameApp()
        try await check.controls.freshTap()
    }

    private func siriActivation(_ check: HardwareAcceptanceSession, selected: Bool) async throws {
        let before = try await check.systemTree()
        let isExistingSiri: (HardwareSystemNode) -> Bool = { node in
            node.identifier == "siri-interface-window" || check.isSiriState(node)
        }
        var existingSiri: HardwareSystemNode?
        for root in before {
            existingSiri = root.find(where: isExistingSiri)
            if existingSiri != nil { break }
        }
        try #require(existingSiri == nil)
        if selected {
            let response = try await check.selected(["button", "siri", "--duration", "0.2",
                "--expected-boot", check.controls.catalogue.bootIdentity])
            try response.requireComplete(kind: "siri", events: 2, controls: check.controls)
        } else {
            _ = try await check.command(["button", "siri", "--input-mode", "legacy", "--duration", "0.2"])
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var found = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            let roots = try await check.systemTree(timeout: deadline - ProcessInfo.processInfo.systemUptime)
            if ProcessInfo.processInfo.systemUptime < deadline,
               let window = try check.systemWindow("siri-interface-window", in: roots),
               let owner = window.pid, owner != check.controls.pid {
                let isCurrentSiriState: (HardwareSystemNode) -> Bool = { node in
                    check.isSiriState(node) && node.pid == owner
                }
                let listening = window.find(where: isCurrentSiriState)
                if listening != nil {
                    found = true
                    break
                }
            }
            try await check.pause(until: deadline)
        }
        try #require(found, "The accepted Siri input did not expose its real window and enabled listening control.")
        try await check.returnToSameApp()
        try await check.controls.freshTap()
    }
}

struct HardwareAcceptanceSession {
    let controls: PlaygroundControlsSession
    init() async throws { controls = try await PlaygroundControlsSession() }
    init(controls: PlaygroundControlsSession) { self.controls = controls }

    func command(_ arguments: [String], allowFailure: Bool = false, allowAnyExit: Bool = false,
                 timeout: TimeInterval = 30, allowChangedDisplayRead: Bool = false) async throws -> CommandOutput {
        let invocation = [try TestHelpers.getAxePath()] + arguments + ["--udid", controls.app.udid]
        let output = try await CommandRunner.run(invocation.map(playgroundShellQuote).joined(separator: " "),
                                                 allowFailure: true, timeout: timeout)
        let result = CommandOutput(output: output.output, exitCode: output.exitCode)
        let name = UUID().uuidString
        try JSONEncoder().encode(invocation).write(to: controls.artifacts.appendingPathComponent(name + "-argv.json"))
        try Data(result.output.utf8).write(to: controls.artifacts.appendingPathComponent(name + "-output.txt"))
        let changedDisplay = allowChangedDisplayRead && arguments == ["displays", "--verbose"]
            && result.exitCode == 1
            && result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                .hasPrefix("Error: The screens were still changing after")
        if changedDisplay || allowAnyExit { return result }
        if !allowFailure { try #require(result.exitCode == 0, "Hardware command failed: \(result.output)") }
        else { try #require(result.exitCode == 1) }
        return result
    }

    func selected(_ arguments: [String], allowFailure: Bool = false) async throws -> HardwareAcceptanceReceipt {
        let output = try await command(arguments + controls.selection(), allowFailure: allowFailure)
        let line = output.output.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
        return try JSONDecoder().decode(HardwareAcceptanceReceipt.self, from: Data(line.utf8))
    }

    func globalTree() async throws -> [UIElement] {
        let result = try await command(["describe-ui"])
        return try UIStateParser.parseDescribeUIRoots(result.output)
    }

    func isSiriControl(_ node: UIElement) -> Bool {
        node.enabled == true && node.type == "Button" && node.identifier == "Listen" && node.label == "Listen"
    }

    fileprivate func systemTree(timeout: TimeInterval = 30) async throws -> [HardwareSystemNode] {
        let output = try await command(["describe-ui"], timeout: timeout)
        return try JSONDecoder().decode([HardwareSystemNode].self, from: Data(output.output.utf8))
    }

    fileprivate func systemWindow(_ identifier: String, in roots: [HardwareSystemNode]) throws -> HardwareSystemNode? {
        let panel = controls.catalogue.activePanel
        let rotation = try panel.rotationDegrees()
        let swapped = rotation == 90 || rotation == 270
        let width = (swapped ? panel.nativePixelHeight : panel.nativePixelWidth) / Double(panel.pointScale)
        let height = (swapped ? panel.nativePixelWidth : panel.nativePixelHeight) / Double(panel.pointScale)
        for root in roots where root.type == "Application" {
            guard let owner = root.pid, owner > 0 else { continue }
            if let window = root.find(where: {
                $0.identifier == identifier && $0.type == "Group" && $0.enabled == true
                    && $0.pid == owner && $0.frame?.x == 0 && $0.frame?.y == 0
                    && $0.frame?.width == width && $0.frame?.height == height
            }) { return window }
        }
        return nil
    }

    /// The cover windows, their owners and frames, and the expected panel size, for a failure report.
    fileprivate func coverSummary(_ roots: [HardwareSystemNode], readSeconds: Double) -> String {
        let panel = controls.catalogue.activePanel
        var covers: [String] = []
        for root in roots {
            _ = root.find { node in
                if node.identifier == "SBCoverSheetWindow" {
                    covers.append("pid=\(node.pid.map(String.init) ?? "nil") enabled=\(node.enabled.map(String.init) ?? "nil") "
                        + "frame=\(node.frame.map { "\($0.x),\($0.y),\($0.width)x\($0.height)" } ?? "nil") "
                        + "date=\(node.find { $0.identifier == "lockscreen-date-view" } != nil) "
                        + "prompt=\(lockPrompt(in: roots, cover: node) != nil)")
                }
                return false
            }
        }
        let applications = roots.filter { $0.type == "Application" }.map { "\($0.pid.map(String.init) ?? "nil"):\($0.AXLabel ?? "")" }
        return "read \(String(format: "%.2f", readSeconds))s; applications=\(applications); covers=\(covers); "
            + "panel=\(panel.nativePixelWidth)x\(panel.nativePixelHeight)/\(panel.pointScale) \(panel.currentOrientation)"
    }

    fileprivate func isSiriState(_ node: HardwareSystemNode) -> Bool {
        guard node.enabled == true else { return false }
        return (node.type == "GenericElement" && node.identifier == "Listening")
            || (node.type == "Button" && node.identifier == "Listen" && node.AXLabel == "Listen")
    }

    fileprivate func pause(until deadline: Double) async throws {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if remaining > 0 {
            try await Task.sleep(nanoseconds: UInt64(min(0.1, remaining) * 1_000_000_000))
        }
    }

    func waitForBacklight(_ expected: String) async throws -> HardwarePowerCatalogue {
        if let value = try await pollBacklight(expected, seconds: 10) { return value }
        throw TestError.unexpectedState("The display backlight did not become " + expected + ".")
    }

    /// The display once its backlight reaches `expected`, or nil when it has not within `seconds`.
    func pollBacklight(_ expected: String, seconds: TimeInterval) async throws -> HardwarePowerCatalogue? {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            let result = try await command(["displays", "--verbose"],
                timeout: deadline - ProcessInfo.processInfo.systemUptime, allowChangedDisplayRead: true)
            if result.exitCode == 0 {
                let value = try JSONDecoder().decode(HardwarePowerCatalogue.self, from: Data(result.output.utf8))
                try #require(value.bootIdentity == controls.catalogue.bootIdentity)
                try #require(value.activePanel.identity == controls.catalogue.activePanel.identity)
                if ProcessInfo.processInfo.systemUptime < deadline,
                   value.activePanel.backlightState == expected { return value }
            }
            try await pause(until: deadline)
        }
        return nil
    }

    /// What a read of the lock screen must hold. iOS 27.3 leaves the date view out of the tree while
    /// the display is dimmed, though the clock stays on screen, and leaves the unlock prompt out once
    /// the display is lit; iOS 27.2 gave both in both states. A cover sheet pulled down over an
    /// unlocked device has the date view and no prompt, so the prompt is what says the device is locked.
    fileprivate enum LockScreenProof: String {
        /// Locked with the display dimmed: the cover window and the unlock prompt.
        case dimmed
        /// The display lit again: the cover window and its date view.
        case lit
    }

    /// A read that starts just before the deadline still gets this long, so a failure reports what
    /// the read held and not a command that was cut short.
    private static let lastReadSeconds: TimeInterval = 5

    /// The enabled "Swipe up to open" or "Swipe up to unlock" element of the cover's owner, inside the cover.
    fileprivate func lockPrompt(in roots: [HardwareSystemNode], cover: HardwareSystemNode) -> HardwareSystemNode? {
        guard let owner = cover.pid, let coverFrame = cover.frame else { return nil }
        let application = roots.first { root in root.type == "Application" && root.pid == owner }
        return application?.find { node in
            guard node.enabled == true && node.pid == owner,
                  ["Swipe up to open", "Swipe up to unlock"].contains(node.AXLabel ?? ""),
                  let frame = node.frame else { return false }
            let finite = [frame.x, frame.y, frame.width, frame.height].allSatisfy(\.isFinite)
            return finite && frame.width > 0 && frame.height > 0
                && frame.x >= coverFrame.x && frame.y >= coverFrame.y
                && frame.x + frame.width <= coverFrame.x + coverFrame.width
                && frame.y + frame.height <= coverFrame.y + coverFrame.height
        }
    }

    fileprivate func waitForLockScreen(_ proof: LockScreenProof,
                                       expectedOwner: Int32? = nil) async throws -> HardwareSystemNode {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var lastObserved = "No system tree was read."
        while ProcessInfo.processInfo.systemUptime < deadline {
            let readStarted = ProcessInfo.processInfo.systemUptime
            let roots = try await systemTree(timeout: max(Self.lastReadSeconds, deadline - readStarted))
            lastObserved = coverSummary(roots, readSeconds: ProcessInfo.processInfo.systemUptime - readStarted)
            // A read that ends after the deadline is reported and never accepted.
            if ProcessInfo.processInfo.systemUptime < deadline,
               let cover = try systemWindow("SBCoverSheetWindow", in: roots),
               let owner = cover.pid, owner != controls.pid,
               expectedOwner == nil || owner == expectedOwner {
                switch proof {
                case .dimmed:
                    if lockPrompt(in: roots, cover: cover) != nil { return cover }
                case .lit:
                    let date = cover.find { $0.identifier == "lockscreen-date-view" && $0.enabled == true && $0.pid == owner }
                    if date != nil { return cover }
                }
            }
            try await pause(until: deadline)
        }
        throw TestError.unexpectedState("The \(proof.rawValue) lock screen was not observed. Last read: \(lastObserved)")
    }

    func returnToSameApp() async throws {
        // These are new explicit UI actions after the hardware receipt, never replay of that request.
        let result = try await command(["displays", "--verbose"])
        let power = try JSONDecoder().decode(HardwarePowerCatalogue.self, from: Data(result.output.utf8))
        let freshCatalogue = try await DuoPlaygroundSession().catalogue(boot: controls.catalogue.bootIdentity)
        if power.activePanel.backlightState == "inactiveOn" {
            let pair = freshCatalogue.activePanel.identity
            let output = try await command(["button", "side-button", "--duration", "0.2",
                "--expected-boot", freshCatalogue.bootIdentity, "--input-mode", "selected",
                "--screen-id", String(pair.displayID), "--screen-uuid", pair.uniqueID.uuidString, "--verbose"])
            let line = output.output.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
            let wake = try JSONDecoder().decode(HardwareAcceptanceReceipt.self, from: Data(line.utf8))
            try wake.requireComplete(kind: "side-button", events: 2, controls: controls, catalogue: freshCatalogue)
        }
        let roots = try await globalTree()
        if UIStateParser.findElement(in: roots, matching: { $0.label == "Swipe up to open" }) != nil {
            let root = try #require(roots.first(where: { $0.type == "Application" }))
            let frame = try #require(root.frame)
            let x = frame.x + frame.width / 2
            _ = try await command(["swipe", "--start-x", String(x), "--start-y", String(frame.y + frame.height - 2),
                "--end-x", String(x), "--end-y", String(frame.y + frame.height * 0.25), "--duration", "0.5"])
        } else if UIStateParser.findElement(in: roots, matching: {
            isSiriControl($0) || ($0.identifier == "siri-interface-window" && $0.enabled == true)
        }) != nil {
            _ = try await command(["button", "home", "--duration", "0.2"])
        }
        let launch = ["xcrun", "simctl", "launch", controls.app.udid, "com.cameroncooke.AxePlayground"]
        let resumed = try await CommandRunner.run(launch.map(playgroundShellQuote).joined(separator: " "), timeout: 30)
        let expected = "com.cameroncooke.AxePlayground: " + String(controls.pid)
        try #require(resumed.output.trimmingCharacters(in: .whitespacesAndNewlines) == expected,
            "Hardware return changed the app process: \(resumed.output)")
        _ = try await controls.frame("feature.tap")
        try controls.documents.read().requireClear()
    }
}

fileprivate struct HardwareSystemNode: Decodable {
    let type: String
    let pid: Int32?
    let enabled: Bool?
    let frame: UIElement.Frame?
    let children: [HardwareSystemNode]?
    let AXUniqueId: String?
    let AXIdentifier: String?
    let AXLabel: String?

    var identifier: String? { AXUniqueId ?? AXIdentifier }

    func find(where matches: (HardwareSystemNode) -> Bool) -> HardwareSystemNode? {
        if matches(self) { return self }
        for child in children ?? [] {
            if let match = child.find(where: matches) { return match }
        }
        return nil
    }
}

struct HardwarePowerCatalogue: Decodable {
    let bootIdentity: String
    let activePanel: Panel
    struct Panel: Decodable {
        let identity: DuoPanelIdentity
        let backlightState: String?
    }
}

private struct HardwareBatchReceipt: Decodable {
    let index: Int
    let totalSteps: Int
    let command: String?
    let status: String
    let response: HardwareAcceptanceReceipt?
}

struct HardwareAcceptanceReceipt: Decodable {
    let outcome: String
    let enqueuedEventCount: Int
    let cleanup: String
    let error: String?
    let quarantine: DuoCLIResponse.Quarantine?
    let context: DuoContext?
    let button: Button?
    struct Button: Decodable { let kind: String; let execution: Execution }
    struct Execution: Decodable {
        let schemaVersion: Int
        let simulatorUDID: String
        let boundContext: DuoContext
        let phase: String
        let plannedPrimitiveCount: Int
        let sentPrimitiveCount: Int
        let allInputsReleasedBeforeCleanup: Bool
        let drainCompleted: Bool
        let interruption: Interruption?
        let executionCleanup: String
        let startedUptime: Double
        let finishedUptime: Double
        struct Interruption: Decodable { let kind: String }
    }
    func requireComplete(kind: String, events: Int, controls: PlaygroundControlsSession,
                         catalogue: DuoCatalogue? = nil) throws {
        try #require(outcome == "enqueuedAndDrained" && enqueuedEventCount == events)
        try #require(cleanup == "notNeeded" && error == nil && quarantine == nil)
        let context = try #require(context)
        try context.requireMatch(catalogue ?? controls.catalogue)
        let button = try #require(button)
        let execution = button.execution
        try #require(button.kind == kind && execution.schemaVersion == 1)
        try #require(UUID(uuidString: execution.simulatorUDID) == UUID(uuidString: controls.app.udid))
        try #require(execution.boundContext == context && execution.phase == "completed")
        try #require(execution.plannedPrimitiveCount == events && execution.sentPrimitiveCount == events)
        try #require(execution.allInputsReleasedBeforeCleanup && execution.drainCompleted)
        try #require(execution.interruption == nil && execution.executionCleanup == "notNeeded")
        try #require(execution.finishedUptime >= execution.startedUptime)
    }
}
