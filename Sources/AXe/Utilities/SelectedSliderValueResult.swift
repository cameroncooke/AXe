import Foundation

/// Scalar physical value evidence; it does not expose raw native handles or app data.
struct SelectedSliderValueResult: Codable, Sendable {
    /// The route that set the value: "physicalOwnedValue" for a native slider, whose values are in
    /// the slider's own units, and "frameDrag" for a slider that gives no native range, which was
    /// dragged along its frame and whose values are percentages of that range.
    let phase: String
    let outcome: String
    let reason: String?
    let delivery: String
    let requestedPercent: Double
    let initialValue: Double?
    let finalValue: Double?
    let nativeTarget: Double?
    let domainMinimum: Double?
    let domainMaximum: Double?
    let tolerance: Double?
    let moves: Int
    let pickupReadPhases: Int
    let elapsedSeconds: Double
    let nativeReadDiagnostic: SliderValueNativeReadDiagnostic?
    let replayed = false

    init(phase: String = "physicalOwnedValue", outcome: String, reason: String?, delivery: String,
         requestedPercent: Double, initialValue: Double?, finalValue: Double?, nativeTarget: Double?,
         domainMinimum: Double?, domainMaximum: Double?, tolerance: Double?, moves: Int,
         pickupReadPhases: Int, elapsedSeconds: Double, nativeReadDiagnostic: SliderValueNativeReadDiagnostic?) {
        self.phase = phase; self.outcome = outcome; self.reason = reason; self.delivery = delivery
        self.requestedPercent = requestedPercent; self.initialValue = initialValue; self.finalValue = finalValue
        self.nativeTarget = nativeTarget; self.domainMinimum = domainMinimum; self.domainMaximum = domainMaximum
        self.tolerance = tolerance; self.moves = moves; self.pickupReadPhases = pickupReadPhases
        self.elapsedSeconds = elapsedSeconds; self.nativeReadDiagnostic = nativeReadDiagnostic
    }

    private enum CodingKeys: String, CodingKey {
        case phase, outcome, reason, delivery, requestedPercent, initialValue, finalValue, nativeTarget
        case domainMinimum, domainMaximum, tolerance, moves, pickupReadPhases, elapsedSeconds
        case nativeReadDiagnostic, replayed
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        phase = try values.decodeIfPresent(String.self, forKey: .phase) ?? "physicalOwnedValue"
        outcome = try values.decode(String.self, forKey: .outcome)
        reason = try values.decodeIfPresent(String.self, forKey: .reason)
        delivery = try values.decode(String.self, forKey: .delivery)
        requestedPercent = try values.decode(Double.self, forKey: .requestedPercent)
        initialValue = try values.decodeIfPresent(Double.self, forKey: .initialValue)
        finalValue = try values.decodeIfPresent(Double.self, forKey: .finalValue)
        nativeTarget = try values.decodeIfPresent(Double.self, forKey: .nativeTarget)
        domainMinimum = try values.decodeIfPresent(Double.self, forKey: .domainMinimum)
        domainMaximum = try values.decodeIfPresent(Double.self, forKey: .domainMaximum)
        tolerance = try values.decodeIfPresent(Double.self, forKey: .tolerance)
        moves = try values.decode(Int.self, forKey: .moves)
        pickupReadPhases = try values.decode(Int.self, forKey: .pickupReadPhases)
        elapsedSeconds = try values.decode(Double.self, forKey: .elapsedSeconds)
        nativeReadDiagnostic = try values.decodeIfPresent(SliderValueNativeReadDiagnostic.self, forKey: .nativeReadDiagnostic)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(phase, forKey: .phase)
        try values.encode(outcome, forKey: .outcome)
        try values.encodeIfPresent(reason, forKey: .reason)
        try values.encode(delivery, forKey: .delivery)
        try values.encode(requestedPercent, forKey: .requestedPercent)
        try values.encodeIfPresent(initialValue, forKey: .initialValue)
        try values.encodeIfPresent(finalValue, forKey: .finalValue)
        try values.encodeIfPresent(nativeTarget, forKey: .nativeTarget)
        try values.encodeIfPresent(domainMinimum, forKey: .domainMinimum)
        try values.encodeIfPresent(domainMaximum, forKey: .domainMaximum)
        try values.encodeIfPresent(tolerance, forKey: .tolerance)
        try values.encode(moves, forKey: .moves)
        try values.encode(pickupReadPhases, forKey: .pickupReadPhases)
        try values.encode(elapsedSeconds, forKey: .elapsedSeconds)
        try values.encodeIfPresent(nativeReadDiagnostic, forKey: .nativeReadDiagnostic)
        try values.encode(replayed, forKey: .replayed)
    }
}

struct SelectedSliderValueExecution {
    let receipt: SelectedSliderValueResult
    let outcome: String
    let error: String?
    let enqueuedEventCount: Int
    let cleanup: String
    /// The slider's first touch was refused because something else answers where it would go down.
    /// Nothing was sent.
    var covered = false
}

/// The broker keeps this owner beside its common lease. Uncertainty is sticky.
@MainActor
final class SelectedSliderValueOwner {
    private var retainedOperation: SelectedSliderValueOperation?

    func run(_ operation: SelectedSliderValueOperation, percent: Double) async -> SelectedSliderValueExecution {
        if retainedOperation != nil {
            let receipt = SelectedSliderValueResult(outcome: "failed",
                reason: "Slider input owner requires external recovery. Do not repeat input.",
                delivery: "uncertain", requestedPercent: percent, initialValue: nil, finalValue: nil,
                nativeTarget: nil, domainMinimum: nil, domainMaximum: nil, tolerance: nil,
                moves: 0, pickupReadPhases: 0, elapsedSeconds: 0, nativeReadDiagnostic: nil)
            return SelectedSliderValueExecution(receipt: receipt, outcome: "rejectedBeforeInput",
                error: receipt.reason, enqueuedEventCount: 0, cleanup: "uncertain")
        }
        retainedOperation = operation
        let result = await operation.run(percent: percent)
        if result.cleanup != "uncertain" { retainedOperation = nil }
        return result
    }

    /// A general broker clear cannot discard an uncertain read child or input owner.
    func clear() {
        guard retainedOperation?.requiresExternalRecovery != true else { return }
        retainedOperation = nil
    }
}
