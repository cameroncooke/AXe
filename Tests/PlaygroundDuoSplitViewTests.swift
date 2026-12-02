import Foundation
import Testing

/// What `axe --output json split-view <action>` prints.
struct SplitViewReceipt: Decodable, Equatable {
    let split: Bool
    let pinned: Bool
    let left: String?
    let right: String?
}

/// The public `split-view` command and the plain commands the checks use beside it.
struct SplitViewSession {
    static let playground = "AxePlayground"
    static let settings = "Settings"
    let app: AgentPlaygroundSession

    init() throws { app = try AgentPlaygroundSession() }

    func splitView(_ arguments: [String]) async throws -> SplitViewReceipt {
        let output = try await app.run(["--output", "json", "split-view"] + arguments)
        struct Envelope: Decodable {
            struct Payload: Decodable { let result: SplitViewReceipt }
            let didError: Bool
            let data: Payload
        }
        let line = output.output.split(separator: "\n").last { $0.hasPrefix("{") } ?? ""
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(line.utf8))
        try #require(!envelope.didError, "split-view \(arguments) failed: \(output.output)")
        return envelope.data.result
    }

    /// The error code a refused `split-view` action reports.
    func refusal(_ arguments: [String]) async throws -> String {
        let output = try await app.run(["--output", "json", "split-view"] + arguments, allowFailure: true)
        struct Envelope: Decodable {
            struct Failure: Decodable { let code: String }
            let didError: Bool
            let error: Failure?
        }
        let line = output.output.split(separator: "\n").last { $0.hasPrefix("{") } ?? ""
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(line.utf8))
        try #require(envelope.didError && output.exitCode != 0, "split-view \(arguments) was not refused: \(output.output)")
        return try #require(envelope.error?.code)
    }

    /// One app on the whole screen: leave any split view an earlier check left behind.
    func leaveSplitView() async throws {
        let state = try await splitView(["status"])
        guard state.split else { return }
        let side = state.left == Self.playground || state.right == nil ? "left" : "right"
        let after = try await splitView(["full", side])
        try #require(!after.split)
    }

    func launch(_ bundle: String, terminatingFirst: Bool = false) async throws {
        if terminatingFirst {
            _ = try await CommandRunner.run("xcrun simctl terminate \(app.udid) \(bundle)", allowFailure: true, timeout: 30)
        }
        _ = try await CommandRunner.run("xcrun simctl launch \(app.udid) \(bundle)", timeout: 30)
    }

    func roots() async throws -> [UIElement] {
        try UIStateParser.parseDescribeUIRoots(try await app.run(["describe-ui"]).output)
    }

    /// Reads the tree until both apps are in it; the second one fills in a moment after it opens.
    func bothApplications(timeout: TimeInterval = 15) async throws -> [UIElement] {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var last: [UIElement] = []
        repeat {
            last = try await roots()
            if last.count == 2, last.allSatisfy({ $0.type == "Application" && $0.children?.isEmpty == false }) { return last }
            try await Task.sleep(nanoseconds: 300_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw TestError.unexpectedState("The tree did not hold two applications: \(last.map { $0.label ?? "?" })")
    }

    func element(_ identifier: String, in roots: [UIElement]) throws -> UIElement {
        try #require(roots.lazy.compactMap { UIStateParser.findElement(in: $0, withIdentifier: identifier) }.first,
            "No element \(identifier) in the tree.")
    }

    /// One agent command's reply in the compact form an agent reads.
    func agent(_ arguments: [String], allowFailure: Bool = false) async throws -> AgentReply {
        let output = try await app.run(arguments + ["--agent", "--view", "reading"], allowFailure: allowFailure)
        let line = output.output.split(separator: "\n").last { $0.hasPrefix("{") } ?? ""
        let reply = try JSONDecoder().decode(AgentReply.self, from: Data(line.utf8))
        if !allowFailure { try #require(!reply.didError, "\(arguments) failed: \(reply.error?.code ?? output.output)") }
        return reply
    }

    /// A capture of the app that is frontmost, or of the one with this process.
    func capture(pid: Int32? = nil) async throws -> AgentReply.Capture {
        try #require(try await agent(["describe-ui"] + (pid.map { ["--expected-pid", String($0)] } ?? [])).data.capture)
    }
}

/// The compact reply of an agent command, as far as the split-view checks read it.
struct AgentReply: Decodable {
    struct Half: Decodable, Equatable {
        let pid: Int32
        let name: String?
        let home: Bool?
    }
    struct SplitView: Decodable, Equatable {
        let left: Half
        let right: Half
    }
    struct Capture: Decodable {
        let snapshotID: String
        let pid: Int32
        let rows: [String]
        let splitView: SplitView?

        /// The ref of the row with this label, and with this action when one is named.
        func ref(_ label: String, action: String? = nil) throws -> String {
            for row in rows {
                let fields = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 4, fields[3] == label else { continue }
                if let action, !fields[1].split(separator: ",").map(String.init).contains(action) { continue }
                return fields[0]
            }
            throw TestError.unexpectedState("No row labelled \(label) in \(rows.count) rows.")
        }
    }
    struct Payload: Decodable { let capture: Capture? }
    struct Failure: Decodable { let code: String }
    let didError: Bool
    let data: Payload
    let error: Failure?
}

/// Split view on the Duo's inner screen: the command, the read of both apps, and input in each half.
/// Every case sets its own layout up and leaves one app on the whole screen.
@Suite("Playground Duo Split View E2E", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoSplitViewTests {
    /// The inner screen is 951 points wide in landscape; the bar between the halves is at its middle.
    private static let middle = 475.5

    @Test("gesture swipe-from-bottom-edge is the home gesture on each screen", arguments: [DuoControlsPosition.outer0, .inner90])
    func homeGesture(position: DuoControlsPosition) async throws {
        try await withDuoPlaygroundScreen(pose: position.pose, rotation: position.rotation) {
            let session = try SplitViewSession()
            _ = try await session.app.open("duo-controls", readyID: "feature.tap")
            if position.pose == .open { try await session.leaveSplitView() }
            #expect(try await session.roots().first?.label == SplitViewSession.playground)
            _ = try await session.app.run(["gesture", "swipe-from-bottom-edge"])
            // The home screen's tree is SpringBoard's, which has no name.
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            var front: String?
            repeat {
                try await Task.sleep(nanoseconds: 300_000_000)
                front = try await session.roots().first?.label
            } while front == SplitViewSession.playground && ProcessInfo.processInfo.systemUptime < deadline
            #expect(front != SplitViewSession.playground, "The app stayed on screen after the home gesture.")
        }
    }

    @Test("split-view enters, reports, swaps, pins and leaves")
    func commands() async throws {
        try await withDuoPlaygroundScreen(pose: .open, rotation: 90) {
            let session = try SplitViewSession()
            _ = try await session.app.open("duo-controls", readyID: "feature.tap")
            try await session.leaveSplitView()
            #expect(try await session.refusal(["swap"]) == "splitViewUnavailable")

            let entered = try await session.splitView(["left"])
            #expect(entered == SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: nil))
            #expect(try await session.refusal(["left"]) == "splitViewUnavailable")
            #expect(try await session.refusal(["pin"]) == "splitViewUnavailable")

            try await session.launch("com.apple.Preferences")
            _ = try await session.bothApplications()
            let pair = SplitViewReceipt(split: true, pinned: false, left: SplitViewSession.playground, right: SplitViewSession.settings)
            #expect(try await session.splitView(["status"]) == pair)

            let swapped = try await session.splitView(["swap"])
            #expect(swapped.left == SplitViewSession.settings && swapped.right == SplitViewSession.playground)
            #expect(try await session.splitView(["swap"]) == pair)

            #expect(try await session.splitView(["pin"]).pinned)
            #expect(try await session.splitView(["pin"]).pinned, "Pinning what is pinned changes nothing.")
            #expect(try await session.splitView(["unpin"]) == pair)

            let home = try await session.splitView(["home", "right"])
            #expect(home.split && home.left == SplitViewSession.playground && home.right == nil)
            #expect(try await session.splitView(["full", "left"]) == SplitViewReceipt(split: false, pinned: false, left: nil, right: nil))
            #expect(try await session.roots().count == 1)
        }
    }

    @Test("describe-ui lists both apps where they are on screen")
    func readsBothApps() async throws {
        try await withDuoPlaygroundScreen(pose: .open, rotation: 90) {
            let session = try SplitViewSession()
            _ = try await session.app.open("duo-controls", readyID: "feature.tap")
            try await session.leaveSplitView()
            _ = try await session.splitView(["left"])
            try await session.launch("com.apple.Preferences")
            let roots = try await session.bothApplications()
            #expect(roots.map(\.label) == [SplitViewSession.playground, SplitViewSession.settings])

            // The left app's controls are in the left half and the right app's in the right half.
            let tap = try #require(try session.element("feature.tap", in: roots).frame)
            #expect(tap.x >= 0 && tap.x + tap.width <= Self.middle)
            // Named elements; Settings also has unnamed groups that reach 20 points past its own half on
            // both sides.
            var settingsFrames: [UIElement.Frame] = []
            func collect(_ element: UIElement) {
                if element.label?.isEmpty == false, let frame = element.frame, frame.width > 0, frame.height > 0 {
                    settingsFrames.append(frame)
                }
                element.children?.forEach(collect)
            }
            roots[1].children?.forEach(collect)
            try #require(settingsFrames.count > 10)
            #expect(settingsFrames.allSatisfy { $0.x >= Self.middle }, "A named element of the right half is left of the bar.")

            // A point lookup in the right half finds an element there, reported where it is.
            let point = try #require(settingsFrames.first { $0.width < 400 && $0.height < 100 })
            let lookup = try await session.app.run(["describe-ui", "--point", "\(point.x + point.width / 2),\(point.y + point.height / 2)"])
            let found = try #require(try UIStateParser.parseDescribeUIRoots(lookup.output).first?.frame)
            #expect(found.x >= Self.middle)

            _ = try await session.splitView(["full", "left"])
        }
    }

    @Test("Plain input reaches the app in each half", arguments: ["left", "right"])
    func input(side: String) async throws {
        try await withDuoPlaygroundScreen(pose: .open, rotation: 90) {
            let session = try SplitViewSession()
            let pid = try await session.app.open("duo-controls", readyID: "feature.tap")
            try await session.leaveSplitView()
            let entered = try await session.splitView([side])
            #expect(side == "left" ? entered.left == SplitViewSession.playground : entered.right == SplitViewSession.playground)
            try await session.launch("com.apple.Preferences")
            let roots = try await session.bothApplications()
            let documents = try await PlaygroundDocumentReader<PlaygroundControlsDocument>(
                udid: session.app.udid, pid: pid, fileName: "state.json")

            let tap = try #require(try session.element("feature.tap", in: roots).frame)
            let pad = try #require(try session.element("feature.pad", in: roots).frame)
            #expect(side == "left" ? tap.x + tap.width <= Self.middle : tap.x >= Self.middle)
            let centre = (x: pad.x + pad.width / 2, y: pad.y + pad.height / 2)

            func check(_ name: String, _ arguments: [String], _ passed: @escaping (PlaygroundControlsDocument, PlaygroundControlsDocument) -> Bool) async throws {
                let before = try documents.read()
                _ = try await session.app.run(arguments)
                _ = try await documents.waitFor("\(name) in the \(side) half") { passed(before, $0) && $0.activeWindowTouches == 0 }
            }
            try await check("tap --id", ["tap", "--id", "feature.tap"]) { $1.count("tap") == $0.count("tap") + 1 }
            try await check("tap --label", ["tap", "--label", "Tap counter"]) { $1.count("tap") == $0.count("tap") + 1 }
            try await check("tap -x -y", ["tap", "-x", String(tap.x + tap.width / 2), "-y", String(tap.y + tap.height / 2)]) {
                $1.count("tap") == $0.count("tap") + 1
            }
            try await check("touch hold", ["touch", "-x", String(centre.x), "-y", String(centre.y), "--down", "--up", "--delay", "0.7"]) {
                $1.count("longPress") == $0.count("longPress") + 1
            }
            try await check("gesture double-tap", ["gesture", "double-tap", "-x", String(centre.x), "-y", String(centre.y)]) {
                $1.count("doubleTap") == $0.count("doubleTap") + 1
            }
            for verb in ["swipe", "drag"] {
                try await check(verb, [verb, "--start-x", String(centre.x - 80), "--start-y", String(centre.y),
                                       "--end-x", String(centre.x + 80), "--end-y", String(centre.y)]) {
                    $1.count("pan") == $0.count("pan") + 1 && $1.panX > 120 && abs($1.panY) <= 3
                }
            }
            try await check("draw", ["draw", "\(centre.x - 80),\(centre.y - 30)", "\(centre.x + 80),\(centre.y - 30)",
                                     "\(centre.x + 80),\(centre.y + 30)"]) {
                $1.count("pan") == $0.count("pan") + 1 && $1.panX > 120 && $1.panY > 40
            }
            try await check("gesture pinch", ["gesture", "pinch", "-x", String(centre.x), "-y", String(centre.y),
                                              "--radius", "30", "--scale", "1.6"]) { $1.pinchScale > 1.2 && $1.pinchScale != $0.pinchScale }
            try await check("tap --id on a switch", ["tap", "--id", "feature.switch"]) { $1.switchOn != $0.switchOn }
            try await check("scroll inside the page", ["gesture", "scroll-up", "--inside-id", "feature.mainScroll", "--distance", "0.2"]) {
                $1.pageOffsetY > $0.pageOffsetY + 20
            }
            try await check("show the text field", ["tap", "--id", "feature.showText"]) { _, _ in true }
            try await check("tap --id on a text field", ["tap", "--id", "feature.text"]) { $1.textFocused }
            try await check("type", ["type", "Duo split 27"]) { $1.text == "Duo split 27" }
            try await check("key", ["key", "42"]) { $1.text == "Duo split 2" }
            try await check("key-sequence", ["key-sequence", "--keycodes", "4,5,6"]) { $1.text == "Duo split 2abc" }
            try await check("dismiss the keyboard", ["tap", "--id", "feature.dismissKeyboard"]) { !$1.textFocused }

            // The slider's route keeps to the slider's own app, whichever half it is in: a value between
            // the ends, which a held contact sets, and an end, which the slider's own actions reach.
            try await check("show the pad", ["tap", "--id", "feature.showPad"]) { _, _ in true }
            try await check("slider to a value", ["slider", "--id", "feature.slider", "--value", "75"]) { abs($1.slider - 75) <= 0.1 }
            try await check("slider to its maximum", ["slider", "--id", "feature.slider", "--value", "100"]) { $1.slider >= 99.9 }
            try await check("slider from its maximum", ["slider", "--id", "feature.slider", "--value", "30"]) { abs($1.slider - 30) <= 0.1 }

            let after = try await session.splitView(["full", side])
            #expect(!after.split)
        }
    }

    @Test("Agent mode reads and acts on the app in each half", arguments: ["left", "right"])
    func agent(side: String) async throws {
        try await withDuoPlaygroundScreen(pose: .open, rotation: 90) {
            let session = try SplitViewSession()
            let pid = try await session.app.open("duo-controls", readyID: "feature.tap")
            try await session.leaveSplitView()
            _ = try await session.splitView([side])

            // With the home screen in the other half the app is frontmost wherever it is, and the capture
            // says which half holds what.
            let alone = try await session.capture()
            #expect(alone.pid == pid)
            let halves = try #require(alone.splitView)
            let (own, other) = side == "left" ? (halves.left, halves.right) : (halves.right, halves.left)
            #expect(own == .init(pid: pid, name: SplitViewSession.playground, home: nil))
            #expect(other.home == true && other.name == nil)

            try await session.launch("com.apple.Preferences")
            _ = try await session.bothApplications()
            // A capture that names no app holds the left half's; either half's app is read by its process.
            let unnamed = try await session.capture()
            let split = try #require(unnamed.splitView)
            #expect(split.left.name == (side == "left" ? SplitViewSession.playground : SplitViewSession.settings))
            #expect(split.right.name == (side == "left" ? SplitViewSession.settings : SplitViewSession.playground))
            #expect(unnamed.pid == split.left.pid)
            let settingsPID = side == "left" ? split.right.pid : split.left.pid
            let settings = try await session.capture(pid: settingsPID)
            #expect(settings.pid == settingsPID && settings.splitView == split)
            #expect(settings.rows.count > 5 && !settings.rows.contains { $0.contains("|Tap counter|") })

            let documents = try await PlaygroundDocumentReader<PlaygroundControlsDocument>(
                udid: session.app.udid, pid: pid, fileName: "state.json")
            let owner = ["--expected-pid", String(pid)]
            /// An agent action on the row with this label, from a capture made now, proved by the app's record.
            func check(_ name: String, _ command: [String], on label: String?, action: String? = nil,
                       _ passed: @escaping (PlaygroundControlsDocument, PlaygroundControlsDocument) -> Bool) async throws {
                let before = try documents.read()
                var arguments = command + owner
                if let label {
                    let shot = try await session.capture(pid: pid)
                    #expect(shot.pid == pid)
                    arguments += ["--snapshot-id", shot.snapshotID, "--ref", try shot.ref(label, action: action)]
                }
                _ = try await session.agent(arguments)
                _ = try await documents.waitFor("agent \(name) in the \(side) half") { passed(before, $0) && $0.activeWindowTouches == 0 }
            }
            try await check("tap --ref", ["tap"], on: "Tap counter") { $1.count("tap") == $0.count("tap") + 1 }
            try await check("tap --id", ["tap", "--id", "feature.tap"], on: nil) { $1.count("tap") == $0.count("tap") + 1 }
            try await check("tap --ref on a switch", ["tap"], on: "Switch control", action: "tap") { $1.switchOn != $0.switchOn }
            try await check("tap --semantic-press", ["tap", "--semantic-press", "--id", "feature.switch"], on: nil) { $1.switchOn != $0.switchOn }
            try await check("swipe --ref", ["swipe", "--direction", "up", "--distance", "0.3"], on: "feature.mainScroll", action: "swipe") {
                $1.pageOffsetY > $0.pageOffsetY + 20
            }
            try await check("touch --ref", ["touch", "--down", "--up", "--delay", "0.7"], on: "Gesture pad") {
                $1.count("longPress") == $0.count("longPress") + 1
            }
            try await check("gesture pinch --ref", ["gesture", "pinch", "--radius", "24", "--scale", "1.5"], on: "Gesture pad") {
                $1.pinchScale > 1.2 && $1.pinchScale != $0.pinchScale
            }
            try await check("show the text field", ["tap"], on: "Show text") { _, _ in true }
            try await check("type --focus --ref", ["type", "Duo agent 27", "--focus"], on: "Text entry", action: "tap") {
                $1.text == "Duo agent 27"
            }
            try await check("key --ref", ["key", "42"], on: "Text entry", action: "typeText") { $1.text == "Duo agent 2" }
            try await check("dismiss the keyboard", ["tap"], on: "Dismiss keyboard") { !$1.textFocused }
            try await check("show the pad", ["tap"], on: "Show pad") { _, _ in true }
            try await check("slider --ref --endpoint", ["slider", "--endpoint", "maximum"], on: "Horizontal value", action: "sliderEndpoint") {
                $1.slider >= 99.9
            }
            try await check("slider --ref --value", ["slider", "--value", "25"], on: "Horizontal value", action: "sliderEndpoint") {
                abs($1.slider - 25) <= 0.1
            }

            // A process that is in neither half is refused, and nothing is sent.
            let before = try documents.read()
            let stranger = try await session.agent(["tap", "--id", "feature.tap", "--expected-pid", String(pid + 1)], allowFailure: true)
            #expect(stranger.didError)
            #expect(try documents.read().count("tap") == before.count("tap"))

            let after = try await session.splitView(["full", side])
            #expect(!after.split)
        }
    }
}
