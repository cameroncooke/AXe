import AppKit
import MirrorUI

/// The folding iPhone Duo on a Mac: the shared device (`DuoFoldModel`) in a view, folded with the
/// mouse or the trackpad. Everything about the device itself is in the model, which the iOS app
/// shows too. Drag a half to fold it, drag the space around it to tilt it, pinch on the trackpad to
/// open and close it, and click it when it is closed to open it flat.
final class FoldView: NSView {
    let model = DuoFoldModel()
    private var downAt: CGPoint?
    private var dragging = false
    private var spread: CGFloat = 1
    /// How far the mouse moves before a click becomes a drag.
    private static let slop: CGFloat = 3

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(model.layer)
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        setAccessibilityLabel("iPhone Duo hinge")
        setAccessibilityIdentifier("stream.foldModel")
        model.onShown = { [weak self] angle in self?.setAccessibilityValue("\(Int(angle.rounded())) degrees") }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // The device is laid out from the top left, as it is on iOS.
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        model.resize(to: bounds.size)
    }

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt else { return }
        let here = convert(event.locationInWindow, from: nil)
        let move = CGPoint(x: here.x - downAt.x, y: here.y - downAt.y)
        if !dragging {
            guard hypot(move.x, move.y) > Self.slop else { return }
            dragging = true
            model.dragBegan(at: downAt)
        }
        model.dragMoved(by: move)
    }

    override func mouseUp(with event: NSEvent) {
        guard let downAt else { return }
        self.downAt = nil
        if dragging { model.dragEnded() } else { model.tapped(at: downAt) }
        dragging = false
    }

    override func magnify(with event: NSEvent) {
        if event.phase.contains(.began) {
            spread = 1
            model.pinchBegan()
            // The pinch takes over from a drag the mouse may have started.
            if dragging { model.dragEnded(); dragging = false; downAt = nil }
        }
        spread += event.magnification
        model.pinchChanged(scale: max(0.05, spread))
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { model.pinchEnded() }
    }

    /// VoiceOver: step the hinge open or closed by 15 degrees.
    override func accessibilityPerformIncrement() -> Bool { model.step(15); return true }
    override func accessibilityPerformDecrement() -> Bool { model.step(-15); return true }
}
