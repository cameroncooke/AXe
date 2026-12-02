import CoreGraphics
import Foundation
import FBSimulatorControl

/// The native pixel grid the slider's contact moves on, and what it means for frames and values.
enum SliderPixelGrid {
    /// A coordinate that is a rounding error away from a pixel boundary, moved onto it.
    ///
    /// A frame of an app in split view's right half, or in a window of its own, is the app's own frame
    /// plus the corner of its half or window, and that sum can differ in its last bits from the
    /// boundary the contact's own points are computed at: 482.33333333333337 + 24 is
    /// 506.33333333333337, and pixel 1519 of 3 to a point is 506.3333333333333, which a frame
    /// starting at the first would not contain.
    static func snapped(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale.isFinite, scale > 0, value.isFinite else { return value }
        let boundary = (value * scale).rounded() / scale
        return abs(boundary - value) < 1e-6 ? boundary : value
    }

    static func snapped(_ point: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: snapped(point.x, scale: scale), y: snapped(point.y, scale: scale))
    }

    static func snapped(_ frame: CGRect, scale: CGFloat) -> CGRect {
        let minX = snapped(frame.minX, scale: scale), minY = snapped(frame.minY, scale: scale)
        return CGRect(x: minX, y: minY, width: snapped(frame.maxX, scale: scale) - minX,
                      height: snapped(frame.maxY, scale: scale) - minY)
    }

    /// The first pixel boundary at or after a coordinate, as a pixel index.
    static func boundary(atOrAfter value: CGFloat, scale: CGFloat) -> CGFloat {
        let pixels = value * scale
        let nearest = pixels.rounded()
        return abs(pixels - nearest) < 1e-6 ? nearest : pixels.rounded(.up)
    }

    /// How close to the wanted value a slider can be set, in the slider's own units.
    ///
    /// A contact moves a pixel at a time and the value follows it, so a slider `width` points long
    /// has only as many values as pixels. The usual tolerance is 0.07 % of the range; on a slider
    /// shorter than about 730 pixels a value halfway between two pixels is further than that from
    /// both. Measured on an iPad window 405 points wide at 2 pixels to a point: the slider is 357
    /// points, its values are 100/714 apart, and 75 lies 0.07003 from 74.93 and from 75.07. So the
    /// tolerance is never less than just over half a pixel's worth of value.
    static func tolerance(domain: FBSimulatorSliderDomain, width: CGFloat, scale: CGFloat) -> Double {
        let pixels = Double(width * scale)
        guard pixels.isFinite, pixels > 0 else { return domain.tolerance }
        return max(domain.tolerance, (domain.maximum - domain.minimum) / pixels * 0.51)
    }
}
