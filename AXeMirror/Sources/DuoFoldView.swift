import MirrorUI
import UIKit

/// The folding iPhone Duo on iOS: the shared device (`DuoFoldModel`) in a view, folded by fingers.
/// Everything about the device itself is in the model, which the Mac app shows too.
final class DuoFoldView: UIView {
    let model = DuoFoldModel()
    private let pan = UIPanGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "iPhone Duo hinge"
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "stream.foldModel"
        layer.addSublayer(model.layer)
        model.onShown = { [weak self] angle in self?.accessibilityValue = "\(Int(angle.rounded())) degrees" }

        pan.addTarget(self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        model.resize(to: bounds.size)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began: model.dragBegan(at: pan.location(in: self))
        case .changed: model.dragMoved(by: pan.translation(in: self))
        case .ended, .cancelled, .failed: model.dragEnded()
        default: break
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            model.pinchBegan()
            // The pinch takes over from a drag the first finger may have started.
            pan.isEnabled = false
            pan.isEnabled = true
        case .changed: model.pinchChanged(scale: pinch.scale)
        case .ended, .cancelled, .failed: model.pinchEnded()
        default: break
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        model.tapped(at: tap.location(in: self))
    }

    /// VoiceOver: swipe up to open the hinge 15 degrees, down to close it.
    override func accessibilityIncrement() { model.step(15) }
    override func accessibilityDecrement() { model.step(-15) }
}
