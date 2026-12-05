import Foundation
import Testing

/// Plain typing and key commands on an ordinary iPhone or iPad, read back from the real field.
@Suite("Playground Ordinary Text E2E", .serialized, .enabled(if: isOrdinaryPlaygroundE2EEnabled))
struct PlaygroundOrdinaryTextTests {
    /// One focused field. Each text follows the text before it (the field has autocorrection and
    /// capitalisation off), so the field must read exactly everything typed so far after each command.
    @Test("Text from --stdin and --file, every character class and long text are typed exactly; empty text is a no-op and unsupported text is refused")
    func textField() async throws {
        let app = try OrdinaryPlaygroundSession()
        try await app.focusTextField()
        var expected = ""
        func requireTyped(_ text: String) async throws {
            expected += text
            try await app.core.waitForValue("text-input-field", equals: expected)
            try await app.core.waitForValue("character-count", equals: String(expected.count))
        }

        let stdinText = "Text from stdin input"
        let fromStdin = try await app.attempt(["type", "--stdin"], input: stdinText + "\n")
        try #require(fromStdin.exitCode == 0, "type --stdin failed: \(fromStdin.output)")
        try await requireTyped(stdinText)
        let fileText = "Text from file input"
        let file = try app.artifact("type-input.txt")
        try fileText.write(to: file, atomically: true, encoding: .utf8)
        try await app.run(["type", "--file", file.path])
        try await requireTyped(fileText)

        // Symbols, digits, mixed case, punctuation and a 100-character sentence.
        for text in ["Test@123!$%&*", "HeLLo WoRLd 1234567890", "Hello, how are you? I'm fine!",
                     "The quick brown fox jumps over the lazy dog. This is a longer piece of text to test typing accuracy."] {
            try await app.run(["type", text])
            try await requireTyped(text)
        }

        let empty = try await app.attempt(["type", ""])
        try #require(empty.exitCode == 0, "type with empty text failed: \(empty.output)")
        // No hardware keyboard layout has a key for 日, whatever keyboard the simulator is set to.
        let refused = try await app.attempt(["type", "Price: 日50"])
        try #require(refused.exitCode != 0 && refused.output.contains("日"), "Unsupported text was not refused: \(refused.output)")
        try await TestHelpers.waitForSettledAccessibility(simulatorUDID: app.udid, description: "the text field after refusals")
        let state = try await app.core.state()
        try #require(app.core.value("text-input-field", in: state) == expected
            && app.core.value("character-count", in: state) == String(expected.count))
    }

    @Test("Typing into a navigation search field filters the list")
    func searchField() async throws {
        let app = try OrdinaryPlaygroundSession()
        let state = try await app.open("searchable-test", readyID: "searchable-test-query")
        try #require(app.core.value("searchable-test-query", in: state) == "empty")
        try #require(UIStateParser.findElement(in: state) { $0.type == "TextField" && $0.value == "Search Books" }?.frame != nil)
        try await app.run(["tap", "--value", "Search Books", "--element-type", "TextField"])
        try await TestHelpers.waitForSettledAccessibility(simulatorUDID: app.udid, description: "the focused search field")
        try await app.run(["type", "Alpha"])
        let filtered = try await app.core.waitFor("the Alpha query") { app.core.value("searchable-test-query", in: $0) == "Alpha" }
        try #require(UIStateParser.findElementByLabel(in: filtered, label: "Alpha Row") != nil
            && UIStateParser.findElementByLabel(in: filtered, label: "Beta Row") == nil)
    }

    @Test("A held key with --duration and Return reach the key-press screen")
    func keyPresses() async throws {
        let app = try OrdinaryPlaygroundSession()
        _ = try await app.open("key-press", readyID: "key-press-screen")
        let elapsed = try await app.timed(["key", "4", "--duration", "1"])
        try #require(elapsed >= 1, "The 1-second key hold took \(elapsed) seconds.")
        // The screen's identifier covers its text elements, so read the key from its label.
        try await app.waitForLabel("Last Key: a (4)")
        try await app.run(["key", "40"])
        try await app.waitForLabel("Last Key: Return (40)")
    }
}

/// Plain hardware buttons on an ordinary iPhone, on one Playground process: each check returns that
/// process to the front, so the next one starts from the app.
@Suite("Playground Ordinary Button E2E", .serialized, .enabled(if: isOrdinaryPlaygroundE2EEnabled))
struct PlaygroundOrdinaryButtonTests {
    @Test("Home backgrounds the app; lock, wake and unlock; Apple Pay's double press reaches SpringBoard; a timed Siri press activates Siri")
    func buttons() async throws {
        let app = try OrdinaryPlaygroundSession()
        let pid = try await app.launchApp()
        try await home(app, pid: pid)
        try await lockAndWake(app, pid: pid)
        try await applePay(app, pid: pid)
        try await siri(app, pid: pid)
    }

    /// Home sends the Playground to the background.
    private func home(_ app: OrdinaryPlaygroundSession, pid: Int32) async throws {
        try await app.run(["button", "home"])
        try await app.waitForPlaygroundInBackground()
        try await app.resume(pid)
    }

    /// Lock blanks and locks the screen, the side button wakes it and a swipe unlocks it.
    private func lockAndWake(_ app: OrdinaryPlaygroundSession, pid: Int32) async throws {
        try await app.waitForSpringBoard("lockstate", 0)
        try await app.run(["button", "lock"])
        try await app.waitForSpringBoard("lockstate", 1)
        try await app.waitForSpringBoard("hasBlankedScreen", 1)
        try await app.wakeAndUnlock()
        try await app.resume(pid)
    }

    /// Apple Pay is a double press of the side button. SpringBoard logs each press of that button it
    /// receives, so the check is two presses, both released. What SpringBoard then does depends on the
    /// device: with no card set up an iPad simulator locks, and payment UI may cover the app.
    private func applePay(_ app: OrdinaryPlaygroundSession, pid: Int32) async throws {
        let pressed = Date()
        try await app.run(["button", "apple-pay"])
        let lines = try await app.waitForSpringBoardLog(since: pressed, containing: ["Lock button down: state="],
            description: "two released side-button presses") { lines in
            lines.filter { $0.text.contains("state=3") }.count >= 2
        }
        let downs = lines.filter { $0.text.contains("Lock button down: state=1") }
        let ups = lines.filter { $0.text.contains("Lock button down: state=3") }
        try #require(downs.count == 2 && ups.count == 2, "SpringBoard logged \(downs.count) presses and \(ups.count) releases: \(lines)")
        if try await app.springBoardState("lockstate") == 1 {
            try await app.wakeAndUnlock()
        } else if UIStateParser.findElement(in: try await app.systemRoots(), withIdentifier: "tap-test-screen") == nil {
            try await app.run(["button", "home"])
        }
        try await app.resume(pid)
    }

    /// One timed Siri press. SpringBoard logs the press and its release (0.2 s apart) and activates
    /// Siri's presentation. The simulator's Siri then looks for nearby devices, finds none and usually
    /// dismisses itself within a tenth of a second ("dismissal reason LostMyriadElection"); otherwise its
    /// window shows and Home closes it. Either outcome follows a press Siri received; the press is not
    /// repeated.
    private func siri(_ app: OrdinaryPlaygroundSession, pid: Int32) async throws {
        let isWindow = { (roots: [UIElement]) in UIStateParser.findElement(in: roots, withIdentifier: "siri-interface-window") != nil }
        let pressed = Date()
        try await app.run(["button", "siri", "--duration", "0.2"])
        let shown = (try? await app.waitForSystem("the Siri window", timeout: 6, matches: isWindow)) != nil
        let down = "#activation buttonDownFromButtonIdentifier:SiriButtonIdentifierLongPressVoiceCommandButton"
        let up = "Siri VoiceCommand button up"
        let activated = "SiriPresentationSpringBoardMainScreenIdentifier: transitioning from SASRequestStateOff to SASRequestStateStarting"
        let lostElection = "dismissal reason LostMyriadElection"
        let lines = try await app.waitForSpringBoardLog(since: pressed, containing: [down, up, activated, lostElection],
            description: "the Siri press, its release and Siri's activation") { lines in
            [down, up, activated].allSatisfy { text in lines.contains { $0.text.contains(text) } }
                && (shown || lines.contains { $0.text.contains(lostElection) })
        }
        let downTime = try #require(lines.first { $0.text.contains(down) }?.time)
        let upTime = try #require(lines.first { $0.text.contains(up) }?.time)
        let held = upTime.timeIntervalSince(downTime)
        try #require((0.15...0.6).contains(held), "SpringBoard saw the 0.2-second Siri press held for \(held) seconds.")
        print("Siri was activated and \(shown ? "showed its window" : "dismissed itself after losing the nearby-device election").")
        try await app.run(["button", "home"])
        _ = try await app.waitForSystem("Siri to close") { !isWindow($0) }
        try await app.resume(pid)
    }
}

extension OrdinaryPlaygroundSession {
    func focusTextField() async throws {
        _ = try await open("text-input", readyID: "text-input-field")
        try await run(["tap", "--id", "text-input-field", "--element-type", "TextField"])
        _ = try await core.waitFor("the focused text field") {
            UIStateParser.findElement(in: $0, withIdentifier: "typing-active-indicator") != nil
        }
        // The keyboard rises after focus; type into a field that has stopped moving.
        try await TestHelpers.waitForSettledAccessibility(simulatorUDID: udid, description: "the focused text field")
    }

    /// Launches a fresh Playground on its Tap Test screen and returns its process identifier.
    func launchApp() async throws -> Int32 {
        let arguments = ["xcrun", "simctl", "launch", "--terminate-running-process", udid,
                         "com.cameroncooke.AxePlayground", "--launch-arg", "screen=tap-test"]
        let output = try await CommandRunner.run(arguments.map(shellQuote).joined(separator: " "), timeout: 30).output
        let pid = try #require(Self.launchedPID(output), "No process identifier in: \(output)")
        _ = try await core.waitFor("the Tap Test screen") { UIStateParser.findElement(in: $0, withIdentifier: "tap-test-screen") != nil }
        try await TestHelpers.waitForSettledAccessibility(simulatorUDID: udid, description: "screen tap-test")
        return pid
    }

    /// Brings the Playground back without restarting it.
    func resume(_ pid: Int32) async throws {
        let arguments = ["xcrun", "simctl", "launch", udid, "com.cameroncooke.AxePlayground"]
        let output = try await CommandRunner.run(arguments.map(shellQuote).joined(separator: " "), timeout: 30).output
        try #require(Self.launchedPID(output) == pid, "The Playground restarted instead of resuming: \(output)")
        _ = try await core.waitFor("the resumed Tap Test screen") {
            UIStateParser.findElement(in: $0, withIdentifier: "tap-test-screen") != nil
        }
    }

    /// Wakes a locked, blanked screen with the side button and unlocks it with a swipe up from the bottom edge.
    func wakeAndUnlock() async throws {
        try await run(["button", "side-button"])
        try await waitForSpringBoard("hasBlankedScreen", 0)
        try await waitForSpringBoard("lockstate", 1)
        let roots = try await systemRoots()
        let root = try #require(roots.first { $0.type == "Application" })
        let frame = try core.frame(of: root)
        let x = Int(frame.x + frame.width / 2)
        try await run(["swipe", "--start-x", String(x), "--start-y", String(Int(frame.y + frame.height - 2)),
            "--end-x", String(x), "--end-y", String(Int(frame.y + frame.height * 0.25)), "--duration", "0.5"])
        try await waitForSpringBoard("lockstate", 0)
    }

    func systemRoots() async throws -> [UIElement] {
        try UIStateParser.parseDescribeUIRoots(try await run(["describe-ui"]))
    }

    @discardableResult
    func waitForSystem(_ description: String, timeout: TimeInterval = 20,
                       matches: ([UIElement]) -> Bool) async throws -> [UIElement] {
        let deadline = Date().addingTimeInterval(timeout)
        var last = "No system tree was read."
        repeat {
            do {
                let roots = try await systemRoots()
                if matches(roots) { return roots }
                last = roots.map { "\($0.type) \($0.label ?? "")" }.joined(separator: ", ")
            } catch {
                last = String(describing: error)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("Timed out waiting for \(description). Last roots: \(last)")
    }

    func waitForPlaygroundInBackground() async throws {
        try await waitForSystem("the Playground to leave the foreground") { roots in
            !roots.contains { $0.type == "Application" && $0.label == "AxePlayground" }
        }
    }

    /// SpringBoard's log lines, logged at or after `start`, that contain any of `texts`, read until
    /// `matches` accepts them. The log reaches `log show` a moment after the event.
    func waitForSpringBoardLog(since start: Date, containing texts: [String], description: String,
                               timeout: TimeInterval = 15,
                               matches: ([(time: Date, text: String)]) -> Bool) async throws -> [(time: Date, text: String)] {
        let second = DateFormatter(), millisecond = DateFormatter()
        for format in [second, millisecond] { format.locale = Locale(identifier: "en_US_POSIX") }
        second.dateFormat = "yyyy-MM-dd HH:mm:ss"
        millisecond.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let predicate = "process == \"SpringBoard\" AND ("
            + texts.map { "eventMessage CONTAINS \"\($0)\"" }.joined(separator: " OR ") + ")"
        let command = ["xcrun", "simctl", "spawn", udid, "log", "show", "--style", "compact",
                       "--start", second.string(from: start.addingTimeInterval(-1)), "--predicate", predicate]
        let deadline = Date().addingTimeInterval(timeout)
        var lines: [(time: Date, text: String)] = []
        repeat {
            let output = try await CommandRunner.run(command.map(shellQuote).joined(separator: " "), timeout: 60).output
            lines = output.split(separator: "\n").compactMap { line in
                guard line.count > 23, let time = millisecond.date(from: String(line.prefix(23))), time >= start,
                      line.contains("SpringBoard[") else { return nil }
                return (time, String(line))
            }
            if matches(lines) { return lines }
            try await Task.sleep(nanoseconds: 500_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("SpringBoard did not log \(description). Lines since the press:\n"
            + lines.map(\.text).joined(separator: "\n"))
    }

    /// SpringBoard's own state value, read through notifyutil in the simulator.
    func springBoardState(_ name: String) async throws -> Int? {
        let command = ["xcrun", "simctl", "spawn", udid, "notifyutil", "-g", "com.apple.springboard." + name]
        let output = try await CommandRunner.run(command.map(shellQuote).joined(separator: " "), timeout: 15).output
        return output.split(whereSeparator: \.isWhitespace).last.flatMap { Int($0) }
    }

    /// SpringBoard's lock and screen-blank state, read through notifyutil in the simulator.
    /// `axe displays` cannot read a locked ordinary simulator's screen, so it is not used here.
    func waitForSpringBoard(_ name: String, _ expected: Int) async throws {
        let deadline = Date().addingTimeInterval(15)
        var last: Int?
        repeat {
            last = try await springBoardState(name)
            if last == expected { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("SpringBoard \(name) did not become \(expected). Last read: \(String(describing: last))")
    }

    private static func launchedPID(_ output: String) -> Int32? {
        output.split(separator: "\n").last.flatMap { line in
            line.split(separator: ":").last.flatMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
        }
    }
}
