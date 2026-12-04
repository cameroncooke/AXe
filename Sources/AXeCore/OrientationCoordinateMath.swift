import Foundation

public enum OrientationCoordinateMath {
    public enum Orientation: String, CaseIterable, Codable, Sendable {
        case portrait
        case portraitUpsideDown
        case landscape
        case landscapeFlipped

        public var isLandscape: Bool {
            self == .landscape || self == .landscapeFlipped
        }
    }

    public static func translateToPhysical(
        x: Double,
        y: Double,
        orientation: Orientation,
        portraitWidth: Double,
        portraitHeight: Double
    ) -> (x: Double, y: Double) {
        switch orientation {
        case .portrait:
            return (x, y)

        case .portraitUpsideDown:
            return (x: portraitWidth - x, y: portraitHeight - y)

        case .landscape:
            return (x: y, y: portraitHeight - x)

        case .landscapeFlipped:
            return (x: portraitWidth - y, y: x)
        }
    }
}
