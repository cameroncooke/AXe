import Foundation
import Testing

/// Run this suite by itself: all cases use the same foreground simulator app.
///
/// The German keyboard and the real-list scroll. Finding and tapping, coordinate taps, typing, swipes,
/// drags, switches and the slider are proved once per screen in PlaygroundOrdinaryInputTests and
/// PlaygroundKeyboardTests/editTextWithKeys, and on the Duo by PlaygroundDuoLayoutTests.
@Suite("Playground Core E2E", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundCoreTests {
    @Test("Type on a German simulator keyboard, and with US positions on request")
    func typeOnGermanKeyboard() async throws {
        let app = try CorePlaygroundSession()
        let saved = await app.keyboardSettings()
        do {
            // An app takes the simulator's keyboard when it first types, so set it before the launch.
            try await app.setKeyboardSettings(.init(keyboards: ["de_DE@sw=QWERTZ-German;hw=German"], expanded: true,
                lastUsed: "de_DE@sw=QWERTZ-German;hw=German"))
            _ = try await app.open("text-input", readyID: "text-input-field")
            try await app.run(["tap", "--id", "text-input-field", "--element-type", "TextField"])
            _ = try await app.waitFor("active text input") { state in
                UIStateParser.findElement(in: state) { $0.label?.contains("Typing active") == true } != nil
            }

            // QWERTZ letters, Option-layer symbols, an umlaut and a dead-key character.
            let text = "Grüße @ [yz] é€"
            try await app.run(["type", text])
            try await app.waitForValue("text-input-field", equals: text)

            // US positions on a German keyboard arrive as the German keys in those positions.
            try await app.run(["type", "yz", "--layout", "us"])
            try await app.waitForValue("text-input-field", equals: text + "zy")
        } catch {
            try? await app.setKeyboardSettings(saved)
            throw error
        }
        try await app.setKeyboardSettings(saved)
    }

    @Test("Scroll the real list and select a newly visible row")
    func scrollList() async throws {
        let app = try CorePlaygroundSession()
        let initial = try await app.open("long-scroll-test", readyID: "long-scroll-test-scroll-view")
        let applicationFrame = try app.frame(of: initial)
        let listFrame = try app.frame(of: app.element("long-scroll-test-scroll-view", in: initial))
        let initialRows = app.visibleRows(in: initial, listFrame: listFrame)
        let initialLastRow = try #require(initialRows.max(), "The list has no visible rows before scrolling.")
        var revealedRow: Int?

        for _ in 0..<5 {
            try await app.run([
                "gesture", "scroll-up", "--screen-width", String(applicationFrame.width),
                "--screen-height", String(applicationFrame.height), "--duration", "0.5",
                "--post-delay", "0.4",
            ])
            let state = try await app.waitForRest("the list to stop scrolling") { app.rowFrames(in: $0) }
            let rows = app.visibleRows(in: state, listFrame: listFrame)
            if let row = rows.filter({ $0 > initialLastRow }).min() {
                revealedRow = row
                break
            }
        }

        let row = try #require(revealedRow, "Five scroll commands did not reveal a row after row \(initialLastRow).")
        try await app.run(["tap", "--id", "long-scroll-test-row-\(row)"])
        try await app.waitForValue("long-scroll-test-state", equals: "Row \(row)")
    }

}

struct CorePlaygroundSession {
    private let udid: String
    var simulatorUDID: String { udid }
    private let axePath: String

    init() throws {
        udid = try TestHelpers.requireSimulatorUDID()
        axePath = try TestHelpers.getAxePath()
    }

    @discardableResult
    func run(_ arguments: [String]) async throws -> String {
        let command = ([axePath] + arguments + ["--udid", udid]).map(shellQuote).joined(separator: " ")
        do {
            return try await CommandRunner.run(command, timeout: 30).output
        } catch {
            throw TestError.commandError("\(command)\n\(error)")
        }
    }

    /// The simulator settings that decide its hardware keyboard layout. Nil means not set.
    struct KeyboardSettings {
        var keyboards: [String]?
        var expanded: Bool?
        var lastUsed: String?
    }

    func keyboardSettings() async -> KeyboardSettings {
        func exported(_ domain: String) async -> [String: Any] {
            let command = "xcrun simctl spawn \(shellQuote(udid)) defaults export \(domain) - 2>/dev/null"
            guard let output = try? await CommandRunner.run(command, allowFailure: true, timeout: 30).output,
                  let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) else { return [:] }
            return plist as? [String: Any] ?? [:]
        }
        let global = await exported("-g")
        let keyboard = await exported("com.apple.keyboard.preferences")
        return KeyboardSettings(keyboards: global["AppleKeyboards"] as? [String], expanded: global["AppleKeyboardsExpanded"] as? Bool,
            lastUsed: keyboard["KeyboardLastUsed"] as? String)
    }

    func setKeyboardSettings(_ settings: KeyboardSettings) async throws {
        func defaults(_ arguments: [String]) async throws {
            let command = (["xcrun", "simctl", "spawn", udid, "defaults"] + arguments).map(shellQuote).joined(separator: " ")
            // Deleting a key that is not set fails, and leaves the wanted state.
            _ = try await CommandRunner.run(command, allowFailure: arguments.first == "delete", timeout: 30)
        }
        if let keyboards = settings.keyboards {
            try await defaults(["write", "-g", "AppleKeyboards", "-array"] + keyboards)
        } else {
            try await defaults(["delete", "-g", "AppleKeyboards"])
        }
        if let expanded = settings.expanded {
            try await defaults(["write", "-g", "AppleKeyboardsExpanded", "-bool", expanded ? "YES" : "NO"])
        } else {
            try await defaults(["delete", "-g", "AppleKeyboardsExpanded"])
        }
        if let lastUsed = settings.lastUsed {
            try await defaults(["write", "com.apple.keyboard.preferences", "KeyboardLastUsed", "-string", lastUsed])
        } else {
            try await defaults(["delete", "com.apple.keyboard.preferences", "KeyboardLastUsed"])
        }
    }

    func open(_ screen: String, readyID: String) async throws -> UIElement {
        let arguments = [
            "xcrun", "simctl", "launch", "--terminate-running-process", udid,
            "com.cameroncooke.AxePlayground", "--launch-arg", "screen=\(screen)",
        ]
        _ = try await CommandRunner.run(arguments.map(shellQuote).joined(separator: " "), timeout: 30)
        let ready = try await waitFor("screen \(screen), identifier \(readyID)") { state in
            UIStateParser.findElement(in: state, withIdentifier: readyID) != nil
        }
        guard try await DuoPlaygroundLaunchTarget.prepareIfNeeded() else { return ready }
        return try await waitFor("screen \(screen), identifier \(readyID) after Duo orientation") { state in
            UIStateParser.findElement(in: state, withIdentifier: readyID) != nil
        }
    }

    func state() async throws -> UIElement {
        let output = try await run(["describe-ui"])
        let roots = try UIStateParser.parseDescribeUIRoots(output)
        guard let application = roots.first(where: { $0.type == "Application" && $0.label == "AxePlayground" }) else {
            throw TestError.unexpectedState("No AxePlayground application in describe-ui.\n\(output)")
        }
        return application
    }

    @discardableResult
    func waitFor(_ description: String, matches: (UIElement) -> Bool) async throws -> UIElement {
        let deadline = Date().addingTimeInterval(10)
        var lastObserved = "No app state was read."
        repeat {
            do {
                let current = try await state()
                if matches(current) { return current }
                lastObserved = elements(in: current).map {
                    "\($0.type) id=\($0.identifier ?? "none") label=\($0.label ?? "none") value=\($0.value ?? "none")"
                }.joined(separator: "\n")
            } catch {
                lastObserved = String(describing: error)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("Timed out waiting for \(description).\n\(lastObserved)")
    }

    func waitForValue(_ identifier: String, equals expected: String) async throws {
        _ = try await waitFor("\(identifier)=\(expected)") { value(identifier, in: $0) == expected }
    }

    /// Reads until two consecutive reads, 300 ms apart, give the same signature. A scroll view can
    /// decelerate for seconds after a gesture, and a tap on a moving list stops it instead of
    /// selecting a row, so no fixed pause is enough.
    func waitForRest<Signature: Equatable>(_ description: String,
                                           signature: (UIElement) -> Signature) async throws -> UIElement {
        let deadline = Date().addingTimeInterval(10)
        var previous: Signature?
        var lastObserved = "No app state was read."
        repeat {
            do {
                let current = try await state()
                let value = signature(current)
                if let previous, previous == value { return current }
                previous = value
                lastObserved = String(describing: value)
            } catch {
                previous = nil
                lastObserved = String(describing: error)
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        } while Date() < deadline
        throw TestError.unexpectedState("Timed out waiting for \(description).\n\(lastObserved)")
    }

    func rowFrames(in state: UIElement) -> [String] {
        elements(in: state).compactMap { element in
            guard let identifier = element.identifier, identifier.hasPrefix("long-scroll-test-row-"),
                  let frame = element.frame else { return nil }
            return "\(identifier)@\(frame.y)"
        }
    }

    func element(_ identifier: String, in state: UIElement) throws -> UIElement {
        guard let element = UIStateParser.findElement(in: state, withIdentifier: identifier) else {
            throw TestError.elementNotFound(identifier)
        }
        return element
    }

    func value(_ identifier: String, in state: UIElement) -> String? {
        UIStateParser.findElement(in: state, withIdentifier: identifier)?.value
    }

    func label(_ identifier: String, in state: UIElement) -> String? {
        UIStateParser.findElement(in: state, withIdentifier: identifier)?.label
    }

    func frame(of element: UIElement) throws -> UIElement.Frame {
        guard let frame = element.frame,
              [frame.x, frame.y, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0 else {
            throw TestError.unexpectedState("No valid frame for \(element.identifier ?? element.type).")
        }
        return frame
    }

    func point(in frame: UIElement.Frame, x: Double, y: Double) -> (x: Int, y: Int) {
        (Int((frame.x + frame.width * x).rounded()), Int((frame.y + frame.height * y).rounded()))
    }

    func elements(in root: UIElement) -> [UIElement] {
        [root] + (root.children ?? []).flatMap { elements(in: $0) }
    }

    func visibleRows(in state: UIElement, listFrame: UIElement.Frame) -> [Int] {
        elements(in: state).compactMap { element in
            guard let identifier = element.identifier, identifier.hasPrefix("long-scroll-test-row-"),
                  let row = Int(identifier.dropFirst("long-scroll-test-row-".count)), let frame = element.frame,
                  frame.height > 0, frame.width > 0,
                  frame.y >= listFrame.y + 4, frame.y + frame.height <= listFrame.y + listFrame.height - 4 else { return nil }
            return row
        }
    }

    func coordinate(_ identifier: String, in state: UIElement, isNear expected: (x: Int, y: Int)) -> Bool {
        guard let element = UIStateParser.findElement(in: state, withIdentifier: identifier),
              let coordinates = CoordinateParser.parseNamedCoordinates(from: element.value ?? "")
                ?? CoordinateParser.parseCoordinates(from: element.label ?? "") else { return false }
        return isNear(coordinates, expected)
    }

    func isNear(_ actual: (x: Int, y: Int), _ expected: (x: Int, y: Int)) -> Bool {
        abs(actual.x - expected.x) <= 2 && abs(actual.y - expected.y) <= 2
    }

    func sliderPercent(_ raw: String) -> Double? {
        guard let number = Double(raw.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return raw.contains("%") || number > 1 ? number : number * 100
    }
}
