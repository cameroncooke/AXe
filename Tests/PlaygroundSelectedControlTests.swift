import Foundation
import Testing

/// Selected switch input on the reference iPhone, in one launch: the native identity with the tap
/// style omitted and automatic, the coordinate centre, and a stale process refused before input.
@Suite("Playground Selected Switch", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundSelectedSwitchTests {
    @Test("Selected switch input changes the real switch once, and a stale process is refused")
    func selectedSwitch() async throws {
        let app = try await prepareControls()
        // An omitted style and --tap-style physical build the same selected request (Tap.selectedRequest
        // maps both to no style), so the omitted case also proves physical. Automatic has its own path.
        for (index, style) in ["omitted", "automatic"].enumerated() {
            try await controlsCheck("native switch identity, style " + style) {
                if index > 0 { try await app.resetForNextCheck() }
                let before = try app.documents.read()
                let nativeType = try await controlsElement(app, id: "feature.switch").type
                try #require(["Switch", "CheckBox"].contains(nativeType))
                var arguments = ["tap", "--id", "feature.switch", "--expected-pid", String(app.pid), "--element-type", nativeType]
                if style != "omitted" { arguments += ["--tap-style", style] }
                let receipt = try await app.selected(arguments)
                try #require(receipt.enqueuedEventCount > 0)
                let after = try await app.documents.waitFor("exactly one real switch callback") {
                    $0.switchOn && $0.count("switchChanged") == before.count("switchChanged") + 1 && $0.activeWindowTouches == 0
                }
                try #require(after.text == before.text && after.slider == before.slider && after.count("tap") == before.count("tap"))
                try after.requireClear()
                try app.preserveState("switch-" + style)
            }
        }
        try await controlsCheck("coordinate centre") {
            try await app.resetForNextCheck()
            let frame = try await app.frame("feature.switch")
            let point = (frame.x + frame.width / 2, frame.y + frame.height / 2)
            let before = try app.documents.read()
            _ = try await app.selected(["tap", "-x", String(point.0), "-y", String(point.1)])
            let after = try await app.documents.waitFor("one coordinate switch callback and release") {
                $0.switchOn && $0.count("switchChanged") == before.count("switchChanged") + 1 && $0.activeWindowTouches == 0
            }
            try app.requireContact(after, since: before, start: point, end: point)
        }
        try await controlsCheck("stale process refused") {
            try await requireRefusedSwitch(app, panel: app.catalogue.activePanel, expectedPID: app.pid + 1)
            try await app.freshTap()
        }
    }
}

/// Only a Duo has a second, inactive screen to name.
@Suite("Playground Duo Selected Switch", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoSelectedSwitchTests {
    @Test("The inactive screen refuses switch input", arguments: [DuoPosition.outer0, .inner90])
    func rejectedSwitch(position: DuoPosition) async throws {
        try await withDuoPlaygroundScreen(pose: position.pose, rotation: position.rotation) {
            let app = try await PlaygroundControlsSession()
            let inactive = try #require(app.catalogue.panels.first { $0.identity != app.catalogue.activePanel.identity })
            try await requireRefusedSwitch(app, panel: inactive, expectedPID: app.pid)
            try await app.freshTap()
        }
    }
}

/// A selected physical switch tap for this screen and process is refused before input and changes nothing.
private func requireRefusedSwitch(_ app: PlaygroundControlsSession, panel: DuoPanel, expectedPID: Int32) async throws {
    let before = try app.documents.read()
    let nativeType = try await controlsElement(app, id: "feature.switch").type
    let output = try await app.app.run(["tap", "--id", "feature.switch", "--element-type", nativeType, "--tap-style", "physical",
        "--expected-pid", String(expectedPID), "--input-mode", "selected",
        "--screen-id", String(panel.identity.displayID), "--screen-uuid", panel.identity.uniqueID.uuidString, "--verbose"], allowFailure: true)
    try #require(output.exitCode != 0)
    let result = try controlsReceipt(output.output)
    try #require(result.error != nil && result.outcome == "failedBeforeInput" && result.enqueuedEventCount == 0 && result.cleanup == "notNeeded" && result.quarantine == nil)
    let after = try app.documents.read()
    try #require(after.switchOn == before.switchOn && after.count("switchChanged") == before.count("switchChanged"))
    try #require(after.windowTouchTrace.count == before.windowTouchTrace.count)
    try after.requireClear()
}

/// Every selected tap style, by exact ID and by coordinates, standalone and as a one-step batch, in one launch.
@Suite("Playground Tap Styles", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundTapStyleTests {
    @Test("Each selected tap style supports exact ID and coordinates standalone and in one-step batch")
    func style() async throws {
        let app = try await prepareControls()
        for style in ["physical", "simulator", "automatic"] {
            try await controlsCheck("tap style " + style) {
                for batch in [false, true] {
                    for coordinate in [false, true] {
                        let before = try app.documents.read()
                        let frame = try await app.frame("feature.tap")
                        let target = coordinate ? ["-x", String(frame.x + frame.width / 2), "-y", String(frame.y + frame.height / 2)]
                            : ["--id", "feature.tap", "--element-type", "Button", "--expected-pid", String(app.pid)]
                        let arguments = ["tap"] + target + ["--tap-style", style]
                        let receipt: PlaygroundControlsReceipt
                        if batch {
                            let output = try await app.app.run(["batch", "--step", arguments.map(controlsQuote).joined(separator: " ")] + app.selection())
                            let step = try controlsBatchReceipts(output.output).only()
                            try #require(step.status == "completed" && step.index == 1 && step.totalSteps == 1)
                            receipt = try #require(step.response)
                        } else { receipt = try await app.selected(arguments) }
                        try receipt.requireCompleted()
                        let after = try await app.documents.waitFor("one actual Button callback for style \(style)") {
                            $0.count("tap") == before.count("tap") + 1 && $0.activeWindowTouches == 0
                        }
                        try #require(after.text == before.text && after.slider == before.slider && after.switchOn == before.switchOn)
                        try after.requireClear()
                    }
                }
            }
        }
        try app.preserveState("tap-styles-final")
    }
}

func controlsQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func controlsReceipt(_ output: String) throws -> PlaygroundControlsReceipt {
    let line = try #require(output.split(separator: "\n").first { $0.first == "{" })
    return try JSONDecoder().decode(PlaygroundControlsReceipt.self, from: Data(line.utf8))
}
struct PlaygroundControlsBatchReceipt: Decodable {
    let index: Int
    let totalSteps: Int
    let status: String
    let response: PlaygroundControlsReceipt?
    let requestID: UUID?
    let error: String?
    let hostWait: PlaygroundControlsHostWait?
}
struct PlaygroundControlsHostWait: Decodable { let requestedSeconds: Double; let elapsedSeconds: Double; let outcome: String }
func controlsBatchReceipts(_ output: String) throws -> [PlaygroundControlsBatchReceipt] {
    try output.split(separator: "\n").filter { $0.first == "{" }.map {
        try JSONDecoder().decode(PlaygroundControlsBatchReceipt.self, from: Data($0.utf8))
    }
}
extension Array where Element == PlaygroundControlsBatchReceipt {
    func only() throws -> PlaygroundControlsBatchReceipt { try #require(count == 1); return self[0] }
}

func controlsElement(_ app: PlaygroundControlsSession, id: String) async throws -> UIElement {
    let raw = try await app.app.run(["describe-ui"])
    let roots = try UIStateParser.parseDescribeUIRoots(raw.output)
    return try #require(UIStateParser.findElement(in: roots, withIdentifier: id))
}
