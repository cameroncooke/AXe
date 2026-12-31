import CryptoKit
import Foundation
import Testing
@testable import RemoteCore

/// The real controller and the real process client, against a stand-in `axe` (Fixtures/fake-axe)
/// that a test can make crash, refuse to start, be too old or be stopped from "Terminal".
/// These are the cases a person meets: they cover the wiring the logic tests cannot.
@MainActor
final class Stage {
    let folder: URL
    let controller: RemoteController
    let settings: RemoteSettings
    var attention: [String] = []
    var setupRequests = 0

    /// Short waits, so a retry takes a fraction of a second.
    static let quick = RetryTiming(delays: [0.15, 0.3], giveUpAfter: 3, stableAfter: 60, commandGrace: 2)

    init(startServer: Bool = false, startBridge: Bool = false, state: [String: Any] = [:], script: [String: Any] = [:]) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "axe-remote-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        settings = RemoteSettings(store: MemoryDefaults())
        settings.startServerOnOpen = startServer
        settings.startBridgeOnOpen = startBridge
        controller = RemoteController(client: try Stage.client(folder), settings: settings, timing: Stage.quick)
        try write("state.json", state)
        try write("script.json", script)
        controller.onAttention = { [weak self] title, _ in self?.attention.append(title) }
        controller.onNeedsSetup = { [weak self] in self?.setupRequests += 1 }
    }

    static func client(_ folder: URL) throws -> ProcessAxeClient {
        let fake = try #require(Bundle.module.url(forResource: "fake-axe", withExtension: nil, subdirectory: "Fixtures"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return ProcessAxeClient(executable: fake, environment: ["FAKE_AXE_DIR": folder.path])
    }

    func write(_ name: String, _ value: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: value).write(to: folder.appending(path: name), options: .atomic)
    }

    /// The commands the stand-in received, without the status and listing calls.
    var commands: [String] {
        let text = (try? String(contentsOf: folder.appending(path: "calls.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("remote service st") }
    }

    var server: ServiceRow { controller.presentation().server }
    var bridge: ServiceRow { controller.presentation().bridge }

    func until(_ what: String, within seconds: Double = 8, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline {
                Issue.record("Timed out waiting for \(what). Server: \(server.status) / \(server.detail). Commands: \(commands)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func close() async {
        await controller.shutdown(stopServices: false)
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Preferences that last as long as the test and are written nowhere.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func register(defaults: [String: Any]) { registered.merge(defaults) { $1 } }
    override func object(forKey key: String) -> Any? { values[key] ?? registered[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
}

@Suite("The AXe app against a stand-in axe", .serialized)
@MainActor
struct IntegrationTests {
    @Test("A service set to start when the app opens is started, and the menu shows it ready")
    func startsOnOpen() async throws {
        let stage = try Stage(startServer: true)
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        #expect(stage.commands == ["remote service start server --no-restart"])
        #expect(stage.server.isOn)
        #expect(!stage.bridge.isOn)
        #expect(stage.controller.axeVersion == "9.9.9-fake")
        await stage.close()
    }

    @Test("A service already running when the app opens is adopted, not started again, and off stops it")
    func adoptsAndStops() async throws {
        let stage = try Stage(state: ["server": ["state": "connected", "pid": 7, "devices": [["id": "aa11", "name": "iPhone Duo"]]]])
        stage.controller.launch()
        try await stage.until("the server to show") { stage.server.status == "Connected" }
        #expect(stage.server.isOn)
        #expect(stage.commands.isEmpty)

        stage.controller.set(.server, on: false)
        try await stage.until("the server to stop") { stage.server.status == "Off" && stage.server.canToggle }
        #expect(stage.commands == ["remote service stop server"])
        await stage.close()
    }

    @Test("A host that crashes is started again, and the activity says so")
    func recoversFromACrash() async throws {
        let stage = try Stage(startServer: true)
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }

        try stage.write("state.json", ["server": ["state": "failed", "detail": "It stopped unexpectedly (9)."]])
        try await stage.until("the restart to be announced") { stage.server.status == "Restarting" }
        #expect(stage.server.action == .tryNow)
        try await stage.until("the server to be ready again") { stage.server.status == "Ready" }
        #expect(stage.commands == ["remote service start server --no-restart", "remote service start server --no-restart"])
        let lines = stage.controller.activity.items.map(\.text)
        #expect(lines.contains("AXe Server stopped unexpectedly"))
        #expect(lines.contains("AXe Server restarted"))
        #expect(stage.attention.isEmpty)
        await stage.close()
    }

    @Test("With no valid Xcode selected nothing is started or counted as a failure, and the service starts by itself once one is")
    func waitsForXcode() async throws {
        let stage = try Stage(startServer: true, state: ["xcodeSelected": false])
        stage.controller.launch()
        try await stage.until("the server to say it needs Xcode") { stage.server.status == "Needs Xcode" }
        #expect(stage.controller.presentation().needsXcode)
        try await Task.sleep(for: .milliseconds(600))
        #expect(stage.commands.isEmpty)
        #expect(stage.server.isOn)
        #expect(stage.attention.isEmpty)

        try stage.write("state.json", [:])
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        #expect(stage.commands == ["remote service start server --no-restart"])
        #expect(!stage.controller.presentation().needsXcode)
        await stage.close()
    }

    @Test("A service that will not start is tried three times, left off, and starts when asked again")
    func givesUpThenStartsAgain() async throws {
        let stage = try Stage(startServer: true, script: ["start": ["server": "fail:The host key cannot be read."]])
        stage.controller.launch()
        try await stage.until("the server to be left off") { stage.server.status == "Stopped" }
        #expect(stage.commands.count == 3)
        #expect(!stage.server.isOn)
        #expect(stage.server.detail == "It stopped 3 times in a row, so it has been left off. The host key cannot be read.")
        #expect(stage.server.action == .startAgain)
        #expect(stage.attention == ["AXe Server has stopped"])
        #expect(stage.controller.presentation().icon == .attention)

        try stage.write("script.json", [:])
        stage.controller.set(.server, on: true)
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        #expect(stage.commands.count == 4)
        await stage.close()
    }

    @Test("A service that fails once and then starts is not given up on")
    func flakyStart() async throws {
        let stage = try Stage(startServer: true, script: ["start": ["server": "flaky:1"]])
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        #expect(stage.commands.count == 2)
        #expect(stage.server.isOn)
        await stage.close()
    }

    @Test("A service stopped from Terminal turns its switch off and is not started again")
    func stoppedFromTerminal() async throws {
        let stage = try Stage(startServer: true)
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        try stage.write("state.json", ["server": ["state": "stopped"]])
        try await stage.until("the switch to go off") { !stage.server.isOn }
        try await Task.sleep(for: .milliseconds(600))
        #expect(stage.commands == ["remote service start server --no-restart"])
        #expect(stage.server.detail == "It was stopped from Terminal.")
        await stage.close()
    }

    @Test("An axe that is too old is said plainly, and choosing a good copy recovers")
    func tooOldThenReplaced() async throws {
        let stage = try Stage(startServer: true, script: ["status": "old"])
        stage.controller.launch()
        try await stage.until("the problem to show") { stage.server.status == "Unavailable" }
        #expect(stage.controller.problem == .tooOld(version: nil))
        #expect(stage.commands.isEmpty)
        #expect(stage.attention == ["AXe cannot use this copy of axe"])

        try stage.write("script.json", [:])
        stage.controller.use(try Stage.client(stage.folder))
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        await stage.close()
    }

    @Test("An axe that prints something else, or is missing, is a problem and not a crash")
    func garbageAndMissing() async throws {
        let stage = try Stage(script: ["status": "garbage"])
        stage.controller.launch()
        try await stage.until("the problem to show") { stage.controller.problem != nil }
        stage.controller.use(ProcessAxeClient(executable: URL(fileURLWithPath: "/nonexistent/axe")))
        try await stage.until("the missing copy to be reported") { stage.controller.problem == .missing(path: "/nonexistent/axe") }
        #expect(stage.server.detail == "There is no axe at /nonexistent/axe. Choose another copy in Settings.")
        await stage.close()
    }

    @Test("If the status watcher dies, another takes over and changes still arrive")
    func watcherDies() async throws {
        let stage = try Stage(startServer: true)
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }

        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        killer.arguments = ["-9", "-f", "fake-axe remote status --json --watch"]
        try killer.run()
        killer.waitUntilExit()
        try await Task.sleep(for: .milliseconds(200))
        try stage.write("state.json", ["server": ["state": "connected", "pid": 4242, "busy": true,
                                                  "devices": [["id": "aa11", "name": "iPhone Duo", "simulator": "iPhone 17 Pro", "path": "direct"]]]])
        try await stage.until("the change to arrive through a new watcher") { stage.server.status == "In use" }
        #expect(stage.controller.presentation().icon == .working)
        await stage.close()
    }

    @Test("Quitting stops what is running, or leaves it, as Settings says")
    func quitting() async throws {
        let stopping = try Stage(startServer: true)
        stopping.controller.launch()
        try await stopping.until("the server to be ready") { stopping.server.status == "Ready" }
        #expect(await stopping.controller.shutdown(stopServices: true) == [.server])
        #expect(stopping.commands.last == "remote service stop server")
        await stopping.close()

        let leaving = try Stage(startServer: true)
        leaving.controller.launch()
        try await leaving.until("the server to be ready") { leaving.server.status == "Ready" }
        #expect(await leaving.controller.shutdown(stopServices: false) == [.server])
        #expect(leaving.commands == ["remote service start server --no-restart"])
        await leaving.close()
    }

    @Test("Turning on a bridge that is not set up asks for set-up instead of failing three times")
    func bridgeNotSetUp() async throws {
        let stage = try Stage()
        stage.controller.launch()
        try await stage.until("the first status") { stage.controller.status != nil }
        stage.controller.set(.bridge, on: true)
        try await stage.until("set-up to be asked for") { stage.setupRequests == 1 }
        #expect(!stage.bridge.isOn)
        #expect(stage.bridge.status == "Not set up")
        #expect(stage.commands.isEmpty)

        try stage.write("setup.json", ["available": true, "paired": [["id": "aa11", "name": "iPhone Duo", "bridgeID": "bb22"]],
                                       "phone": ["id": "aa11", "name": "iPhone Duo", "bridgeID": "bb22"],
                                       "xcodeDevices": [["name": "iPhone Duo", "udid": "00008160-001844641E280036"]],
                                       "xcodeDevice": ["name": "iPhone Duo", "udid": "00008160-001844641E280036"], "seen": true, "interface": "en0"])
        stage.controller.set(.bridge, on: true)
        try await stage.until("the bridge to start") { stage.bridge.status == "Connected" }
        #expect(stage.commands == ["remote service start bridge --no-restart"])
        await stage.close()
    }

    @Test("Pairing shows a code, then the device, which is then listed and can be removed")
    func pairing() async throws {
        let stage = try Stage()
        stage.controller.launch()
        var events: [PairEvent] = []
        for try await event in stage.controller.pair() {
            events.append(event)
            if case .code = event { FileManager.default.createFile(atPath: stage.folder.appending(path: "pair-now").path, contents: nil) }
        }
        #expect(events.count == 2)
        #expect(events.last == .paired(name: "iPhone Duo"))
        if case .code(let code, let link, _) = try #require(events.first) {
            #expect(code == "7K2M 9QXD")
            #expect(link.hasPrefix("https://"))
        } else {
            Issue.record("The first event was not a code")
        }
        await stage.controller.refreshDevices()
        let device = try #require(stage.controller.devices?.first)
        #expect(device.name == "iPhone Duo")
        #expect(device.hasDeveloperVPN)
        #expect(device.appTitle == "AXe Mirror 1.3")
        #expect(!device.isMac)
        await stage.controller.unpair(device)
        #expect(stage.controller.devices?.isEmpty == true)
        await stage.close()
    }

    @Test("A signing key is kept, makes a payload for an agent and is removed, all by axe")
    func signing() async throws {
        let stage = try Stage()
        let signing = SigningController { stage.controller.axe }
        await signing.refresh()
        #expect(signing.status == SigningStatus())

        // What axe refuses is said in axe's words, and nothing is kept.
        let file = stage.folder.appending(path: "AuthKey_2X9R4HXF34.p8")
        let refused = await signing.add(file: file, issuerID: "nonsense", keyID: "")
        #expect(!refused && signing.status?.kept == nil)
        #expect(signing.notice?.hasPrefix("An issuer ID looks like") == true)

        // The key's ID is left to axe, which reads it from the file's name, unless one was typed.
        let added = await signing.add(file: file, issuerID: " 57246542-96fe-1a63-e053-0824d011072a ", keyID: " ")
        #expect(added && signing.notice == nil)
        #expect(signing.status?.kept?.shown == "2X9R••••34" && signing.status?.kept?.place == "your Keychain")
        let calls = try String(contentsOf: stage.folder.appending(path: "calls.log"), encoding: .utf8).split(separator: "\n")
        #expect(calls.last == "signing add --key \(file.path) --issuer-id 57246542-96fe-1a63-e053-0824d011072a --json")

        let zip = stage.folder.appending(path: "axe-signing.zip")
        let made = try #require(await signing.makePayload(to: zip))
        #expect(made.path == zip.path && made.message.contains("INSTRUCTIONS.md"))
        #expect(FileManager.default.fileExists(atPath: zip.path))

        let secret = try #require(await signing.makeSecret())
        #expect(secret == SigningSecret(name: "AXE_SIGNING_PAYLOAD", value: "b25lIGxpbmU="))
        let asked = try String(contentsOf: stage.folder.appending(path: "calls.log"), encoding: .utf8).split(separator: "\n")
        #expect(asked.last == "signing payload --secret --json")

        await signing.remove()
        #expect(signing.status == SigningStatus())
        // The key went while the button was still on screen: said, and the screen is put right.
        let none = await signing.makePayload(to: zip)
        #expect(none == nil && signing.notice?.hasPrefix("There is no signing key") == true)
        await stage.close()
    }

    /// The stand-in answers as `axe` is meant to. This asks the real one, when a test run names it
    /// (`AXE_REMOTE_REAL_AXE=<path to axe>`), so the two cannot drift apart unnoticed. The key is
    /// made here and kept in a folder of the test's own, never in a Keychain.
    @Test("The real axe answers the signing calls the app makes",
          .enabled(if: ProcessInfo.processInfo.environment["AXE_REMOTE_REAL_AXE"] != nil))
    func signingWithRealAxe() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "axe-remote-signing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let axe = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["AXE_REMOTE_REAL_AXE"]))
        let client = ProcessAxeClient(executable: axe, environment: ["AXE_REMOTE_HOME": folder.appending(path: "home").path])
        let signing = SigningController { client }

        await signing.refresh()
        #expect(signing.status == SigningStatus() && signing.notice == nil)

        let file = folder.appending(path: "AuthKey_2X9R4HXF34.p8")
        try P256.Signing.PrivateKey().pemRepresentation.write(to: file, atomically: true, encoding: .utf8)
        let refused = await signing.add(file: file, issuerID: "nonsense", keyID: "")
        #expect(!refused && signing.notice?.hasPrefix("An issuer ID looks like") == true)
        let added = await signing.add(file: file, issuerID: "57246542-96FE-1A63-E053-0824D011072A", keyID: "")
        #expect(added && signing.status?.kept?.keyID == "2X9R4HXF34" && signing.status?.kept?.shown == "2X9R••••34")
        #expect(signing.status?.kept?.added != nil && signing.status?.kept?.place != nil)

        let zip = folder.appending(path: "axe-signing.zip")
        let made = try #require(await signing.makePayload(to: zip))
        #expect(URL(fileURLWithPath: made.path).standardizedFileURL == zip.standardizedFileURL && !made.message.isEmpty)
        #expect(FileManager.default.fileExists(atPath: zip.path))

        // The one line a saved environment stores is the key under the name axe reads it from.
        let secret = try #require(await signing.makeSecret())
        #expect(secret.name == "AXE_SIGNING_PAYLOAD" && !secret.value.contains(where: \.isWhitespace))
        let inside = String(decoding: try #require(Data(base64Encoded: secret.value)), as: UTF8.self)
        #expect(inside.contains(#""keyID":"2X9R4HXF34""#))

        await signing.remove()
        #expect(signing.status == SigningStatus())
        let none = await signing.makePayload(to: zip)
        #expect(none == nil && signing.notice?.hasPrefix("There is no signing key") == true)
    }

    @Test("An axe from before signing is said plainly, and nothing is shown as kept")
    func signingTooOld() async throws {
        let stage = try Stage(script: ["signing": "old"])
        let signing = SigningController { stage.controller.axe }
        await signing.refresh()
        #expect(signing.status == nil)
        #expect(signing.notice == "This copy of axe is too old to keep a signing key. Update it, or use the axe that comes with the app.")
        await stage.close()
    }

    @Test("A device nearby that asks to pair is passed on once; one that asked before the app opened is not")
    func nearbyRequest() async throws {
        func asked(_ name: String, ago seconds: TimeInterval) -> [String: Any] {
            ["server": ["state": "ready", "pid": 7,
                        "pairRequest": ["name": name, "at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-seconds))]]]
        }
        let stage = try Stage(state: asked("Old iPad", ago: 8))
        var names: [String] = []
        stage.controller.onPairRequest = { names.append($0.name) }
        stage.controller.launch()
        try await stage.until("the server to be read") { stage.controller.status?.server.pairRequest != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(names.isEmpty, "It was told no code is shown, before the app opened")

        let request = asked("Sam's iPad", ago: 0)
        try stage.write("state.json", request)
        try await stage.until("the request to arrive") { names == ["Sam's iPad"] }
        // The status goes on carrying the request while other things change: that is still one request.
        var busy = try #require(request["server"] as? [String: Any])
        busy["busy"] = true
        try stage.write("state.json", ["server": busy])
        try await stage.until("the change to arrive") { stage.controller.status?.server.busy == true }
        #expect(names == ["Sam's iPad"])
        await stage.close()
    }

    @Test("With the switch off, the server is started without announcing this Mac to the network")
    func hiddenFromNearby() async throws {
        let stage = try Stage(startServer: true)
        stage.settings.showsToNearby = false
        stage.controller.launch()
        try await stage.until("the server to be ready") { stage.server.status == "Ready" }
        #expect(stage.commands == ["remote service start server --no-restart --no-nearby"])
        await stage.close()
    }
}
