import Foundation

@MainActor
struct AccessibilityPoller {
    static func resolveWithPolling(
        query: AccessibilityQuery,
        simulatorUDID: String,
        waitTimeout: TimeInterval,
        pollInterval: TimeInterval,
        elementType: String? = nil,
        logger: AxeLogger
    ) async throws -> TapResolution {
        var context: AccessibilityFetcher.ReadContext?
        let resolution = try await pollForResolution(
            query: query,
            waitTimeout: waitTimeout,
            pollInterval: pollInterval,
            elementType: elementType,
            logger: logger,
            resolver: AccessibilityTargetResolver.resolveTap
        ) {
            let read = try await AccessibilityFetcher.fetchSelectorTree(for: simulatorUDID, logger: logger)
            context = read.context
            return read.roots
        }
        if let target = resolution.element, let context {
            try await requireOnTop(target, at: resolution.point, on: context, logger: logger)
        }
        return resolution
    }

    /// A selector tap sends nothing unless a lookup at its tap point finds the element, as on a physical
    /// device: content scrolled under a navigation bar took the bar's tap and reported success. The rule
    /// is scroll-until's (`AccessibilityTargetResolver.owns`). A lookup that fails lets the tap through.
    static func requireOnTop(_ target: AccessibilityElement, at point: (x: Double, y: Double),
                             on context: AccessibilityFetcher.ReadContext, logger: AxeLogger) async throws {
        let hit: [AccessibilityElement]
        do {
            hit = try await AccessibilityFetcher.fetchAccessibilityElements(
                at: AccessibilityPoint(x: point.x, y: point.y), on: context, logger: logger)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.info().log("The tap point could not be looked up, so the tap goes ahead: \(error)")
            return
        }
        guard AccessibilityTargetResolver.owns(target, hit: hit) else {
            throw ElementResolutionError.covered(by: hit.first.map(AccessibilityTargetResolver.describe))
        }
    }

    static func resolveElementWithPolling(
        query: AccessibilityQuery,
        simulatorUDID: String,
        waitTimeout: TimeInterval,
        pollInterval: TimeInterval,
        elementType: String? = nil,
        logger: AxeLogger
    ) async throws -> AccessibilityMatch {
        try await pollForResolution(
            query: query,
            waitTimeout: waitTimeout,
            pollInterval: pollInterval,
            elementType: elementType,
            logger: logger,
            resolver: AccessibilityTargetResolver.resolveElement
        ) {
            try await AccessibilityFetcher.fetchAccessibilityElements(for: simulatorUDID, logger: logger)
        }
    }

    static func pollForResolution(
        query: AccessibilityQuery,
        waitTimeout: TimeInterval,
        pollInterval: TimeInterval,
        elementType: String?,
        logger: AxeLogger,
        rootsFetcher: () async throws -> [AccessibilityElement]
    ) async throws -> TapResolution {
        try await pollForResolution(
            query: query,
            waitTimeout: waitTimeout,
            pollInterval: pollInterval,
            elementType: elementType,
            logger: logger,
            resolver: AccessibilityTargetResolver.resolveTap,
            rootsFetcher: rootsFetcher
        )
    }

    private static func pollForResolution<T>(
        query: AccessibilityQuery,
        waitTimeout: TimeInterval,
        pollInterval: TimeInterval,
        elementType: String?,
        logger: AxeLogger,
        resolver: ([AccessibilityElement], AccessibilityQuery, String?) throws -> T,
        rootsFetcher: () async throws -> [AccessibilityElement]
    ) async throws -> T {
        let roots = try await rootsFetcher()
        do {
            return try resolver(roots, query, elementType)
        } catch let error as ElementResolutionError where error.isNotFound && waitTimeout > 0 {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(waitTimeout)

            var lastError = error
            while clock.now < deadline {
                logger.info().log("Element not found, retrying in \(pollInterval)s…")
                try await Task.sleep(for: .seconds(pollInterval))

                let freshRoots = try await rootsFetcher()
                do {
                    return try resolver(freshRoots, query, elementType)
                } catch let retryError as ElementResolutionError where retryError.isNotFound {
                    lastError = retryError
                    continue
                }
            }

            throw lastError
        }
    }
}
