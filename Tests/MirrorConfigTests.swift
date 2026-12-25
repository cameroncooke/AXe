import Foundation
import Testing
@testable import AXe

@Suite("Mirror configuration and demo rules")
struct MirrorConfigTests {
    private let host = "e2c0ec426e54de19c6db5c74a68871cfec4e7663d9905c0982543a5f2470d7c0"

    @Test("The published record is read as written")
    func parsesPublishedRecord() {
        let config = MirrorConfig.parse("v=1 min=1 demo=\(host) demo-relay=https://eu1.relay.axe-cli.com")
        #expect(config == MirrorConfig(minimumBuild: 1, demoHost: host, demoRelay: "https://eu1.relay.axe-cli.com"))
    }

    @Test("A record with nothing but its version forbids nothing and offers no demo")
    func emptyRecord() {
        #expect(MirrorConfig.parse("v=1") == MirrorConfig.builtIn)
        #expect(MirrorConfig.builtIn.demoHost == nil)
        #expect(MirrorConfig.builtIn.minimumBuild == 0)
    }

    @Test("Unknown words and bad values are skipped, the rest is kept")
    func skipsWhatItDoesNotKnow() {
        let config = MirrorConfig.parse("v=1  future=thing min=abc demo=NOTHEX demo-relay=http://plain.example.com min=7 lonely")
        #expect(config == MirrorConfig(minimumBuild: 7, demoHost: nil, demoRelay: nil))
        #expect(MirrorConfig.parse("v=1 demo=\(host.uppercased())")?.demoHost == nil)
        #expect(MirrorConfig.parse("v=1 demo=\(host.dropLast())")?.demoHost == nil)
    }

    @Test("Other records are not configuration", arguments: ["", "v=2 min=1", "v=spf1 include:example.com ~all", "min=1"])
    func rejects(_ record: String) {
        #expect(MirrorConfig.parse(record) == nil)
    }

    @Test("A list of simulators takes the screen only when the app is choosing or the Mac has let its simulator go")
    func lateList() {
        // Watching a simulator, and a list arrives that answers a refresh made before it was opened.
        #expect(!MirrorViewerRules.listTakesScreen(choosing: false, expected: false, showingSimulator: true))
        // At the list, on a new connection, after another device took the simulator, or with nothing shown.
        #expect(MirrorViewerRules.listTakesScreen(choosing: true, expected: false, showingSimulator: true))
        #expect(MirrorViewerRules.listTakesScreen(choosing: false, expected: true, showingSimulator: true))
        #expect(MirrorViewerRules.listTakesScreen(choosing: false, expected: false, showingSimulator: false))
    }

    @Test("The setup says the network is in the way only when no name could be reached at all")
    func setupHint() {
        // Not trusted yet: the names lead here, and the certificate is refused. Nothing to add to the steps.
        #expect(MirrorViewerRules.setupHint(for: [.serverCertificateUntrusted, .serverCertificateUntrusted, .serverCertificateUntrusted]) == nil)
        #expect(MirrorViewerRules.setupHint(for: [.cannotFindHost, .serverCertificateUntrusted]) == nil)
        #expect(MirrorViewerRules.setupHint(for: []) == nil)
        // A network that will not resolve the names to this device.
        let hint = MirrorViewerRules.setupHint(for: [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost])
        #expect(hint?.contains("network is in the way") == true)
    }

    @Test("A pong with a time that is not a number, or a round trip no connection has, is dropped")
    func pong() throws {
        let good = try #require(MirrorViewerRules.clockSample(sent: 100, hostTime: 203.52, received: 100.04))
        #expect(abs(good.roundTrip - 0.04) < 1e-9 && abs(good.offset - 103.5) < 1e-9)
        #expect(MirrorViewerRules.clockSample(sent: .nan, hostTime: 203.5, received: 100.04) == nil)
        #expect(MirrorViewerRules.clockSample(sent: 100, hostTime: .infinity, received: 100.04) == nil)
        #expect(MirrorViewerRules.clockSample(sent: 100.5, hostTime: 203.5, received: 100.04) == nil)      // answered before it was asked
        #expect(MirrorViewerRules.clockSample(sent: -1e300, hostTime: 203.5, received: 100.04) == nil)
    }

    @Test("Installing a build removes the others the device kept, and only builds")
    func tidiesBuilds() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("axe-cache-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["build-aaa.ipa", "build-bbb.ipa", "build-ccc.ipa", "notes.txt", "other.ipa"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        #expect(MirrorViewerRules.tidyBuilds(keeping: ["bbb", "ccc"], in: folder) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["build-bbb.ipa", "build-ccc.ipa", "notes.txt", "other.ipa"])
    }

    @Test("A fetch carries on from the part an earlier one left, when the whole can be checked at the end")
    func fetchCarriesOn() {
        // A part shorter than the build, of a build with a digest: carry on from its end.
        #expect(MirrorViewerRules.fetchStart(onDisk: 3_000_000, size: 8_000_000, hasDigest: true) == 3_000_000)
        // Nothing there, or an empty file: from the start.
        #expect(MirrorViewerRules.fetchStart(onDisk: nil, size: 8_000_000, hasDigest: true) == 0)
        #expect(MirrorViewerRules.fetchStart(onDisk: 0, size: 8_000_000, hasDigest: true) == 0)
        // As long as the build or longer and still not the build: it is not a part of it.
        #expect(MirrorViewerRules.fetchStart(onDisk: 8_000_000, size: 8_000_000, hasDigest: true) == 0)
        #expect(MirrorViewerRules.fetchStart(onDisk: 9_000_000, size: 8_000_000, hasDigest: true) == 0)
        // No digest to check the whole against, or no size to know a part by: never trusted.
        #expect(MirrorViewerRules.fetchStart(onDisk: 3_000_000, size: 8_000_000, hasDigest: false) == 0)
        #expect(MirrorViewerRules.fetchStart(onDisk: 3_000_000, size: nil, hasDigest: true) == 0)
    }

    @Test("A fetch says how much has come, of how much, how far that is and how fast")
    func fetchProgress() {
        let megabyte = 1_000_000
        let size = MirrorInstallRoom.size
        #expect(MirrorViewerRules.fetchAmount(received: 131 * megabyte, size: 312 * megabyte) == "\(size(131 * megabyte)) of \(size(312 * megabyte))")
        #expect(MirrorViewerRules.fetchAmount(received: 131 * megabyte, size: 0) == size(131 * megabyte))
        #expect(MirrorViewerRules.fetchPace(received: 131 * megabyte, size: 312 * megabyte, rate: 4_200_000, connected: true) == "41% · \(size(4_200_000))/s")
        // No speed yet, and none while the Mac is out of reach.
        #expect(MirrorViewerRules.fetchPace(received: 0, size: 312 * megabyte, rate: nil, connected: true) == "0%")
        #expect(MirrorViewerRules.fetchPace(received: 131 * megabyte, size: 312 * megabyte, rate: 4_200_000, connected: false) == "41% · waiting for the Mac")
        #expect(MirrorViewerRules.fetchPace(received: 131 * megabyte, size: 0, rate: 4_200_000, connected: true) == "\(size(4_200_000))/s")
        // The speed is what came between the oldest and the newest moment kept.
        #expect(MirrorViewerRules.fetchRate([(at: 10, received: 0), (at: 12, received: 8 * megabyte)]) == 4 * megabyte)
        #expect(MirrorViewerRules.fetchRate([(at: 10, received: 0)]) == nil)
        #expect(MirrorViewerRules.fetchRate([(at: 10, received: 0), (at: 10.5, received: megabyte)]) == nil)     // under a second
        #expect(MirrorViewerRules.fetchRate([(at: 10, received: megabyte), (at: 20, received: megabyte)]) == nil) // nothing came
        // A part kept from before is where the count starts, not something that came just now.
        #expect(MirrorViewerRules.fetchRate([(at: 10, received: 200 * megabyte), (at: 12, received: 202 * megabyte)]) == megabyte)
        // Five seconds of moments are kept, and never fewer than two.
        var samples: [(at: Double, received: Int)] = []
        for second in 0...9 { samples = MirrorViewerRules.fetchSamples(samples, adding: (Double(second), second * megabyte)) }
        #expect(samples.first?.at == 4 && samples.last?.at == 9)
        let slow = MirrorViewerRules.fetchSamples([(at: 0, received: 0), (at: 30, received: megabyte)], adding: (60, 2 * megabyte))
        #expect(slow.count == 2 && slow.first?.at == 30)
    }

    @Test("A problem with one build is said on its own screen and its app's list, not on another build's")
    func problemPlace() {
        let build = MirrorBuild(id: "aaa", name: "Example", bundleID: "com.example.app", version: "1.2", build: "7")
        #expect(MirrorViewerRules.problemShows(for: build, build: "aaa", app: nil))
        #expect(!MirrorViewerRules.problemShows(for: build, build: "bbb", app: nil))
        #expect(!MirrorViewerRules.problemShows(for: build, build: "bbb", app: "com.example.app"))    // another build of the same app
        #expect(MirrorViewerRules.problemShows(for: build, build: nil, app: "com.example.app"))
        #expect(!MirrorViewerRules.problemShows(for: build, build: nil, app: "com.example.other"))
        #expect(MirrorViewerRules.problemShows(for: build, build: nil, app: nil))                     // the list of every app
    }

    @Test("A build iOS never fetched is said to be one, with whether iOS never connected or connected and hung up")
    func handOver() {
        // Fetched: iOS asks the person itself, whatever else called.
        #expect(MirrorViewerRules.handOverProblem(fetched: true, hungUp: false) == nil)
        #expect(MirrorViewerRules.handOverProblem(fetched: true, hungUp: true) == nil)
        let never = MirrorViewerRules.handOverProblem(fetched: false, hungUp: false)
        #expect(never?.title == "iOS did not come for the build" && never?.message.contains("never connected") == true)
        let hungUp = MirrorViewerRules.handOverProblem(fetched: false, hungUp: true)
        #expect(hungUp?.title == "iOS would not take the build from this device" && hungUp?.message.contains("Certificate Trust Settings") == true)
        // Long enough for iOS to fetch a manifest from the device itself, short enough to still be watching.
        #expect(MirrorViewerRules.handOverLimit >= 5 && MirrorViewerRules.handOverLimit <= 20)
    }

    @Test("Only a new copy of the installing app itself has to wait for that app's VPN to stop")
    func replacesThisApp() {
        #expect(MirrorViewerRules.replacesThisApp("com.example.mirror", this: "com.example.mirror"))
        #expect(!MirrorViewerRules.replacesThisApp("com.example.game", this: "com.example.mirror"))
        #expect(!MirrorViewerRules.replacesThisApp(nil, this: "com.example.mirror"))
        #expect(!MirrorViewerRules.replacesThisApp("com.example.mirror", this: nil))
    }

    @Test("An install needs room for the fetched copy, iOS's own copy and the app unpacked")
    func installRoom() {
        let megabyte = 1_000_000, gigabyte = 1_000_000_000
        let room = MirrorInstallRoom(package: 100 * megabyte, installed: 300 * megabyte, held: 0, free: 50 * gigabyte)
        #expect(room.toFetch == 100 * megabyte && room.needed == 500 * megabyte && room.leftAfter == 50 * gigabyte - 400 * megabyte)
        #expect(room.verdict(for: "Example 1.2 (7)") == .install)
        // What is already on the device is not fetched again, and is not counted twice.
        var resumed = room
        resumed.held = 60 * megabyte
        #expect(resumed.toFetch == 40 * megabyte && resumed.needed == 440 * megabyte)
        resumed.held = 100 * megabyte
        #expect(resumed.toFetch == 0 && resumed.needed == 400 * megabyte)
        // A Mac that does not say what the app unpacks to: the package's own size is the least it can be.
        let unknown = MirrorInstallRoom(package: 100 * megabyte, installed: nil, held: 0, free: 50 * gigabyte)
        #expect(unknown.unpacked == 100 * megabyte && unknown.needed == 300 * megabyte)
        // A device that does not say how much room it has is not judged by it.
        #expect(MirrorInstallRoom(package: 100 * megabyte, installed: 300 * megabyte, held: 0, free: nil).verdict(for: "Example") == .install)
    }

    @Test("A build there is no room for is refused, with what it needs and what there is")
    func installRefused() throws {
        let megabyte = 1_000_000
        let room = MirrorInstallRoom(package: 100 * megabyte, installed: 300 * megabyte, held: 0, free: 499 * megabyte)
        guard case .refuse(let title, let message) = room.verdict(for: "Example 1.2 (7)") else {
            Issue.record("499 MB free for an install that needs 500 MB was not refused")
            return
        }
        #expect(title == "Not enough storage")
        #expect(message.contains("Example 1.2 (7)") && message.contains(MirrorInstallRoom.size(500 * megabyte)) && message.contains(MirrorInstallRoom.size(499 * megabyte)))
        // Exactly enough is enough, though it is then asked about: nothing would be left.
        var enough = room
        enough.free = 500 * megabyte
        guard case .ask = enough.verdict(for: "Example") else {
            Issue.record("an install that exactly fits was not asked about")
            return
        }
    }

    @Test("A download over 250 MB, or one that leaves under 1 GB, is asked about first")
    func installAsked() throws {
        let megabyte = 1_000_000, gigabyte = 1_000_000_000
        // 250 MB itself is not large; a byte more is.
        #expect(MirrorInstallRoom(package: 250 * megabyte, installed: 600 * megabyte, held: 0, free: 50 * gigabyte).verdict(for: "Example") == .install)
        let large = MirrorInstallRoom(package: 250 * megabyte + 1, installed: 600 * megabyte, held: 0, free: 50 * gigabyte)
        guard case .ask(let title, let message) = large.verdict(for: "Example 1.2 (7)") else {
            Issue.record("a download over 250 MB was not asked about")
            return
        }
        #expect(title == "This is a large download")
        #expect(message.contains("Example 1.2 (7)") && message.contains(MirrorInstallRoom.size(250 * megabyte + 1)) && message.contains(MirrorInstallRoom.size(600 * megabyte)))
        #expect(!message.contains("leaves"))
        // With most of it on the device already, what is left to fetch is what counts.
        var resumed = large
        resumed.held = 200 * megabyte
        #expect(resumed.verdict(for: "Example") == .install)
        resumed.package = 900 * megabyte
        resumed.installed = 2 * gigabyte
        guard case .ask(_, let rest) = resumed.verdict(for: "Example") else {
            Issue.record("700 MB still to fetch was not asked about")
            return
        }
        #expect(rest.contains(MirrorInstallRoom.size(700 * megabyte)) && rest.contains("still to come"))
        // A small build on a nearly full device: 20 MB fetched and 60 MB installed out of 1.05 GB leaves 970 MB.
        let tight = MirrorInstallRoom(package: 20 * megabyte, installed: 60 * megabyte, held: 0, free: 1_050 * megabyte)
        guard case .ask(let tightTitle, let tightMessage) = tight.verdict(for: "Example") else {
            Issue.record("an install that leaves under 1 GB was not asked about")
            return
        }
        #expect(tightTitle == "Storage will be nearly full")
        #expect(tightMessage.contains(MirrorInstallRoom.size(970 * megabyte)) && tightMessage.contains("leaves"))
        // Both at once: the download is the title, and what it leaves is said too.
        let both = MirrorInstallRoom(package: 400 * megabyte, installed: 900 * megabyte, held: 0, free: 2 * gigabyte)
        guard case .ask(let bothTitle, let bothMessage) = both.verdict(for: "Example") else {
            Issue.record("a large download onto a nearly full device was not asked about")
            return
        }
        #expect(bothTitle == "This is a large download" && bothMessage.contains(MirrorInstallRoom.size(700 * megabyte)))
        // A Mac that does not say what the app unpacks to: nothing is claimed about it.
        guard case .ask(_, let bare) = MirrorInstallRoom(package: 400 * megabyte, installed: nil, held: 0, free: 50 * gigabyte).verdict(for: "Example") else {
            Issue.record("a large download with no installed size was not asked about")
            return
        }
        #expect(!bare.contains("once installed"))
    }

    @Test("The app's build server answers the device itself and nobody else", arguments: [
        ("127.0.0.1", true), ("127.4.5.6", true), ("::1", true), ("::1%lo0", true), ("::ffff:127.0.0.1", true),
        ("192.168.1.20", false), ("10.0.0.3", false), ("fe80::1%en0", false), ("2001:db8::1", false), ("::ffff:192.168.1.20", false),
        ("127.0.0.1.evil.example", false), ("1270.0.0.1", false), ("localhost", false), ("", false),
    ])
    func onlyThisDevice(_ address: String, _ allowed: Bool) {
        #expect(MirrorViewerRules.isThisDevice(address) == allowed)
        #expect(!MirrorViewerRules.isThisDevice(nil))
    }

    @Test("The Info screen gives the iOS version with its build, and the screen in points with its scale")
    func simulatorFacts() {
        #expect(MirrorViewerRules.versionLine(os: "iOS 27.3", build: "24D5040f") == "iOS 27.3 (24D5040f)")
        #expect(MirrorViewerRules.versionLine(os: "iOS 26.5", build: "") == "iOS 26.5")
        #expect(MirrorViewerRules.versionLine(os: "", build: "24D5040f") == "")       // an older Mac names neither
        #expect(MirrorViewerRules.screenLine(width: 402, height: 874, scale: 3) == "402 × 874 points, 3x")
        #expect(MirrorViewerRules.screenLine(width: 820, height: 1180, scale: 2) == "820 × 1180 points, 2x")
        #expect(MirrorViewerRules.screenLine(width: 402, height: 874, scale: 0) == "402 × 874 points")
        #expect(MirrorViewerRules.screenLine(width: 402, height: 874, scale: .nan) == "402 × 874 points")
        #expect(MirrorViewerRules.screenLine(width: 0, height: 874, scale: 3) == nil)
    }

    @Test("The top bar drops the Direct or Relay badge when it would leave the simulator's name too little room")
    func topBarRoute() {
        // A 402-point iPhone: Copy ID, Rotate and Info leave room for the badge; a Duo simulator's Fold does not.
        #expect(MirrorViewerLayout.topBarShowsRoute(width: 402, buttons: 3, withKeys: false))
        #expect(!MirrorViewerLayout.topBarShowsRoute(width: 402, buttons: 4, withKeys: false))
        // A 393-point iPhone has room with two buttons and not with three.
        #expect(MirrorViewerLayout.topBarShowsRoute(width: 393, buttons: 2, withKeys: false))
        #expect(!MirrorViewerLayout.topBarShowsRoute(width: 393, buttons: 3, withKeys: false))
        // A wide screen with the simulator's keys in the bar as well.
        #expect(MirrorViewerLayout.topBarShowsRoute(width: 820, buttons: 5, withKeys: true))
        #expect(!MirrorViewerLayout.topBarShowsRoute(width: 600, buttons: 5, withKeys: true))
    }

    @Test("A pull to refresh lasts until the Mac has answered, long enough to be seen, and not for ever")
    func refresh() {
        #expect(!MirrorViewerRules.refreshIsOver(waited: 0.1, answered: false, connected: true))
        #expect(!MirrorViewerRules.refreshIsOver(waited: 0.1, answered: true, connected: true))      // answered at once: still shown
        #expect(MirrorViewerRules.refreshIsOver(waited: 0.7, answered: true, connected: true))
        #expect(!MirrorViewerRules.refreshIsOver(waited: 5, answered: false, connected: true))
        #expect(MirrorViewerRules.refreshIsOver(waited: 12, answered: false, connected: true))
        #expect(MirrorViewerRules.refreshIsOver(waited: 0.1, answered: false, connected: false))
    }

    @Test("The app waits longer for the Mac than the Mac allows itself, so the Mac's own word comes first")
    func whoSpeaksFirst() {
        #expect(Double(MirrorViewerRules.choiceAnswerSeconds) > MirrorViewerRules.macListSeconds)
    }

    @Test("The published settings are read once, and tried again only a minute after a failed read")
    func readsOnce() {
        #expect(MirrorConfig.shouldRead(loaded: false, wasRead: false, sinceLastTry: 0))
        // Read: kept for the run, however often it is asked for, even when they equal the built-in ones.
        #expect(!MirrorConfig.shouldRead(loaded: true, wasRead: true, sinceLastTry: 3_600))
        // Not readable: not again at once, but again after a minute.
        #expect(!MirrorConfig.shouldRead(loaded: true, wasRead: false, sinceLastTry: 5))
        #expect(MirrorConfig.shouldRead(loaded: true, wasRead: false, sinceLastTry: 61))
    }

    @Test("A demo drops touches that start at the top or bottom edge, and only those")
    func demoEdges() {
        #expect(MirrorDemo.blocksTouch(downAt: 0.0))
        #expect(MirrorDemo.blocksTouch(downAt: 0.05))
        #expect(MirrorDemo.blocksTouch(downAt: 0.97))
        #expect(MirrorDemo.blocksTouch(downAt: 1.0))
        #expect(!MirrorDemo.blocksTouch(downAt: 0.08))
        #expect(!MirrorDemo.blocksTouch(downAt: 0.5))
        #expect(!MirrorDemo.blocksTouch(downAt: 0.92))
    }

    @Test("A demo visitor who connects again carries on with the turn it had, and a new visitor starts one")
    func demoTurn() {
        // Connected at 100, last heard from at 250, connecting again at 252: the turn still began at 100,
        // so at 280 it is over and a newcomer is let in.
        let again = MirrorDemo.turnStart(viewer: "a", previousViewer: "a", previousStart: 100, lastHeard: 250, now: 252)
        #expect(again == 100 && !MirrorDemo.isBusy(connectedFor: 281 - again))
        // Another visitor, or the same one back after being gone, starts a turn of its own.
        #expect(MirrorDemo.turnStart(viewer: "b", previousViewer: "a", previousStart: 100, lastHeard: 250, now: 252) == 252)
        #expect(MirrorDemo.turnStart(viewer: "a", previousViewer: "a", previousStart: 100, lastHeard: 200, now: 252) == 252)
    }

    @Test("The demo's lock passes touches on only while the sample app is in front")
    func demoLock() {
        var state = MirrorDemo.LockState()
        let front = MirrorDemo.lockStep(inFront: true, state: &state)
        #expect(front.allowsInput)
        #expect(!front.pullBack)

        // Another app in front: touches are dropped at once and the sample app is brought back,
        // again once a second for as long as it lasts.
        let first = MirrorDemo.lockStep(inFront: false, state: &state)
        #expect(!first.allowsInput)
        #expect(first.pullBack)
        var pulls = 1
        var open = false
        for _ in 2...MirrorDemo.stuckAfter {
            let step = MirrorDemo.lockStep(inFront: false, state: &state)
            if step.pullBack { pulls += 1 }
            if step.allowsInput { open = true }
        }
        #expect(!open)
        #expect(pulls == 3)
        // Three seconds of bringing it back without success: something the app cannot cover is in
        // front, and the touch that dismisses it is let through.
        let stuck = MirrorDemo.lockStep(inFront: false, state: &state)
        #expect(stuck.allowsInput)

        // Back in front: everything starts again.
        let back = MirrorDemo.lockStep(inFront: true, state: &state)
        let away = MirrorDemo.lockStep(inFront: false, state: &state)
        #expect(back.allowsInput)
        #expect(state == MirrorDemo.LockState(away: 1, unknown: 0))
        #expect(!away.allowsInput)
    }

    @Test("A look that cannot tell which app is in front leaves input open and brings the app back every five seconds")
    func demoLockUnknown() {
        var state = MirrorDemo.LockState()
        var pulls = 0
        var closed = false
        for _ in 1...40 {
            let step = MirrorDemo.lockStep(inFront: nil, state: &state)
            if step.pullBack { pulls += 1 }
            if !step.allowsInput { closed = true }
        }
        #expect(!closed)
        #expect(pulls == 2)
    }

    @Test("The sample app's process is read from what simctl launch prints")
    func demoProcessID() {
        let plain = MirrorDemo.processID(inLaunchOutput: "com.example.app: 12345\n")
        let none = MirrorDemo.processID(inLaunchOutput: "")
        let words = MirrorDemo.processID(inLaunchOutput: "An error was encountered")
        #expect(plain == 12345)
        #expect(none == nil)
        #expect(words == nil)
        #expect(MirrorDemo.launchArguments == ["--launch-arg", "demo=1"])
    }

    @Test("A demo visitor keeps the demo for three minutes, then a newcomer may take over")
    func demoTurns() {
        #expect(!MirrorDemo.isBusy(connectedFor: nil))
        #expect(MirrorDemo.isBusy(connectedFor: 0))
        #expect(MirrorDemo.isBusy(connectedFor: 179))
        #expect(!MirrorDemo.isBusy(connectedFor: 180))
    }

    @Test("The stream is called axe-mirror/1, pairing axe-mirror-pair/1, and the close codes are fixed")
    func frozenNames() {
        #expect(MirrorProtocol.stream == Data("axe-mirror/1".utf8))
        #expect(MirrorPairWire.alpn == Data("axe-mirror-pair/1".utf8))
        #expect([MirrorClose.stopped, MirrorClose.protocolError, MirrorClose.notPaired, MirrorClose.pairingRefused, MirrorClose.busy,
                 MirrorClose.timeout, MirrorClose.internalError] == [0, 1, 2, 3, 4, 5, 6])
    }
}
