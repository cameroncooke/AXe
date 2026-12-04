import ArgumentParser
import Foundation

enum TapStyle: String, CaseIterable, ExpressibleByArgument {
    case automatic
    case simulator
    case physical
}

struct TapResolution {
    let point: (x: Double, y: Double)
    let isSwitchLikeControl: Bool
    /// The element a selector tap aims at, for the check that nothing covers it.
    var element: AccessibilityElement? = nil
}

enum TapTiming {
    static let defaultHoldDuration: TimeInterval = 0.1
}
