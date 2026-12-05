import UIKit

/// A public, non-recognizing observer for real contacts inside this normal page.
final class ControlsTouchObserver: UIGestureRecognizer {
    var onContact: ((ControlsContact) -> Void)?
    private var contacts: [ObjectIdentifier: Int] = [:]
    private var nextID = 0
    var activeCount: Int { contacts.count }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches.sorted(by: { $0.location(in: view?.window).x < $1.location(in: view?.window).x }) {
            nextID += 1
            contacts[ObjectIdentifier(touch)] = nextID
            record(touch, phase: "windowTouchBegan")
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { record(touch, phase: "windowTouchMoved") }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, phase: "windowTouchEnded")
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, phase: "windowTouchCancelled")
    }

    private func finish(_ touches: Set<UITouch>, phase: String) {
        for touch in touches {
            guard let contactID = contacts.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            record(touch, phase: phase, contactID: contactID)
        }
        if contacts.isEmpty { state = .failed }
    }

    private func record(_ touch: UITouch, phase: String, contactID: Int? = nil) {
        guard let identity = contactID ?? contacts[ObjectIdentifier(touch)] else { return }
        let window = view?.window
        let point = touch.location(in: window)
        let screen = ControlsScreenSpace.point(point, in: window)
        let hit = touch.view.map { $0.accessibilityIdentifier ?? String(describing: type(of: $0)) } ?? "(none)"
        onContact?(ControlsContact(contactID: identity, phase: phase, x: Double(point.x), y: Double(point.y),
            screenX: Double(screen.x), screenY: Double(screen.y),
            timestamp: touch.timestamp, activeTouches: contacts.count, hitView: hit))
    }
}

/// Window points in the screen's coordinates, as AXe and the accessibility tree give them: in split view the
/// window does not start at the screen's origin. On the iPhone Duo's inner screen in landscape left, UIKit's
/// conversion to `UIScreen.coordinateSpace` leaves the right half's window at the screen's origin (iOS 27.3
/// simulator), while the conversion to the fixed portrait space keeps its place. So points go through the
/// fixed space and are then turned to the scene's interface orientation.
enum ControlsScreenSpace {
    static func point(_ point: CGPoint, in window: UIWindow?) -> CGPoint {
        guard let window, let scene = window.windowScene else { return point }
        let fixedSpace = scene.screen.fixedCoordinateSpace
        let fixed = window.convert(point, to: fixedSpace)
        let width = fixedSpace.bounds.width, height = fixedSpace.bounds.height
        switch scene.effectiveGeometry.interfaceOrientation {
        case .portraitUpsideDown: return CGPoint(x: width - fixed.x, y: height - fixed.y)
        case .landscapeLeft: return CGPoint(x: height - fixed.y, y: fixed.x)
        case .landscapeRight: return CGPoint(x: fixed.y, y: width - fixed.x)
        default: return fixed
        }
    }

    static func rect(_ rect: CGRect, of view: UIView) -> CGRect {
        let window = view.window
        let first = point(view.convert(rect.origin, to: window), in: window)
        let second = point(view.convert(CGPoint(x: rect.maxX, y: rect.maxY), to: window), in: window)
        return CGRect(x: min(first.x, second.x), y: min(first.y, second.y),
                      width: abs(second.x - first.x), height: abs(second.y - first.y))
    }
}

final class ControlsPad: UIView {
    var onTouches: ((String, Set<UITouch>) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouches?("touchBegan", touches)
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouches?("touchMoved", touches)
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouches?("touchEnded", touches)
        super.touchesEnded(touches, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouches?("touchCancelled", touches)
        super.touchesCancelled(touches, with: event)
    }
}
