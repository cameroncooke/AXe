import AXeCore
import Foundation
import FBControlCore
import FBSimulatorControl

struct AgentExecutedAction: Sendable {
    let targetDescription: String?
    let text: String?
    let launchedApplication: AgentApplication?
}

@MainActor
final class SimulatorAgentExecutor {
    private let simulatorUDID: String
    private let logger: AxeLogger
    private let observer: AgentScreenObserver

    init(simulatorUDID: String, logger: AxeLogger, observer: AgentScreenObserver) {
        self.simulatorUDID = simulatorUDID
        self.logger = logger
        self.observer = observer
    }

    func execute(
        _ decision: AgentDecision,
        screen: AgentScreenSnapshot,
        goal: String,
        history: [AgentHistoryEntry],
        textModelClient: AgentTextModelClient?
    ) async throws -> AgentExecutedAction {
        switch decision.operation {
        case .openApp:
            guard let application = decision.application else {
                throw AgentPolicyError.missingTarget(.openApp)
            }
            try await SimulatorApplicationCatalog.launch(application, on: observer.target())
            return AgentExecutedAction(
                targetDescription: "\(application.name) (\(application.bundleIdentifier))",
                text: nil,
                launchedApplication: application
            )

        case .tap:
            guard let element = decision.element else {
                throw AgentPolicyError.missingTarget(.tap)
            }
            try await tap(element, screen: screen)
            return AgentExecutedAction(
                targetDescription: element.displayName,
                text: nil,
                launchedApplication: nil
            )

        case .typeText:
            guard let element = decision.element else {
                throw AgentPolicyError.missingTarget(.typeText)
            }
            let text: String
            if let explicitText = decision.text {
                text = explicitText
            } else if let textModelClient {
                text = try await textModelClient.text(
                    for: AgentTextFieldContext(
                        goal: goal,
                        fieldLabel: element.label ?? element.identifier,
                        fieldType: element.role?.rawValue,
                        currentValue: element.value,
                        screenText: RuntimeSnapshotCompactor.text(in: screen.elements)
                            .map(\.text)
                            .joined(separator: "\n"),
                        recentActions: Array(history.suffix(6))
                    )
                )
            } else {
                throw AgentTextModelError.missingConfiguration
            }
            _ = try typingEvents(for: text)
            try await replaceText(in: element, with: text, screen: screen)
            return AgentExecutedAction(
                targetDescription: element.displayName,
                text: text,
                launchedApplication: nil
            )

        case .clearText:
            guard let element = decision.element else {
                throw AgentPolicyError.missingTarget(.clearText)
            }
            try await replaceText(in: element, with: nil, screen: screen)
            return AgentExecutedAction(
                targetDescription: element.displayName,
                text: nil,
                launchedApplication: nil
            )

        case .scrollDown, .scrollUp:
            // Revealing lower content means dragging the content upwards.
            let direction: RuntimeSwipeDirection = decision.operation == .scrollDown ? .up : .down
            try await scroll(direction, within: decision.element, screen: screen)
            return AgentExecutedAction(
                targetDescription: decision.element?.displayName ?? "current screen",
                text: nil,
                launchedApplication: nil
            )

        case .pressReturn:
            try await OrdinaryBrokerInput.performKeyboard(.shortKeyPress(40), simulatorUDID: simulatorUDID, logger: logger)
            return AgentExecutedAction(targetDescription: "keyboard Return", text: nil, launchedApplication: nil)

        case .wait:
            // The post-action settle adds further observation time.
            try await Task.sleep(for: .milliseconds(250))
            return AgentExecutedAction(targetDescription: nil, text: nil, launchedApplication: nil)

        case .done, .blocked:
            return AgentExecutedAction(targetDescription: nil, text: nil, launchedApplication: nil)
        }
    }

    private func tap(_ element: RuntimeSnapshotElement, screen: AgentScreenSnapshot) async throws {
        let logicalPoint = element.activationPoint
        // rs/1 activates switches with a touch rather than a synthetic tap.
        let style: TapStyle = element.role == .switch ? .physical : .simulator
        try await send(.contact(OrdinaryBrokerInput.tapPrimitives(style, at: (x: logicalPoint.x, y: logicalPoint.y))))
    }

    private func replaceText(
        in element: RuntimeSnapshotElement,
        with text: String?,
        screen: AgentScreenSnapshot
    ) async throws {
        try await tap(element, screen: screen)
        try await Task.sleep(for: .milliseconds(75))

        // Each HID event is a separate round trip, so skip select-all and delete for an empty field.
        var events: [FBSimulatorHIDEvent] = element.value == nil ? [] : [
            .keyboard(direction: .down, keyCode: 227),
            .shortKeyPress(4),
            .keyboard(direction: .up, keyCode: 227),
            .shortKeyPress(42),
        ]
        guard text != nil || !events.isEmpty else { return }

        if let text {
            events.append(contentsOf: try typingEvents(for: text))
        }

        try await OrdinaryBrokerInput.performKeyboard(.composite(events), simulatorUDID: simulatorUDID, logger: logger)
    }

    /// The key presses for `text` on the simulator's own keyboard layout.
    private func typingEvents(for text: String) throws -> [FBSimulatorHIDEvent] {
        do {
            return try TypingLayout.resolve(TypingLayout.automatic, simulatorUDID: simulatorUDID).events(for: text)
        } catch let error as TextToHIDEvents.TextConversionError {
            throw CLIError(errorDescription: "The selected text contains a character AXe cannot type on the simulator's keyboard: \(error.localizedDescription)")
        }
    }

    private func scroll(
        _ direction: RuntimeSwipeDirection,
        within element: RuntimeSnapshotElement?,
        screen: AgentScreenSnapshot
    ) async throws {
        let area: RuntimeSnapshotElement
        if let element {
            area = element
        } else if let viewport = screen.viewport, viewport.isValid {
            area = RuntimeSnapshotElement(ref: "viewport", role: .application, frame: viewport, actions: [.swipeWithin])
        } else {
            throw CLIError(errorDescription: "AXe could not determine a scroll area or application frame for scrolling.")
        }
        guard let points = area.swipePoints(direction: direction) else {
            throw CLIError(errorDescription: "The scroll area '\(area.displayName)' is too small for a reliable swipe.")
        }

        // rs/1 swipe geometry with a shorter drag than `axe swipe`'s 1 second default.
        try await send(.path(SelectedHIDPath(kind: .swipe, startX: points.from.x, startY: points.from.y,
            endX: points.to.x, endY: points.to.y, duration: 0.5, delta: 50, generator: .ordinary)))
    }

    /// Sends through the broker, as the plain commands do; it measures the screen before every event.
    private func send(_ payload: SelectedHIDRequest.Payload) async throws {
        if try await OrdinaryBrokerInput.performBound(payload, simulatorUDID: simulatorUDID, postDelay: nil) { return }
        let context = try await OrdinaryBrokerInput.captureRoute(
            simulatorUDID: simulatorUDID, preDelay: nil, logger: logger
        ).context
        switch payload {
        case .contact(let primitives):
            try await OrdinaryBrokerInput.perform(contact: primitives, context: context,
                simulatorUDID: simulatorUDID, postDelay: nil)
        case .path(let path):
            try await OrdinaryBrokerInput.perform(path: path, context: context,
                simulatorUDID: simulatorUDID, postDelay: nil, logger: logger)
        default:
            throw SelectedHIDFailure.invalid("The agent loop sends a contact or a path only")
        }
    }
}
