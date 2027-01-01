import FBSimulatorControl
import Foundation

/// `axe type --paste`: puts text on the simulator's clipboard and pastes it into the focused field with
/// the Paste item of iOS's own edit menu.
///
/// Cmd+V is not used. Text that `devicectl` staged belongs to another process, so iOS 26.5 answers
/// Cmd+V with its paste permission sheet and iOS 27.3 pastes nothing and says nothing. The edit
/// menu's Paste counts as the user's own choice, and neither version asks, once the menu has been on
/// screen for a moment: see `menuAge`.
@MainActor
enum PasteText {
    /// HID usage of the Menu key, which opens the edit menu of the focused field.
    static let menuKey = 101
    private static let menuTimeout: TimeInterval = 2
    /// How long the menu stays on screen before its Paste is tapped. iOS does not take a tap on a menu
    /// that has only just appeared as the user's choice: iOS 26.5 then shows the permission sheet and
    /// iOS 27.3 drops the paste without a word. Measured on both from the first read that showed the
    /// menu, two tries each: 26.5 refused at 0 and 0.3 s, 27.3 at 0 s; both pasted from 0.6 s to 1.5 s.
    private static let menuAge: TimeInterval = 1
    private static let arrivalTimeout: TimeInterval = 3
    private static let pollInterval: TimeInterval = 0.1

    static func paste(_ text: String, simulatorUDID: String, logger: AxeLogger, verbose: Bool) async throws {
        try SimulatorDeviceSet.requireDefault(for: "axe type --paste", SimulatorDeviceSet.devicectlReason)
        guard let udid = UUID(uuidString: simulatorUDID) else {
            throw CLIError(errorDescription: "--paste requires one valid simulator UUID.", code: .invalidArguments)
        }
        let bytes = try SimulatorClipboard.requireBounds(Data(text.utf8))
        guard let runtime = SimulatorFiles.booted(udid: simulatorUDID)?.runtimeRoot else {
            throw CLIError(errorDescription: "--paste requires a simulator in the Booted state.", code: .notBooted)
        }
        let labels = PasteLabels(runtimeRoot: runtime)
        guard !labels.paste.isEmpty else {
            throw CLIError(errorDescription: "The simulator runtime's own name for Paste could not be read, so nothing was pasted.", code: .readFailed)
        }
        // Checked before the copy too: iOS takes its sheet away when the clipboard changes, which would
        // settle a question that is the user's.
        try PasteScreen(roots: try await read(simulatorUDID, logger).roots).requireNoPermissionSheet(labels)
        _ = try await SimulatorClipboard.withSignals { try await SimulatorClipboard.copy(bytes, udid: udid) }

        // Read after the copy, which can itself enable a Paste button that is always on screen.
        let before = PasteScreen(roots: try await read(simulatorUDID, logger).roots)
        try before.requireNoPermissionSheet(labels)
        let (target, readContext) = try await openMenu(simulatorUDID, before: before, labels: labels, logger: logger, verbose: verbose)
        try await Task.sleep(for: .seconds(menuAge))
        let context = try await OrdinaryBrokerInput.captureRoute(simulatorUDID: simulatorUDID, preDelay: nil, logger: logger)
        try await AccessibilityPoller.requireOnTop(target.element, at: target.point, on: readContext, logger: logger)
        try await OrdinaryBrokerInput.perform(at: target.point, style: .simulator, context: context,
            simulatorUDID: simulatorUDID, postDelay: nil, logger: logger, verbose: verbose)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(arrivalTimeout)
        repeat {
            try await Task.sleep(for: .seconds(pollInterval))
            let after = PasteScreen(roots: try await read(simulatorUDID, logger).roots)
            try after.requireNoPermissionSheet(labels)
            if after.fieldValues != before.fieldValues { return }
        } while clock.now < deadline
        throw CLIError(errorDescription: "AXe tapped Paste, but no text field on screen changed. The field can have refused the text, or already held it. Read the screen before trying again.", code: .actionOutcomeUnknown)
    }

    /// Presses the Menu key until the edit menu shows its Paste item, at most twice: the menu did not
    /// open for the first press in one of six tries on iOS 27.3.
    private static func openMenu(_ udid: String, before: PasteScreen, labels: PasteLabels, logger: AxeLogger,
                                 verbose: Bool) async throws -> (PasteScreen.Target, AccessibilityFetcher.ReadContext) {
        let clock = ContinuousClock()
        for _ in 1...2 {
            try await OrdinaryBrokerInput.performKeyboard(
                .composite([.keyboard(direction: .down, keyCode: UInt32(menuKey)), .keyboard(direction: .up, keyCode: UInt32(menuKey))]),
                simulatorUDID: udid, logger: logger, verbose: verbose)
            let deadline = clock.now + .seconds(menuTimeout)
            var last: PasteScreen.Target?
            repeat {
                try await Task.sleep(for: .seconds(pollInterval))
                let (roots, context) = try await read(udid, logger)
                let screen = PasteScreen(roots: roots)
                try screen.requireNoPermissionSheet(labels)
                let target = try screen.menuPaste(labels, notIn: before)
                // The menu grows into place: its item is where it will stay once two reads agree.
                if let target, let last, target.place == last.place { return (target, context) }
                last = target
            } while clock.now < deadline
        }
        throw CLIError(errorDescription: "No edit menu with Paste opened, so nothing was pasted. Put the focus in a text field that accepts pasted text first. The text is on the simulator's clipboard.", code: .elementNotFound)
    }

    private static func read(_ udid: String, _ logger: AxeLogger)
        async throws -> (roots: [AccessibilityElement], context: AccessibilityFetcher.ReadContext) {
        try await AccessibilityFetcher.fetchSelectorTree(for: udid, logger: logger)
    }
}

/// What iOS calls Paste and the two buttons of its paste permission sheet, in every language the
/// runtime ships. The menu is in the app's language, which need not be the simulator's.
struct PasteLabels: Sendable {
    struct PermissionSheet: Hashable, Sendable {
        let allow: String
        let deny: String
    }

    let paste: Set<String>
    let permissionSheets: Set<PermissionSheet>

    init(paste: Set<String>, permissionSheets: Set<PermissionSheet>) {
        self.paste = paste
        self.permissionSheets = permissionSheets
    }

    init(runtimeRoot: URL) {
        paste = Set(Self.tables("UIKitCore", runtimeRoot).compactMap { $0["Paste"] as? String })
        permissionSheets = Set(Self.tables("DragUI", runtimeRoot).compactMap {
            guard let allow = $0["PASTE_AUTHORIZATION_BUTTON_ALLOW"] as? String,
                  let deny = $0["PASTE_AUTHORIZATION_BUTTON_DENY"] as? String else { return nil }
            return PermissionSheet(allow: allow, deny: deny)
        })
    }

    private static func tables(_ framework: String, _ runtimeRoot: URL) -> [[String: Any]] {
        let folder = runtimeRoot.appendingPathComponent("System/Library/PrivateFrameworks/\(framework).framework")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".lproj") }
            .compactMap { RuntimeKeyboardLayout.propertyList(at: folder.appendingPathComponent("\($0)/Localizable.strings")) as? [String: Any] }
    }
}

/// The parts of one accessibility read that a paste depends on.
struct PasteScreen {
    struct Target {
        let element: AccessibilityElement
        let place: [Double]
        var point: (x: Double, y: Double) { (place[0] + place[2] / 2, place[1] + place[3] / 2) }
    }

    private let elements: [AccessibilityElement]

    init(roots: [AccessibilityElement]) {
        elements = roots.flatMap { $0.flattened() }
    }

    private static let fieldTypes: Set<String> = ["TextField", "SecureTextField", "SearchField", "TextArea", "TextView"]

    var fieldValues: [String] {
        elements.filter { $0.type.map(Self.fieldTypes.contains) == true }.map { $0.AXValue ?? "" }.sorted()
    }

    /// The edit menu's Paste item: the one button with iOS's own name for Paste that was not on
    /// screen before the menu was asked for. An iPad's keyboard bar has a Paste button all the time,
    /// and an app can have one of its own, so the name alone does not do.
    func menuPaste(_ labels: PasteLabels, notIn before: PasteScreen) throws -> Target? {
        let known = Set(before.pasteButtons(labels).map(\.place))
        let new = pasteButtons(labels).filter { !known.contains($0.place) }
        guard new.count <= 1 else {
            throw CLIError(errorDescription: "More than one new Paste button appeared, so AXe tapped none of them. The text is on the simulator's clipboard.", code: .ambiguousElement)
        }
        return new.first
    }

    private func pasteButtons(_ labels: PasteLabels) -> [Target] {
        elements.compactMap { element in
            // The menu's items have no identifier; the keyboard bar's button and most app buttons do.
            guard element.type == "Button", element.normalizedUniqueId == nil,
                  let label = element.normalizedLabel, labels.paste.contains(label),
                  let frame = element.frame, frame.width > 0, frame.height > 0 else { return nil }
            return Target(element: element, place: [frame.x, frame.y, frame.width, frame.height])
        }
    }

    /// iOS's paste permission sheet has both of its buttons in one language. AXe never answers it.
    func requireNoPermissionSheet(_ labels: PasteLabels) throws {
        let buttons = Set(elements.filter { $0.type == "Button" }.compactMap(\.normalizedLabel))
        guard !labels.permissionSheets.contains(where: { buttons.contains($0.allow) && buttons.contains($0.deny) }) else {
            throw CLIOutputFailure(code: "pastePermissionRequired", message: "iOS is asking whether the app may paste. AXe does not answer that for you: choose on the simulator, then run the command again. Nothing was pasted.")
        }
    }
}
