import ArgumentParser
import Foundation
import FBSimulatorControl

struct Slider: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Set a slider to a percentage and confirm the new value.",
        discussion: """
        Find the slider with --id or --label. Simulators only. With --input-mode selected or --agent, --endpoint can replace --value; with --agent, --ref replaces --id and --label.

        Examples:
          axe slider --id volume --value 75 --udid <UDID>
          axe slider --label Brightness --value 30 --wait-timeout 5 --udid <UDID>
          axe slider --input-mode selected --id volume --endpoint maximum --udid <UDID>
        """
    )

    private static let directDragSteps = 120
    private static let directDragDuration: TimeInterval = 2.4
    private static let directDragInitialHold: TimeInterval = 0.05
    private static let directDragFinalHold: TimeInterval = 0.2
    private static let verificationTimeout: TimeInterval = 1.5
    private static let verificationPollInterval: TimeInterval = 0.1
    private static let verificationStabilityDelay: TimeInterval = 0.3
    private static let valueTolerance = 0.0007
    private static let alreadyAtTargetTolerance = valueTolerance
    private static let lowRangeCoordinateOffset = 0.0268
    private static let highRangeCoordinateOffset = 0.0271

    @Option(name: [.customLong("id")], help: "Find the slider by accessibility identifier.")
    var elementID: String?

    @Option(name: [.customLong("label")], help: "Find the slider by accessibility label.")
    var elementLabel: String?

    @Option(name: [.customLong("element-type")], help: "Only match elements of this exact accessibility type, usually Slider.")
    var elementType: String?

    @Option(name: [.customLong("value")], help: "Target value as a percentage, 0 to 100.")
    var value: Double?

    @Option(name: .customLong("endpoint"), help: "Selected input or --agent only: move to the minimum or maximum.")
    var endpoint: SelectedSliderEndpoint?

    @OptionGroup var selectedInput: SelectedInputOptions
    @OptionGroup var selectedOutput: SelectedOutputOptions
    @OptionGroup var selectedAX: SelectedAXOptions
    @OptionGroup var agentMode: AgentModeOptions

    @Option(name: .customLong("wait-timeout"), help: "Seconds to wait for the slider to appear.")
    var waitTimeout: Double = 0

    @Option(name: .customLong("poll-interval"), help: "Seconds between accessibility reads while waiting.")
    var pollInterval: Double = 0.25

    @Option(name: .customLong("udid"), help: "UDID of the simulator.")
    var simulatorUDID: String

    @OptionGroup var deviceSet: SimulatorDeviceSetOptions

    func validate() throws {
        if AutomationTarget.isPhysicalInputUDID(simulatorUDID) { return }
        try agentMode.validate()
        if let value, !value.isFinite || !(0...100).contains(value) {
            throw ValidationError("--value must be a finite number between 0 and 100.")
        }
        if agentMode.enabled {
            try AgentModeCommandAdapter.validateContext(input: selectedInput, expectedPID: selectedAX.expectedPID)
            guard agentMode.elementRef != nil, (endpoint != nil) != (value != nil),
                  elementID == nil, elementLabel == nil, elementType == nil,
                  waitTimeout == 0, pollInterval == 0.25 else {
                throw ValidationError("Agent slider requires --snapshot-id, --ref and exactly one --endpoint or --value, with no selector or polling overrides.")
            }
            return
        }
        try selectedInput.validate()
        try selectedAX.validate(allowed: selectedInput.mode == .selected)
        if selectedInput.mode == .selected {
            guard (endpoint != nil) != (value != nil),
                  waitTimeout == 0, pollInterval == 0.25 else {
                throw ValidationError("Selected slider requires exactly one --id or --label and exactly one --endpoint or --value, without polling overrides.")
            }
            if let elementType, elementType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ValidationError("--element-type must not be empty.")
            }
        } else {
            guard endpoint == nil, value != nil else { throw ValidationError("Legacy slider requires --value and does not accept --endpoint.") }
        }
        let selectorCount = [elementID != nil, elementLabel != nil].filter { $0 }.count
        guard selectorCount == 1 else {
            throw ValidationError("Use exactly one of --id or --label to target a slider.")
        }

        if let elementID, elementID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ValidationError("--id must not be empty.")
        }
        if let elementLabel, elementLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ValidationError("--label must not be empty.")
        }

        guard waitTimeout >= 0 else {
            throw ValidationError("--wait-timeout must be non-negative.")
        }
        if waitTimeout > 0 {
            guard pollInterval > 0 else {
                throw ValidationError("--poll-interval must be greater than 0 when --wait-timeout is active.")
            }
        }
    }

    func selectedRequest() throws -> SelectedHIDRequest {
        let nativeEndpoint = endpoint?.libraryValue ?? value.flatMap(SelectedAXRequest.endpoint(forPercentage:))
        return try selectedAX.request(input: selectedInput, kind: nativeEndpoint == nil ? .sliderPercentage : .sliderEndpoint,
            selectorKind: elementID != nil ? .id : .label, selectorValue: elementID ?? elementLabel, endpoint: nativeEndpoint,
            elementType: elementType, percentage: nativeEndpoint == nil ? value : nil)
    }

    func run() async throws {
        if agentMode.enabled {
            try validate()
            let mode = AgentModeRequest(kind: value == nil ? .sliderEndpoint : .sliderPercentage, expectedPID: selectedAX.expectedPID,
                snapshotID: agentMode.snapshotID, ref: agentMode.elementRef, sliderEndpoint: endpoint?.libraryValue, sliderPercentage: value)
            try await AgentModeCommandAdapter.send(AgentModeCommandAdapter.request(mode, input: selectedInput), simulatorUDID: simulatorUDID)
            return
        }
        if let device = try await AutomationTarget.physicalInputDevice(udid: simulatorUDID) {
            try await runOnDevice(device)
            return
        }
        if selectedInput.mode == .selected {
            let request = try selectedRequest()
            try SelectedHIDBroker.printResponse(SelectedHIDBroker.send(request, simulatorUDID: simulatorUDID),
                verbose: selectedOutput.verbose)
            return
        }
        guard let value else { throw ValidationError("Legacy slider requires --value.") }
        let logger = AxeLogger()
        try await setup(logger: logger)
        try await performGlobalSetup(logger: logger)

        let query = try accessibilityQuery()
        let targetNormalized = value / 100.0

        let match = try await AccessibilityPoller.resolveElementWithPolling(
            query: query,
            simulatorUDID: simulatorUDID,
            waitTimeout: waitTimeout,
            pollInterval: pollInterval,
            elementType: elementType,
            logger: logger
        )

        let observedValue = try await setAndVerifySliderValue(
            initialMatch: match,
            query: query,
            targetNormalized: targetNormalized,
            logger: logger
        )

        logger.info().log("Slider set completed successfully")
        CLIOutput.message("✓ Slider set to \(formatPercent(value)) successfully (AXValue: \(observedValue))")
    }

    /// A physical device's slider: found by its ID or label in whichever app on screen holds it, and
    /// dragged by one held finger until its own value says it is there (`PhysicalSlider`).
    @MainActor
    private func runOnDevice(_ device: CoreDevice) async throws {
        guard selectedInput.mode == .legacy, selectedInput.screenID == nil, selectedInput.screenUUID == nil,
              selectedAX.expectedPID == nil, waitTimeout == 0 else {
            throw AutomationTarget.unsupportedOnDevice("A physical device's slider takes --id or --label and --value or --endpoint, without selected display, process or wait options.")
        }
        let percent: Double
        if let value { percent = value }
        else if let endpoint { percent = endpoint.libraryValue == .maximum ? 100 : 0 }
        else { throw ValidationError("Supply --value or --endpoint.") }
        guard let selector = elementID ?? elementLabel else { throw ValidationError("Supply --id or --label.") }
        let kind: SelectedAXRequest.SelectorKind = elementID != nil ? .id : .label
        let type = elementType
        let response = try await PhysicalDeviceInput.withSession(for: device) { input in
            try await input.setSlider(selector: kind, value: selector, elementType: type, percent: percent)
        }
        if let message = response.error {
            throw CLIOutputFailure(code: response.agent?.error?.code ?? response.errorCode ?? "sliderFailed", message: message)
        }
        let reached = response.ax?.sliderValue?.finalValue
        CLIOutput.message("✓ Slider set to \(formatPercent(percent)) successfully"
            + (reached.map { " (value read back: \(formatPercent($0)))" } ?? ""))
    }

    private func accessibilityQuery() throws -> AccessibilityQuery {
        if let elementID {
            return .id(elementID)
        }
        if let elementLabel {
            return .label(elementLabel)
        }
        throw CLIError(errorDescription: "Unexpected state: no slider selector.", code: .invalidArguments)
    }

    private func makeDragPlan(
        for element: AccessibilityElement,
        applicationFrame: AccessibilityElement.Frame?,
        targetNormalized: Double
    ) throws -> SliderDragPlan {
        guard element.isSliderLikeControl else {
            let typeDescription = element.type ?? element.role ?? "unknown"
            throw CLIError(errorDescription: "Matched element is not a slider (type: \(typeDescription)). Use --element-type Slider or a more specific --id/--label selector.", code: .elementNotFound)
        }
        guard let frame = element.frame else {
            throw ElementResolutionError.invalidFrame(reason: "Matched slider has no frame.")
        }
        guard frame.width > 0, frame.height > 0 else {
            throw ElementResolutionError.invalidFrame(reason: "Matched slider has an invalid frame size (\(frame.width)x\(frame.height)).")
        }

        let currentNormalized = try parseNormalizedAXValue(element.normalizedValue)
        let centerY = frame.y + (frame.height / 2.0)
        let commandedNormalized = Self.commandedNormalizedValue(
            currentNormalized: currentNormalized,
            targetNormalized: targetNormalized
        )
        let nominalStartX = frame.x + (frame.width * currentNormalized)
        let startX = dragStartX(
            frame: frame,
            nominalStartX: nominalStartX,
            currentNormalized: currentNormalized,
            targetNormalized: targetNormalized
        )
        let fingerOffsetFromNominalStart = startX - nominalStartX
        let rawEndX = frame.x + (frame.width * commandedNormalized) + fingerOffsetFromNominalStart
        let endX = Self.clampedDragEndX(rawEndX, applicationFrame: applicationFrame)
        return SliderDragPlan(
            logicalStart: (x: startX, y: centerY),
            logicalEnd: (x: endX, y: centerY),
            currentNormalized: currentNormalized,
            targetNormalized: targetNormalized,
            commandedNormalized: commandedNormalized
        )
    }

    private func setAndVerifySliderValue(
        initialMatch: AccessibilityMatch,
        query: AccessibilityQuery,
        targetNormalized: Double,
        logger: AxeLogger
    ) async throws -> String {
        let resolvedIdentifier = initialMatch.element.AXUniqueId.flatMap { identifier in
            identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : identifier
        }
        let endpoint = SelectedAXRequest.endpoint(forPercentage: targetNormalized * 100)
        // Numeric endpoints use the verified semantic endpoint route where the owned route is
        // available, as selected and agent modes do. Elsewhere they keep the existing HID drag,
        // so an endpoint never adds a refusal that the drag did not have.
        // The owned route is bound to the match's application by process, so the slider can be in
        // either half of split view or in any window on an iPad.
        let ownedDisplay: ActivePanelIdentity?
        if endpoint != nil {
            ownedDisplay = try? await OrdinaryBrokerInput.captureSliderDisplay(
                simulatorUDID: simulatorUDID, hasStableIdentifier: resolvedIdentifier != nil, logger: logger)
        } else if targetNormalized > 0, targetNormalized < 1 {
            ownedDisplay = try await OrdinaryBrokerInput.captureSliderDisplay(
                simulatorUDID: simulatorUDID, hasStableIdentifier: resolvedIdentifier != nil, logger: logger)
        } else {
            ownedDisplay = nil
        }
        // The owned route says how closely it set the value; a short slider has fewer values than 0.07 % apart.
        var tolerance = Self.valueTolerance
        if let display = ownedDisplay {
            guard let expectedPID = initialMatch.applicationPID, expectedPID > 0 else {
                throw CLIError(errorDescription: "Slider requires one current frontmost application PID before input.", code: .rejectedBeforeInput)
            }
            let verified = try await performOwnedSlider(endpoint: endpoint, targetNormalized: targetNormalized,
                display: display, expectedPID: expectedPID, resolvedIdentifier: resolvedIdentifier, logger: logger)
            tolerance = max(tolerance, verified ?? 0)
        } else {
            let dragPlan = try makeDragPlan(
                for: initialMatch.element,
                applicationFrame: initialMatch.applicationFrame,
                targetNormalized: targetNormalized
            )
            logger.info().log(
                "Setting slider \(initialMatch.selectorDescription) from AXValue \(formatNormalized(dragPlan.currentNormalized)) toward \(formatNormalized(dragPlan.targetNormalized)) with low-level HID drag"
            )

            if abs(dragPlan.currentNormalized - targetNormalized) > Self.alreadyAtTargetTolerance {
                try await performSliderDrag(dragPlan, logger: logger)
            }
        }

        let observedValue = try await pollObservedSliderValue(
            query: query,
            targetNormalized: targetNormalized,
            tolerance: tolerance,
            logger: logger
        )
        guard observedValue.isWithinTolerance else {
            throw CLIError(
                errorDescription: "Slider value did not reach requested value \(formatPercent(targetNormalized * 100)) after direct drag. Observed AXValue: \(observedValue.rawValue ?? "none").", code: .inputFailed
            )
        }
        return observedValue.rawValue ?? formatNormalized(observedValue.normalizedValue)
    }

    /// One owned-route request: a semantic endpoint, or an interior value with native feedback.
    /// Returns the tolerance the route verified the value to, as a fraction of the range, when it gave one.
    private func performOwnedSlider(
        endpoint: FBSimulatorSliderEndpoint?,
        targetNormalized: Double,
        display: ActivePanelIdentity,
        expectedPID: Int32,
        resolvedIdentifier: String?,
        logger: AxeLogger
    ) async throws -> Double? {
        // Keep the raw selector for discovery and polling. Bind native input to its resolved ID.
        let selectorKind: SelectedAXRequest.SelectorKind = resolvedIdentifier != nil || elementID != nil ? .id : .label
        let selectorValue = resolvedIdentifier ?? elementID ?? elementLabel
        let ax = SelectedAXRequest(kind: endpoint == nil ? .sliderPercentage : .sliderEndpoint,
            expectedPID: expectedPID, endpoint: endpoint,
            selectorKind: selectorKind, selectorValue: selectorValue,
            preDelay: 0, postDelay: 0, elementType: elementType,
            percentage: endpoint == nil ? targetNormalized * 100 : nil)
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: display.displayID, screenUUID: display.uniqueID, operation: .complete, token: nil,
            payload: .ax(ax))
        if let endpoint {
            logger.info().log("Slider uses the native \(endpoint.rawValue) endpoint route on its measured active display")
        } else {
            logger.info().log("Slider uses current native value feedback on its measured active display")
        }
        let response = try SelectedHIDBroker.send(request, simulatorUDID: simulatorUDID)
        // The plain result line follows; the owned-route receipt stays behind --verbose.
        if selectedOutput.verbose { try CLIOutput.writeJSON(response) }
        // An endpoint of a slider with no native value range comes back as a dragged value.
        let dragged = response.ax?.sliderValue?.phase == "frameDrag"
        let outcome = endpoint == nil || dragged ? response.ax?.sliderValue?.outcome : response.ax?.slider?.outcome
        let accepted: Set<String> = endpoint == nil || dragged ? ["reached", "alreadyAtValue"] : ["endpointObserved", "alreadyAtEndpoint"]
        guard response.error == nil, response.cleanup != "uncertain", response.quarantine == nil,
              let outcome, accepted.contains(outcome) else {
            if SelectedInputOutput.failed(response) { throw SelectedInputOutput.failure(response) }
            // A clean reply whose slider outcome is not a success; --verbose prints it.
            let sent = response.enqueuedEventCount == 0 ? "No input was sent." : CLIErrorMapping.someInputSent
            throw CLIOutputFailure(code: response.ax?.failure?.rawValue ?? "sliderFailed",
                message: "The slider did not reach \(formatPercent(targetNormalized * 100)). \(sent)")
        }
        guard let value = response.ax?.sliderValue, let tolerance = value.tolerance,
              let minimum = value.domainMinimum, let maximum = value.domainMaximum, maximum > minimum else { return nil }
        return tolerance / (maximum - minimum)
    }

    private func performSliderDrag(_ dragPlan: SliderDragPlan, logger: AxeLogger) async throws {
        // The drag planned here goes through the broker on every simulator it takes, with the same
        // steps and rests; only the slider's lookup by label stays on this side.
        if let context = try await OrdinaryBrokerInput.captureRoute(
            simulatorUDID: simulatorUDID, preDelay: nil, logger: logger
        )?.context {
            let path = SelectedHIDPath(kind: .drag, startX: dragPlan.logicalStart.x, startY: dragPlan.logicalStart.y,
                endX: dragPlan.logicalEnd.x, endY: dragPlan.logicalEnd.y, duration: Self.directDragDuration,
                steps: Self.directDragSteps, hold: Self.directDragInitialHold, finalHold: Self.directDragFinalHold,
                generator: .ordinary)
            try await OrdinaryBrokerInput.perform(path: path, context: context, simulatorUDID: simulatorUDID,
                postDelay: nil, logger: logger, verbose: selectedOutput.verbose)
            return
        }
        let physicalPoints = try await OrientationAwareCoordinates.translateBatch(
            points: [dragPlan.logicalStart, dragPlan.logicalEnd],
            for: simulatorUDID,
            logger: logger
        )
        let physicalStart = physicalPoints[0]
        let physicalEnd = physicalPoints[1]

        try await HIDInteractor.performCompositeDrag(
            from: physicalStart,
            to: physicalEnd,
            duration: Self.directDragDuration,
            steps: Self.directDragSteps,
            initialHold: Self.directDragInitialHold,
            finalHold: Self.directDragFinalHold,
            for: simulatorUDID,
            logger: logger
        )
    }

    private func resolveSliderElement(query: AccessibilityQuery, logger: AxeLogger) async throws -> AccessibilityMatch {
        let roots = try await AccessibilityFetcher.fetchAccessibilityElements(for: simulatorUDID, logger: logger)
        let match = try AccessibilityTargetResolver.resolveElement(
            roots: roots,
            query: query,
            elementType: elementType
        )
        guard match.element.isSliderLikeControl else {
            throw CLIError(errorDescription: "Matched element is no longer a slider.", code: .screenChanged)
        }
        return match
    }

    private func pollObservedSliderValue(
        query: AccessibilityQuery,
        targetNormalized: Double,
        tolerance: Double,
        logger: AxeLogger
    ) async throws -> SliderObservedValue {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(Self.verificationTimeout)
        var lastObservedValue: SliderObservedValue?

        repeat {
            let match = try await resolveSliderElement(query: query, logger: logger)
            let rawValue = match.element.normalizedValue
            let normalizedValue = try parseNormalizedAXValue(rawValue)
            let observedValue = SliderObservedValue(
                match: match,
                rawValue: rawValue,
                normalizedValue: normalizedValue,
                isWithinTolerance: abs(normalizedValue - targetNormalized) <= tolerance + 1e-9
            )
            if observedValue.isWithinTolerance {
                try await Task.sleep(for: .seconds(Self.verificationStabilityDelay))
                if clock.now >= deadline {
                    return observedValue
                }
                let stableMatch = try await resolveSliderElement(query: query, logger: logger)
                let stableRawValue = stableMatch.element.normalizedValue
                let stableNormalizedValue = try parseNormalizedAXValue(stableRawValue)
                let stableObservedValue = SliderObservedValue(
                    match: stableMatch,
                    rawValue: stableRawValue,
                    normalizedValue: stableNormalizedValue,
                    isWithinTolerance: abs(stableNormalizedValue - targetNormalized) <= tolerance + 1e-9
                )
                if stableObservedValue.isWithinTolerance {
                    return stableObservedValue
                }
                lastObservedValue = stableObservedValue
            } else {
                lastObservedValue = observedValue
            }

            if clock.now < deadline {
                try await Task.sleep(for: .seconds(Self.verificationPollInterval))
            }
        } while clock.now < deadline

        if let lastObservedValue {
            return lastObservedValue
        }
        throw CLIError(errorDescription: "Slider value could not be verified because AXValue was unavailable after dragging.", code: .readFailed)
    }

    private func dragStartX(
        frame: AccessibilityElement.Frame,
        nominalStartX: Double,
        currentNormalized: Double,
        targetNormalized: Double
    ) -> Double {
        guard currentNormalized >= 1.0 - Self.valueTolerance, targetNormalized < currentNormalized else {
            return nominalStartX
        }
        return nominalStartX - (frame.height / 2.0)
    }

    static func commandedNormalizedValue(currentNormalized: Double, targetNormalized: Double) -> Double {
        if abs(currentNormalized - targetNormalized) <= Self.alreadyAtTargetTolerance {
            return currentNormalized
        }
        if targetNormalized < currentNormalized {
            return targetNormalized - Self.lowRangeCoordinateOffset
        }
        return targetNormalized + Self.highRangeCoordinateOffset
    }

    static func clampedDragEndX(
        _ x: Double,
        applicationFrame: AccessibilityElement.Frame?
    ) -> Double {
        guard let applicationFrame, applicationFrame.width > 0 else {
            return x
        }
        return min(max(x, applicationFrame.x), applicationFrame.x + applicationFrame.width)
    }

    private func parseNormalizedAXValue(_ rawValue: String?) throws -> Double {
        guard let rawValue else {
            throw CLIError(errorDescription: "Matched slider does not expose a numeric AXValue, so AXe cannot deterministically set it.", code: .elementNotFound)
        }

        let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else {
            throw CLIError(errorDescription: "Matched slider does not expose a numeric AXValue, so AXe cannot deterministically set it.", code: .elementNotFound)
        }

        let isPercent = trimmedValue.hasSuffix("%")
        let numericText = trimmedValue.replacingOccurrences(of: "%", with: "")
        guard let parsedValue = Double(numericText.trimmingCharacters(in: .whitespacesAndNewlines)), parsedValue.isFinite else {
            throw CLIError(errorDescription: "Matched slider does not expose a numeric AXValue, so AXe cannot deterministically set it.", code: .elementNotFound)
        }

        let normalizedValue = isPercent || parsedValue > 1.0 ? parsedValue / 100.0 : parsedValue
        guard (0...1).contains(normalizedValue) else {
            throw CLIError(errorDescription: "Matched slider AXValue is outside the supported 0...100 range: \(rawValue).", code: .elementNotFound)
        }
        return normalizedValue
    }

    private func formatPercent(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }

    private func formatNormalized(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}

private struct SliderDragPlan {
    let logicalStart: (x: Double, y: Double)
    let logicalEnd: (x: Double, y: Double)
    let currentNormalized: Double
    let targetNormalized: Double
    let commandedNormalized: Double
}

private struct SliderObservedValue {
    let match: AccessibilityMatch
    let rawValue: String?
    let normalizedValue: Double
    let isWithinTolerance: Bool
}
