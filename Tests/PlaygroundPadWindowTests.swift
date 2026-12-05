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
        let pid = try await openOnWholeScreen(session)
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

            let roots = try await openSettingsBeside(session)

            // Each application's frame is its window, and its controls are inside it.
            func window(_ name: String, in roots: [UIElement]) throws -> UIElement.Frame {
                try #require(roots.first { $0.label == name }?.frame)
            }
            let left = try window(SplitViewSession.playground, in: roots), right = try window(SplitViewSession.settings, in: roots)
            #expect(left.x < 1 && left.width < whole.width * 0.6 && right.x >= left.x + left.width)
            try await tapCounter(session, documents, in: roots, inside: left)
            try await setSlider(session, documents, pid: pid)

            // In the right half the app's own frames start 415 points to the left of where they are.
            let swapped = try await session.splitView(["swap"])
            #expect(swapped.left == SplitViewSession.settings && swapped.right == SplitViewSession.playground)
            let after = try await session.bothApplications()
            let moved = try window(SplitViewSession.playground, in: after)
            #expect(moved.x > whole.width * 0.4)
            try await tapCounter(session, documents, in: after, inside: moved)
            // The right window's app is not the frontmost one; agent mode reaches it by its process.
            #expect(try await session.capture().pid != pid)
            try await setSlider(session, documents, pid: pid)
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
        let pid = try await openOnWholeScreen(session)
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
            roots = try await openSettingsBeside(session)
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

    /// `slider` sets the Playground's slider in the window it is in, plain and in agent mode: an end of
    /// the range, and values between. The slider in a tiled window is 357 points at 2 pixels to a
    /// point, so its values are 100/714 apart and 75 is half a step from the nearest; the app's own
    /// record must be within that half step.
    private func setSlider(_ session: SplitViewSession, _ documents: PlaygroundDocumentReader<PlaygroundControlsDocument>,
                           pid: Int32) async throws {
        func check(_ name: String, _ target: Double, _ send: () async throws -> Void) async throws {
            try await send()
            _ = try await documents.waitFor("slider \(name) in its window") { abs($0.slider - target) <= 0.08 && $0.activeWindowTouches == 0 }
        }
        try await check("to a value", 75) { _ = try await session.app.run(["slider", "--id", "feature.slider", "--value", "75"]) }
        try await check("to its maximum", 100) { _ = try await session.app.run(["slider", "--id", "feature.slider", "--value", "100"]) }
        for (name, command, target) in [("--ref --value", ["--value", "25"], 25.0), ("--ref --endpoint", ["--endpoint", "minimum"], 0.0)] {
            try await check(name, target) {
                let shot = try await session.capture(pid: pid)
                #expect(shot.pid == pid)
                _ = try await session.agent(["slider"] + command + ["--expected-pid", String(pid), "--snapshot-id", shot.snapshotID,
                                                                    "--ref", try shot.ref("Horizontal value", action: "sliderEndpoint")])
            }
        }
    }

    /// Fills the landscape screen with the Playground, closes Settings and turns the iPad upright.
    private func uprightAgain(_ session: SplitViewSession, whole: UIElement.Frame) async throws {
        try await fillWithPlayground(session)
        _ = try await session.app.run(["rotate", "right"])
        let frame = try #require(try await session.roots().first { $0.label == SplitViewSession.playground }?.frame)
        try #require(frame.width >= whole.width - 1 && frame.height >= whole.height - 1,
            "The Playground was left in a window \(frame.width) by \(frame.height).")
    }

    /// Gives the Playground the whole screen again, whichever half it is in, and closes Settings.
    private func restore(_ session: SplitViewSession, whole: UIElement.Frame) async throws {
        try await fillWithPlayground(session)
        let frame = try #require(try await session.roots().first { $0.label == SplitViewSession.playground }?.frame)
        try #require(frame.width >= whole.width - 1, "The Playground was left in a window \(frame.width) points wide.")
    }

    /// Opens Settings beside the Playground, which is tiled on the left, and returns both applications.
    ///
    /// iPadOS keeps a window's place after its app is terminated, and the app comes back there at its
    /// next launch. Measured on the iPad Air simulator (iOS 27.3): after a run that ended with Settings
    /// in the left half, SpringBoard still listed a Settings card over that half, and a launched
    /// Settings came back on top of the tiled Playground (`Settings | home screen`) instead of joining
    /// the free half. Snapped to the right it sits beside the Playground, as a window opened for the
    /// first time does by itself.
    private func openSettingsBeside(_ session: SplitViewSession) async throws -> [UIElement] {
        try await session.launch("com.apple.Preferences", terminatingFirst: true)
        let pair = SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: SplitViewSession.settings)
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var state = try await session.splitView(["status"])
        while state != pair, ProcessInfo.processInfo.systemUptime < deadline {
            if state.left == SplitViewSession.settings, state.right == nil {
                state = try await session.splitView(["right"])
            } else {
                try await Task.sleep(nanoseconds: 300_000_000)
                state = try await session.splitView(["status"])
            }
        }
        try #require(state == pair, "Settings did not come up beside the Playground: \(state)")
        return try await session.bothApplications()
    }

    /// Gives the Playground the whole screen again, whichever half it is in, and closes Settings.
    ///
    /// The Playground is filled while Settings is still beside it: measured on the iPad Air simulator
    /// (iOS 27.3), Fill from a pair gives the whole screen, 820 by 1180 points, and Fill from a window
    /// tiled beside the home screen gives a window 820 by 1057. Where Settings covers the Playground's
    /// window the screen shows Settings alone, so there Settings is closed first.
    /// Opens the Controls page with the Playground on the whole screen, upright. A case that failed part
    /// way can leave the iPad turned, or the Playground tiled, and its restore may fail with it; iPadOS
    /// also keeps a window's place for the app's next launch, so a relaunch can bring the tile back. The
    /// page is opened first and the layout put right after, so a failure is reported once, by the case
    /// that met it, and not again by the next case's start check.
    private func openOnWholeScreen(_ session: SplitViewSession) async throws -> Int32 {
        for _ in 0..<2 {
            let output = try await session.app.run(["--output", "json", "displays"]).output
            guard output.contains("\"orientation\":\"landscape\"") else { break }
            _ = try await session.app.run(["rotate", "right"])
        }
        let pid = try await session.app.open("controls", readyID: "feature.tap")
        if try await session.splitView(["status"]).split { try await fillWithPlayground(session) }
        return pid
    }

    private func fillWithPlayground(_ session: SplitViewSession) async throws {
        func closeSettings() async throws {
            _ = try await CommandRunner.run("xcrun simctl terminate \(session.app.udid) com.apple.Preferences", allowFailure: true, timeout: 30)
        }
        var state = try await session.splitView(["status"])
        if state.split, state.left != SplitViewSession.playground, state.right != SplitViewSession.playground {
            try await closeSettings()
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            repeat {
                try await Task.sleep(nanoseconds: 300_000_000)
                state = try await session.splitView(["status"])
            } while (state.left == SplitViewSession.settings || state.right == SplitViewSession.settings)
                && ProcessInfo.processInfo.systemUptime < deadline
        }
        if state.split {
            _ = try await session.splitView(["full", state.right == SplitViewSession.playground ? "right" : "left"])
        }
        try await closeSettings()
    }
}
