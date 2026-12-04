import ArgumentParser
import Foundation

enum AXCachePolicy: String, CaseIterable, ExpressibleByArgument {
    case perBatch
    case perStep
    case none
}

enum TypeSubmissionMode: String, CaseIterable, ExpressibleByArgument {
    case chunked
    case composite
}

@MainActor
final class BatchContext {
    let simulatorUDID: String
    let axCachePolicy: AXCachePolicy
    let typeSubmissionMode: TypeSubmissionMode
    let typeChunkSize: Int
    let tapStyle: TapStyle
    let waitTimeout: TimeInterval
    let pollInterval: TimeInterval
    let owner: any OrdinaryBatchOwner
    /// The measured logical size of the display the batch owns, for omitted preset dimensions.
    let logicalSize: (width: Double, height: Double)

    private var cachedRoots: [AccessibilityElement]?

    init(
        simulatorUDID: String,
        axCachePolicy: AXCachePolicy,
        typeSubmissionMode: TypeSubmissionMode,
        typeChunkSize: Int,
        tapStyle: TapStyle = .automatic,
        waitTimeout: TimeInterval = 0,
        pollInterval: TimeInterval = 0.25,
        owner: any OrdinaryBatchOwner,
        logicalSize: (width: Double, height: Double)
    ) {
        self.simulatorUDID = simulatorUDID
        self.axCachePolicy = axCachePolicy
        self.typeSubmissionMode = typeSubmissionMode
        self.typeChunkSize = typeChunkSize
        self.tapStyle = tapStyle
        self.waitTimeout = waitTimeout
        self.pollInterval = pollInterval
        self.owner = owner
        self.logicalSize = logicalSize
    }

    func accessibilityRoots(logger: AxeLogger, forceRefresh: Bool = false) async throws -> [AccessibilityElement] {
        try await validateCurrentContext()
        switch axCachePolicy {
        case .none, .perStep:
            return try await AccessibilityFetcher.fetchAccessibilityElements(for: simulatorUDID, logger: logger)
        case .perBatch:
            if !forceRefresh, let cachedRoots {
                return cachedRoots
            }
            let roots = try await AccessibilityFetcher.fetchAccessibilityElements(for: simulatorUDID, logger: logger)
            cachedRoots = roots
            return roots
        }
    }

    func validateCurrentContext() async throws {
        do { try await owner.validateOrdinaryBatchContext() }
        catch { cachedRoots = nil; throw error }
    }

    func validateInputBoundary() async throws {
        do { try await owner.validateOrdinaryBatchBoundary() }
        catch { cachedRoots = nil; throw error }
    }

    func validateSwipeAllocation(from start: (x: Double, y: Double), to end: (x: Double, y: Double),
                                 duration: Double, delta: Double) throws {
        try SelectedHIDPath(kind: .swipe, startX: start.x, startY: start.y,
            endX: end.x, endY: end.y, duration: duration, delta: delta, generator: .ordinary).validate()
    }
}

