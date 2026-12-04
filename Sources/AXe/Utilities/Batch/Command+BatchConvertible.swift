import ArgumentParser
import Foundation
import FBSimulatorControl

@MainActor
protocol BatchConvertible {
    var batchInputMode: SimulatorInputMode { get }
    var batchAgentModeEnabled: Bool { get }
    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive]
}

extension BatchConvertible {
    var batchInputMode: SimulatorInputMode { .legacy }
    var batchAgentModeEnabled: Bool { false }

    func validateBatchAdmission() throws {
        guard !batchAgentModeEnabled else {
            throw ValidationError("Agent mode requires standalone commands and is not supported in batch steps.")
        }
        guard batchInputMode == .legacy else {
            throw ValidationError("Selected input is not supported in batch steps. Run the selected command separately.")
        }
    }
}

private func buildDelayedEvent(
    preDelay: Double?,
    mainEvent: FBSimulatorHIDEvent,
    postDelay: Double?
) -> FBSimulatorHIDEvent {
    var events: [FBSimulatorHIDEvent] = []
    if let preDelay, preDelay > 0 {
        events.append(.delay(preDelay))
    }
    events.append(mainEvent)
    if let postDelay, postDelay > 0 {
        events.append(.delay(postDelay))
    }
    return events.count == 1 ? events[0] : FBSimulatorHIDEvent.composite(events)
}

private func resolveBatchTapPoint(
    query: AccessibilityQuery,
    context: BatchContext,
    elementType: String?,
    logger: AxeLogger
) async throws -> (resolution: TapResolution, roots: [AccessibilityElement]) {
    var isFirstFetch = true
    var latestRoots: [AccessibilityElement] = []
    let resolution = try await AccessibilityPoller.pollForResolution(
        query: query,
        waitTimeout: context.waitTimeout,
        pollInterval: context.pollInterval,
        elementType: elementType,
        logger: logger
    ) {
        let forceRefresh = !isFirstFetch
        isFirstFetch = false
        let roots = try await context.accessibilityRoots(logger: logger, forceRefresh: forceRefresh)
        latestRoots = roots
        return roots
    }
    return (resolution, latestRoots)
}

func parseCommaSeparatedIntsStrict(_ rawValue: String, fieldName: String) throws -> [Int] {
    let rawTokens = rawValue
        .split(separator: ",", omittingEmptySubsequences: false)
        .map { String($0).trimmingCharacters(in: .whitespaces) }

    let invalidTokens = rawTokens.filter { token in
        token.isEmpty || Int(token) == nil
    }
    guard invalidTokens.isEmpty else {
        throw ValidationError("All \(fieldName) must be valid integers. Invalid token(s): \(invalidTokens.joined(separator: ", "))")
    }

    return rawTokens.compactMap(Int.init)
}

extension Tap: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    private func resolvedTapStyle(for resolution: TapResolution, context: BatchContext) -> TapStyle {
        let requestedStyle = tapStyle ?? context.tapStyle
        switch requestedStyle {
        case .automatic:
            return resolution.isSwitchLikeControl ? .physical : .simulator
        case .simulator:
            return .simulator
        case .physical:
            return .physical
        }
    }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        // A semantic press sends no touch and confirms a value: converted to a tap here it would be
        // neither. It runs as its own command.
        guard !semanticPress else {
            throw CLIError(errorDescription: "tap --semantic-press is not a batch step. Run it as its own command.", code: .invalidArguments)
        }
        let resolution: TapResolution
        let resolvedRoots: [AccessibilityElement]?

        if let pointX, let pointY {
            resolution = TapResolution(point: (x: pointX, y: pointY), isSwitchLikeControl: false)
            resolvedRoots = nil
        } else {
            let query: AccessibilityQuery
            if let elementID {
                query = .id(elementID)
            } else if let elementLabel {
                query = .label(elementLabel)
            } else if let elementValue {
                query = .value(elementValue)
            } else {
                throw CLIError(errorDescription: "Unexpected state: no coordinates and no element query.", code: .invalidArguments)
            }

            let resolved = try await resolveBatchTapPoint(
                query: query,
                context: context,
                elementType: elementType,
                logger: logger
            )
            resolution = resolved.resolution
            resolvedRoots = resolved.roots
        }

        let physicalPoint = try await context.inputPoint(resolution.point, roots: resolvedRoots, logger: logger)

        let style = resolvedTapStyle(for: resolution, context: context)
        switch style {
        case .physical:
            return [.physicalTap(point: physicalPoint, preDelay: preDelay, postDelay: postDelay)]
        case .simulator:
            let tapEvent = FBSimulatorHIDEvent.tapAt(x: physicalPoint.x, y: physicalPoint.y)
            return [.hidMergeable(buildDelayedEvent(preDelay: preDelay, mainEvent: tapEvent, postDelay: postDelay))]
        case .automatic:
            throw CLIError(errorDescription: "Unexpected tap style resolution.", code: .invalidArguments)
        }
    }
}

extension Swipe: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        guard let startX, let startY, let endX, let endY else {
            throw ValidationError("Batch swipe requires all four coordinates.")
        }
        let swipeDuration = duration ?? 1.0
        let swipeDelta = delta ?? 50.0
        try context.validateSwipeAllocation(from: (x: startX, y: startY), to: (x: endX, y: endY),
            duration: swipeDuration, delta: swipeDelta)
        let physicalPoints = try await context.inputPoints(
            [(x: startX, y: startY), (x: endX, y: endY)], logger: logger)
        return [.hidMergeable(hidEvent(from: physicalPoints[0], to: physicalPoints[1],
            duration: swipeDuration, delta: swipeDelta))]
    }
}

extension Gesture: BatchConvertible {
    var batchInputMode: SimulatorInputMode { selectedInput.mode }
    var batchAgentModeEnabled: Bool { agentMode.enabled }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        guard case let .preset(preset) = gesture else {
            throw ValidationError("gesture \(gesture.argumentName) is not supported in batch steps; only presets such as scroll-up are. Run it as its own command.")
        }
        // Explicit overrides, then the display the broker's batch measured. A batch on a simulator the
        // broker does not take measures none, so it keeps 390x844 as before.
        let swipe = try legacySwipe(preset, measured: context.duoLogicalSize)
        try context.validateSwipeAllocation(from: (x: swipe.startX, y: swipe.startY),
            to: (x: swipe.endX, y: swipe.endY), duration: swipe.duration, delta: swipe.delta)
        return [.hidMergeable(swipe.event(preDelay: preDelay, postDelay: postDelay))]
    }
}

extension Draw: BatchConvertible {
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    /// One composite for the whole stroke, between its delays. A Duo batch owns the measured display.
    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        let stroke: [CGPoint]
        if let size = context.duoLogicalSize, context.duoOwner != nil {
            try TouchStroke.requireInside(strokePoints, width: size.width, height: size.height)
            stroke = strokePoints
        } else {
            stroke = try await Self.directPoints(strokePoints, simulatorUDID: context.simulatorUDID, logger: logger)
        }
        return [.hostSleep(preDelay ?? 0), .hidBarrier(directEvent(through: stroke)), .hostSleep(postDelay ?? 0)]
    }
}

extension Touch: BatchConvertible {
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        guard !agentMode.enabled else {
            throw ValidationError("Agent mode requires standalone commands and is not supported in batch steps.")
        }
        guard let pointX, let pointY else { throw ValidationError("Batch touch requires -x and -y.") }
        let physicalPoint = try await context.inputPoint((x: pointX, y: pointY), logger: logger)

        let touchDownEvent = FBSimulatorHIDEvent.touch(direction: .down, x: physicalPoint.x, y: physicalPoint.y)
        let touchUpEvent = FBSimulatorHIDEvent.touch(direction: .up, x: physicalPoint.x, y: physicalPoint.y)

        if touchDown && touchUp {
            return Self.pressPrimitives(down: touchDownEvent, up: touchUpEvent,
                hold: delay ?? TapTiming.defaultHoldDuration, duo: context.duoOwner != nil)
        }

        if touchDown {
            return [.hidMergeable(touchDownEvent)]
        }

        if context.duoOwner != nil { return [.duoTouchUp(point: physicalPoint)] }
        return [.hidMergeable(touchUpEvent)]
    }

    /// A complete press. The Duo owner keeps its connection across the parts and times the hold
    /// itself. The legacy session waits after every event it sends, 380 ms on DTUHID, so its press
    /// is one event and that wait follows the UP: with the DOWN sent on its own it sat inside the
    /// hold, and a 0.1 s press lasted about 0.53 s (#108).
    static func pressPrimitives(down: FBSimulatorHIDEvent, up: FBSimulatorHIDEvent, hold: Double,
                                duo: Bool) -> [BatchPrimitive] {
        guard !duo else { return [.hidBarrier(down), .hostSleep(hold), .hidBarrier(up)] }
        return [.hidBarrier(.composite([down] + (hold > 0 ? [.delay(hold)] : []) + [up]))]
    }
}

extension Button: BatchConvertible {
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        [.hidMergeable(hidEvent)]
    }
}

extension Key: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        [.hidMergeable(hidEvent)]
    }
}

extension KeySequence: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        [.hidMergeable(try hidEvent())]
    }
}

extension KeyCombo: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        [.hidMergeable(try hidEvent())]
    }
}

extension Type: BatchConvertible {
    var batchAgentModeEnabled: Bool { agentMode.enabled }
    var batchInputMode: SimulatorInputMode { selectedInput.mode }

    func toBatchPrimitives(context: BatchContext, logger: AxeLogger) async throws -> [BatchPrimitive] {
        let inputText: String
        switch (text, useStdin, inputFile) {
        case (let positionalText?, false, nil):
            inputText = positionalText
        case (nil, true, nil):
            if context.duoOwner != nil {
                inputText = try await BatchStandardInput.read(context: context)
            } else {
                inputText = readFromStdin()
            }
        case (nil, false, let file?):
            inputText = try readFromFile(file)
        default:
            throw CLIError(errorDescription: "Invalid input configuration.", code: .invalidArguments)
        }

        let hidEvents = try TypingLayout.resolve(layout ?? TypingLayout.automatic, simulatorUDID: context.simulatorUDID) { logger.info().log($0) }
            .events(for: inputText)
        guard !hidEvents.isEmpty else {
            return []
        }

        switch context.typeSubmissionMode {
        case .composite:
            return [.hidMergeable(FBSimulatorHIDEvent.composite(hidEvents))]
        case .chunked:
            let chunkSize = max(1, context.typeChunkSize)
            var primitives: [BatchPrimitive] = []
            var start = 0
            while start < hidEvents.count {
                let end = min(start + chunkSize, hidEvents.count)
                let chunkEvents = Array(hidEvents[start..<end])
                primitives.append(.hidBarrier(FBSimulatorHIDEvent.composite(chunkEvents)))
                start = end
            }
            return primitives
        }
    }
}
