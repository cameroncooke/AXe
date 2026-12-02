import Foundation
import Testing

let isPadPlaygroundE2EEnabled: Bool = {
    guard isE2EEnabled, !isDuoPlaygroundE2EEnabled, let udid = defaultSimulatorUDID else { return false }
    let list = Process()
    list.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    list.arguments = ["simctl", "list", "devices", "-j"]
    let pipe = Pipe()
    list.standardOutput = pipe
    list.standardError = FileHandle.nullDevice
    guard (try? list.run()) != nil else { return false }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    list.waitUntilExit()
    struct Inventory: Decodable {
        struct Device: Decodable { let udid: String; let deviceTypeIdentifier: String? }
        let devices: [String: [Device]]
    }
    let devices = (try? JSONDecoder().decode(Inventory.self, from: data))?.devices.values.flatMap { $0 } ?? []
    return devices.first { $0.udid == udid }?.deviceTypeIdentifier?.contains("iPad") == true
}()

/// An iPad's apps are windows. One case walks the whole sequence, because each step starts from the
/// layout the one before left, and it ends with the Playground filling the screen again: iPadOS keeps
/// a window's place for the app's next launch, and every other iPad group expects the whole screen.
@Suite("Playground iPad Window E2E", .serialized, .enabled(if: isPadPlaygroundE2EEnabled))
struct PlaygroundPadWindowTests {
    @Test("Tile two windows, read and tap each where it is, swap them and fill the screen again")
    func tileReadSwapAndFill() async throws {
        let session = try SplitViewSession()
        let pid = try await session.app.open("duo-controls", readyID: "feature.tap")
        let documents = try await PlaygroundDocumentReader<PlaygroundControlsDocument>(
            udid: session.app.udid, pid: pid, fileName: "state.json")
        let none = SplitViewReceipt(split: false, pinned: false, left: nil, right: nil)
        try #require(try await session.splitView(["status"]) == none, "The Playground must start with the whole screen.")
        let whole = try #require(try await session.roots().first?.frame)
        #expect(try await session.refusal(["pin"]) == "splitViewUnavailable")
        #expect(try await session.refusal(["swap"]) == "splitViewUnavailable")

        do {
            // The window slides off the left side and the home screen shows, for choosing the second app.
            let tiled = try await session.splitView(["left"])
            #expect(tiled == SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: nil))
            #expect(try await session.roots().first?.label != SplitViewSession.playground,
                "The tree still names the app that is set aside.")

            try await session.launch("com.apple.Preferences", terminatingFirst: true)
            let roots = try await session.bothApplications()
            let pair = SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: SplitViewSession.settings)
            #expect(try await session.splitView(["status"]) == pair)

            // Each application's frame is its window, and its controls are inside it.
            func window(_ name: String, in roots: [UIElement]) throws -> UIElement.Frame {
                try #require(roots.first { $0.label == name }?.frame)
            }
            let left = try window(SplitViewSession.playground, in: roots), right = try window(SplitViewSession.settings, in: roots)
            #expect(left.x < 1 && left.width < whole.width * 0.6 && right.x >= left.x + left.width)
            try await tapCounter(session, documents, in: roots, inside: left)

            // In the right half the app's own frames start 415 points to the left of where they are.
            let swapped = try await session.splitView(["swap"])
            #expect(swapped.left == SplitViewSession.settings && swapped.right == SplitViewSession.playground)
            let after = try await session.bothApplications()
            let moved = try window(SplitViewSession.playground, in: after)
            #expect(moved.x > whole.width * 0.4)
            try await tapCounter(session, documents, in: after, inside: moved)
        } catch {
            try? await restore(session, whole: whole)
            throw error
        }
        try await restore(session, whole: whole)
        #expect(try await session.splitView(["status"]) == none)
    }

    @Test("In landscape the same reads, taps and tiling work, and the iPad is left upright")
    func landscape() async throws {
        let session = try SplitViewSession()
        let pid = try await session.app.open("duo-controls", readyID: "feature.tap")
        let documents = try await PlaygroundDocumentReader<PlaygroundControlsDocument>(
            udid: session.app.udid, pid: pid, fileName: "state.json")
        let none = SplitViewReceipt(split: false, pinned: false, left: nil, right: nil)
        try #require(try await session.splitView(["status"]) == none, "The Playground must start with the whole screen.")
        let upright = try #require(try await session.roots().first?.frame)
        try #require(upright.height > upright.width, "The iPad must start upright.")
        _ = try await session.app.run(["rotate", "left"])
        do {
            // Turned, the screen is as wide as it was tall. iPadOS may give the app a window of its own
            // there; wherever it is, its controls are inside it and a tap by ID and a point lookup find them.
            var roots = try await session.roots()
            var window = try #require(roots.first { $0.label == SplitViewSession.playground }?.frame)
            #expect(window.width > window.height && window.x + window.width <= upright.height + 1)
            try await tapCounter(session, documents, in: roots, inside: window)

            // Make it the only window, then tile it and Settings side by side.
            if try await session.roots().count > 1 || window.width < upright.height - 1 {
                _ = try await CommandRunner.run("xcrun simctl terminate \(session.app.udid) com.apple.Preferences", allowFailure: true, timeout: 30)
            }
            let tiled = try await session.splitView(["left"])
            #expect(tiled == SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: nil))
            try await session.launch("com.apple.Preferences", terminatingFirst: true)
            roots = try await session.bothApplications()
            window = try #require(roots.first { $0.label == SplitViewSession.playground }?.frame)
            let settings = try #require(roots.first { $0.label == SplitViewSession.settings }?.frame)
            #expect(window.x < 1 && settings.x >= window.x + window.width && settings.x + settings.width <= upright.height + 1)
            try await tapCounter(session, documents, in: roots, inside: window)

            let swapped = try await session.splitView(["swap"])
            #expect(swapped.left == SplitViewSession.settings && swapped.right == SplitViewSession.playground)
            let after = try await session.bothApplications()
            let moved = try #require(after.first { $0.label == SplitViewSession.playground }?.frame)
            #expect(moved.x > upright.height * 0.4)
            try await tapCounter(session, documents, in: after, inside: moved)
        } catch {
            try? await uprightAgain(session, whole: upright)
            throw error
        }
        try await uprightAgain(session, whole: upright)
        #expect(try await session.splitView(["status"]) == none)
    }

    /// A tap by ID on the Playground's counter lands, its frame is inside `window`, and a point lookup at
    /// its centre finds it, reported at the same place.
    private func tapCounter(_ session: SplitViewSession, _ documents: PlaygroundDocumentReader<PlaygroundControlsDocument>,
                            in roots: [UIElement], inside window: UIElement.Frame) async throws {
        let frame = try #require(try session.element("feature.tap", in: roots).frame)
        #expect(frame.x >= window.x && frame.x + frame.width <= window.x + window.width + 1)
        let before = try documents.read()
        _ = try await session.app.run(["tap", "--id", "feature.tap"])
        _ = try await documents.waitFor("a tap on the counter where the tree puts it") {
            $0.count("tap") == before.count("tap") + 1 && $0.activeWindowTouches == 0
        }
        let lookup = try await session.app.run(["describe-ui", "--point", "\(frame.x + frame.width / 2),\(frame.y + frame.height / 2)"])
        let found = try #require(try UIStateParser.parseDescribeUIRoots(lookup.output).first)
        #expect(found.identifier == "feature.tap" && abs((found.frame?.x ?? -1) - frame.x) < 1)
    }

    /// Fills the landscape screen with the Playground, closes Settings and turns the iPad upright.
    private func uprightAgain(_ session: SplitViewSession, whole: UIElement.Frame) async throws {
        let state = try await session.splitView(["status"])
        if state.split {
            _ = try await session.splitView(["full", state.right == SplitViewSession.playground ? "right" : "left"])
        }
        _ = try await CommandRunner.run("xcrun simctl terminate \(session.app.udid) com.apple.Preferences", allowFailure: true, timeout: 30)
        _ = try await session.app.run(["rotate", "right"])
        let frame = try #require(try await session.roots().first { $0.label == SplitViewSession.playground }?.frame)
        try #require(frame.width >= whole.width - 1 && frame.height >= whole.height - 1,
            "The Playground was left in a window \(frame.width) by \(frame.height).")
    }

    /// Gives the Playground the whole screen again, whichever half it is in, and closes Settings.
    private func restore(_ session: SplitViewSession, whole: UIElement.Frame) async throws {
        let state = try await session.splitView(["status"])
        if state.split {
            _ = try await session.splitView(["full", state.right == SplitViewSession.playground ? "right" : "left"])
        }
        _ = try await CommandRunner.run("xcrun simctl terminate \(session.app.udid) com.apple.Preferences", allowFailure: true, timeout: 30)
        let frame = try #require(try await session.roots().first { $0.label == SplitViewSession.playground }?.frame)
        try #require(frame.width >= whole.width - 1, "The Playground was left in a window \(frame.width) points wide.")
    }
}
