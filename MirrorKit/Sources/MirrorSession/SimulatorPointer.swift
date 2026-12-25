import CoreGraphics
import Foundation
import MirrorCore
import MirrorProtocol

/// A pointer for the simulator, moved from a trackpad instead of by touching the picture. It is
/// for when the picture is out of reach or awkward to touch: an iPhone Duo standing on a table has
/// the picture on its upright half and the trackpad on the half lying flat.
///
/// The pointer is drawn by this app over the picture; the simulator knows nothing of it. A click
/// is a touch at the pointer, a drag is a touch that moves with it, and a two-finger scroll is a
/// swipe that starts at it. So it works on any simulator, iPhone or iPad, and through any host,
/// because all the Mac ever sees are the touches it already understands. What it does not do is
/// what only a real pointer can: hover effects, and the pointer shapes iPadOS draws itself.
@MainActor
public final class SimulatorPointer {
    /// Where the pointer is, as a share of the picture; nil while it is hidden.
    public private(set) var position: CGPoint?
    private var pressed = false
    private var scrollPoint: CGPoint?

    /// Shows the pointer, or hides it: where, and whether a touch is down at it.
    public var onChange: ((CGPoint?, Bool) -> Void)?
    /// Sends a touch: 1 down, 2 up, 4 move, at a share of the picture, at this time.
    public var send: ((UInt8, CGPoint, TimeInterval) -> Void)?
    /// The picture's size on this screen in points, so that a finger's travel on the trackpad is
    /// the pointer's travel on the picture.
    public var pictureSize: () -> CGSize = { .zero }

    /// How much further the pointer travels than the finger. The trackpad is smaller than the picture.
    private static let gain: CGFloat = 1.7

    public init() {}

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func share(of travel: CGPoint, gain: CGFloat) -> CGPoint {
        let size = pictureSize()
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: travel.x * gain / size.width, y: travel.y * gain / size.height)
    }

    private func moved(_ point: CGPoint, by change: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x + change.x)), y: min(1, max(0, point.y + change.y)))
    }

    /// The finger moved this far on the trackpad. A pointer that was hidden appears in the middle.
    public func move(by travel: CGPoint) {
        let place = moved(position ?? CGPoint(x: 0.5, y: 0.5), by: share(of: travel, gain: Self.gain))
        position = place
        if pressed { send?(4, place, Self.now()) }
        onChange?(place, pressed)
    }

    /// A tap on the trackpad: a touch down and up where the pointer is.
    public func click() {
        guard !pressed, scrollPoint == nil, let place = position else { return }
        send?(1, place, Self.now())
        onChange?(place, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            self.send?(2, place, Self.now())
            if !self.pressed { self.onChange?(self.position, false) }
        }
    }

    /// The finger has rested on the trackpad: a touch goes down at the pointer and moves with it,
    /// for dragging and for whatever a long press brings up.
    public func press() {
        guard !pressed, scrollPoint == nil else { return }
        let place = position ?? CGPoint(x: 0.5, y: 0.5)
        position = place
        pressed = true
        send?(1, place, Self.now())
        onChange?(place, true)
    }

    public func release() {
        guard pressed, let place = position else { return }
        pressed = false
        send?(2, place, Self.now())
        onChange?(place, false)
    }

    /// Two fingers on the trackpad: a swipe that starts at the pointer and follows the fingers, so
    /// the content moves the way they do. The pointer stays where it is.
    public func scrollBegan() {
        guard !pressed, scrollPoint == nil else { return }
        let place = position ?? CGPoint(x: 0.5, y: 0.5)
        position = place
        scrollPoint = place
        send?(1, place, Self.now())
        onChange?(place, false)
    }

    public func scroll(by travel: CGPoint) {
        guard let from = scrollPoint else { return }
        let place = moved(from, by: share(of: travel, gain: 1))
        scrollPoint = place
        send?(4, place, Self.now())
    }

    public func scrollEnded() {
        guard let place = scrollPoint else { return }
        scrollPoint = nil
        send?(2, place, Self.now())
    }

    /// Takes the pointer off the picture, lifting a touch it has down.
    public func hide() {
        release()
        scrollEnded()
        position = nil
        onChange?(nil, false)
    }
}

