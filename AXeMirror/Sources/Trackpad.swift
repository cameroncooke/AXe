import MirrorSession
import SwiftUI
import UIKit

/// The trackpad itself, placed in SwiftUI.
struct Trackpad: UIViewRepresentable {
    let pointer: SimulatorPointer

    func makeUIView(context: Context) -> TrackpadView {
        let view = TrackpadView()
        view.pointer = pointer
        return view
    }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.pointer = pointer
    }
}

/// Reads fingers as a Mac's trackpad does. One finger moves the pointer. A short touch that goes
/// nowhere is a click. A finger that rests before it moves picks up what is under the pointer and
/// drags it. Two fingers scroll.
final class TrackpadView: UIView {
    var pointer: SimulatorPointer?

    private enum Mode { case idle, undecided, moving, dragging, scrolling }
    private var mode = Mode.idle
    private var tracked: [UITouch] = []
    private var began: TimeInterval = 0
    private var travelled: CGFloat = 0
    private var hold: DispatchWorkItem?

    /// How far a finger may wander and still be a tap or a rest.
    private static let slop: CGFloat = 7
    /// How long a finger rests before it starts a drag.
    private static let holdTime: TimeInterval = 0.4
    /// The longest touch that still counts as a tap.
    private static let tapTime: TimeInterval = 0.3

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Trackpad"
        accessibilityHint = "Moves a pointer over the simulator. Tap to click, rest a finger to drag, use two fingers to scroll."
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// How far the tracked fingers moved since the last event, on average.
    private func travel(of touches: Set<UITouch>) -> CGPoint {
        let moving = tracked.filter(touches.contains)
        guard !moving.isEmpty else { return .zero }
        var sum = CGPoint.zero
        for touch in moving {
            let now = touch.location(in: self), before = touch.previousLocation(in: self)
            sum.x += now.x - before.x
            sum.y += now.y - before.y
        }
        return CGPoint(x: sum.x / CGFloat(tracked.count), y: sum.y / CGFloat(tracked.count))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let before = tracked.count
        for touch in touches where tracked.count < 2 { tracked.append(touch) }
        guard tracked.count > before else { return }
        if tracked.count == 1 {
            mode = .undecided
            began = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
            travelled = 0
            let rest = DispatchWorkItem { [weak self] in
                guard let self, self.mode == .undecided else { return }
                self.mode = .dragging
                self.pointer?.press()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            hold = rest
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdTime, execute: rest)
        } else {
            // A second finger turns whatever the first was doing into a scroll.
            hold?.cancel()
            if mode == .dragging { pointer?.release() }
            mode = .scrolling
            pointer?.scrollBegan()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let step = travel(of: touches)
        guard step != .zero else { return }
        travelled += hypot(step.x, step.y)
        switch mode {
        case .undecided:
            guard travelled > Self.slop else { return }
            hold?.cancel()
            mode = .moving
            pointer?.move(by: step)
        case .moving, .dragging:
            pointer?.move(by: step)
        case .scrolling:
            pointer?.scroll(by: step)
        case .idle:
            break
        }
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        guard touches.contains(where: tracked.contains) else { return }
        let time = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        tracked.removeAll { touches.contains($0) }
        if mode == .scrolling {
            pointer?.scrollEnded()
            // A finger left behind goes back to moving the pointer; it cannot become a tap.
            mode = tracked.isEmpty ? .idle : .moving
            return
        }
        guard tracked.isEmpty else { return }
        hold?.cancel()
        switch mode {
        case .undecided where !cancelled && time - began < Self.tapTime: pointer?.click()
        case .dragging: pointer?.release()
        default: break
        }
        mode = .idle
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: true) }
}
