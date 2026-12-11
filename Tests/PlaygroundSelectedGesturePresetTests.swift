import Foundation
import Testing

/// Selected default horizontal presets, centred on the active screen: on the reference iPhone, and on the
/// Duo's inner screen at 90 degrees, where the preset's centre and direction are in a rotated frame.
@Suite("Playground Default Horizontal Presets", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundHorizontalPresetTests {
    @Test("Default horizontal presets traverse200points in each direction")
    func defaultHorizontal() async throws {
        let app = try await prepareControls(.inner90)
        let frame = try await app.frame("feature.pad")
        let screen = try controlsLogicalSize(app.catalogue.activePanel)
        let x = screen.width / 2
        let y = screen.height / 2
        try #require(x - 100 > frame.x && x + 100 < frame.x + frame.width && y > frame.y && y < frame.y + frame.height,
            "The normal visible pad does not contain the default preset path.")
        for (name, direction) in [("scroll-left", -1.0), ("scroll-right", 1.0)] {
            let before = try app.documents.read()
            let start = (x - direction * 100, y)
            let end = (x + direction * 100, y)
            _ = try await app.selected(["gesture", name])
            let after = try await app.documents.waitFor("one real default horizontal pan and release") { $0.count("pan") == before.count("pan") + 1 && $0.activeWindowTouches == 0 }
            try app.requireContact(after, since: before, start: start, end: end)
            try #require(after.panX * direction > 160 && abs(after.panY) <= 2)
        }
    }
}

/// Selected back navigation from the Controls page: on the reference iPhone, and on the Duo at the
/// positions it ran at, where the left edge of the interface is a different native edge once the inner
/// screen is turned. Each check leaves the page, so each opens its own.
/// The Gesture Presets page also checks both screen-edge recognisers without a navigation pop.
@Suite("Playground Edge Navigation", .serialized, .enabled(if: isE2EEnabled))
struct PlaygroundNavigationTests {
    @Test("Default edge gesture returns from the visible controls page")
    func defaultEdge() async throws { try await navigate(position: .outer0, explicitPath: false, inset: nil) }
    @Test("Explicit edge inset returns from the visible controls page")
    func edgeInset() async throws { try await navigate(position: .inner90, explicitPath: false, inset: 1) }
    @Test("Explicit x1 path returns from the visible controls page")
    func coordinatePath() async throws { try await navigate(position: .inner90, explicitPath: true, inset: nil) }

    @Test("The selected left and right edge presets are recognised by the screen-edge recognisers")
    func selectedScreenEdgePresets() async throws {
        let target: DuoPlaygroundLaunchTarget?
        if isDuoPlaygroundE2EEnabled {
            // In landscape the side rail insets the cube from the right edge.
            let simulator = try DuoPlaygroundSession()
            let boot = try await simulator.catalogue().bootIdentity
            let portrait = try await simulator.position(.open, rotation: 0, boot: boot)
            let rotation = try portrait.activePanel.rotationDegrees()
            try #require(rotation == 0)
            target = DuoPlaygroundLaunchTarget(bootIdentity: boot, panel: portrait.activePanel)
        } else {
            target = nil
        }
        try await DuoPlaygroundLaunchTarget.$current.withValue(target) {
            try await checkScreenEdgePresets(inputOptions: ["--input-mode", "selected"])
        }
    }

    private func navigate(position: DuoPosition, explicitPath: Bool, inset: Int?) async throws {
        let app = try await prepareControls(position)
        let arguments: [String]
        if explicitPath {
            let screen = try controlsLogicalSize(app.catalogue.activePanel)
            arguments = ["swipe", "--start-x", "1", "--start-y", String(screen.height / 2),
                "--end-x", String(screen.width - 20), "--end-y", String(screen.height / 2), "--duration", "0.3", "--delta", "50"]
        } else {
            arguments = ["gesture", "swipe-from-left-edge"] + (inset.map { ["--edge-inset", String($0), "--duration", "1"] } ?? [])
        }
        _ = try await app.selected(arguments)
        _ = try await app.app.waitFor("real navigation returned to Playground menu") { state in
            UIStateParser.findElement(in: state, withIdentifier: "feature.screen") == nil
                && UIStateParser.findElementByLabel(in: state, label: "AXe Playground") != nil
        }
        let final = try app.documents.read()
        try final.requireClear()
    }
}
