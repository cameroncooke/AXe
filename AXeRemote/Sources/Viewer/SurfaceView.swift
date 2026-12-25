import AppKit
import AVFoundation
import MirrorCore
import MirrorProtocol
import MirrorSession
import RemoteCore
import SwiftUI

/// Places a session's surface in SwiftUI. The session made it through `MirrorPlatform`, so in this
/// app it is always the AppKit view below.
struct SurfaceHost: NSViewRepresentable {
    let session: StreamSession
    func makeNSView(context: Context) -> NSView { session.surface as? SurfaceView ?? NSView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// A simulator from another Mac, in a window of this one. The picture is laid out at the video's
/// own shape, as large as fits, and the mouse and the keyboard are the simulator's while the
/// pointer is on it:
///
/// - a click is a tap and a drag is a swipe;
/// - with Option held there are two fingers, one under the pointer and one opposite it across the
///   middle of the picture, so a drag pinches or turns, as it does in Simulator;
/// - a scroll on the trackpad or the wheel is a swipe that starts at the pointer;
/// - the keys are the keys of the simulator's hardware keyboard.
final class SurfaceView: NSView, StreamSurface {
    private let display = AVSampleBufferDisplayLayer()
    private let dots = [CALayer(), CALayer()]
    var onTouch: ((UInt8, [CGPoint], CGSize, TimeInterval) -> Void)?
    var onKey: ((UInt32, Bool) -> Void)?
    var onPane: ((CGSize, Int) -> Void)?
    var videoSize = CGSize.zero { didSet { needsLayout = true } }
    var pictureSize: CGSize { pictureRect.size }
    /// Where the picture is in this view, at rest.
    private var pictureRect = CGRect.zero
    /// How round the picture's corners are drawn: the window draws a device's bezel round it.
    var corner: CGFloat = 0 {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.cornerRadius = corner
            CATransaction.commit()
        }
    }
    /// Whether the keys of this Mac's keyboard are the simulator's while this view has the
    /// keyboard. Turned off, the view gives the keyboard up and does not take it on a click.
    var takesKeys = true {
        didSet {
            guard !takesKeys, oldValue else { return }
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }
    var renderer: AVSampleBufferVideoRenderer { display.sampleBufferRenderer }

    /// The iPhone Duo as a 3D device, while it is being folded; hidden the rest of the time.
    let foldView = FoldView()
    var fold: (any FoldSurface)? { foldView.model }
    var isFolding: Bool { !foldView.isHidden }

    private var keys = KeyTracker()
    /// The touch the mouse has down: its fingers' places in the picture.
    private var touching = false
    private var twoFingers = false
    /// A scroll in progress is a touch too: where its finger is, and when it last moved.
    private var scrollAt: CGPoint?
    private var scrollEnds: DispatchWorkItem?
    private var optionDown = false
    private var hover: CGPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Nothing of its own behind the picture: the window draws the device and the room round it.
        layer?.backgroundColor = NSColor.clear.cgColor
        display.videoGravity = .resizeAspect
        display.masksToBounds = true
        display.cornerCurve = .continuous
        layer?.addSublayer(display)
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
            dot.cornerRadius = 13
            dot.backgroundColor = NSColor(white: 0.55, alpha: 0.45).cgColor
            dot.borderColor = NSColor(white: 1, alpha: 0.85).cgColor
            dot.borderWidth = 1
            dot.isHidden = true
            layer?.addSublayer(dot)
        }
        foldView.isHidden = true
        addSubview(foldView)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Simulator screen")
        setAccessibilityIdentifier("stream.picture")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // Points are counted from the top left, as the simulator counts them.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { takesKeys }
    // A click on a window that is not in front is still a tap: there is no reason to click twice.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The picture drawn turned clockwise by `degrees` and at `scale` times its size, about its
    /// middle: where it is on its way round while the window shows the device turning. The
    /// window sets this for every frame of that, together with the bezel it draws.
    func turnPicture(degrees: CGFloat, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // This view counts from the top left, so a turn about z is clockwise on screen.
        display.setAffineTransform(CGAffineTransform(rotationAngle: degrees * .pi / 180).scaledBy(x: scale, y: scale))
        CATransaction.commit()
    }

    /// The trackpad's pointer on iOS. A Mac has its own pointer, on the picture itself.
    func showPointer(at place: CGPoint?, pressed: Bool) {}

    override func layout() {
        super.layout()
        let picture = MirrorViewerLayout.picture(video: videoSize, in: bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Its size and middle, not its frame: a frame cannot be set on a layer part of the way round a turn.
        display.bounds = CGRect(origin: .zero, size: picture.size)
        display.position = CGPoint(x: picture.midX, y: picture.midY)
        pictureRect = picture
        CATransaction.commit()
        foldView.frame = bounds
        // The other Mac is told the whole area in pixels, so it sizes the video to what can be shown.
        let scale = window?.backingScaleFactor ?? 2
        let hertz = window?.screen?.maximumFramesPerSecond ?? 60
        onPane?(CGSize(width: bounds.width * scale, height: bounds.height * scale), hertz)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takesKeys { window?.makeFirstResponder(self) }
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: The mouse

    /// Where an event is, in the picture's own points.
    private func place(_ event: NSEvent) -> CGPoint {
        let here = convert(event.locationInWindow, from: nil)
        let picture = pictureRect
        return CGPoint(x: min(max(here.x - picture.minX, 0), picture.width), y: min(max(here.y - picture.minY, 0), picture.height))
    }

    /// Where a share of the picture is in the window, for a test that clicks there.
    func windowPoint(share: CGPoint) -> CGPoint {
        convert(CGPoint(x: pictureRect.minX + share.x * pictureRect.width, y: pictureRect.minY + share.y * pictureRect.height), to: nil)
    }

    /// One finger under the pointer, and with Option a second one opposite it across the middle.
    private func fingers(at place: CGPoint, two: Bool) -> [CGPoint] {
        two ? [place, CGPoint(x: pictureRect.width - place.x, y: pictureRect.height - place.y)] : [place]
    }

    override func mouseDown(with event: NSEvent) {
        guard isFolding || pictureRect.contains(convert(event.locationInWindow, from: nil)) else {
            // Beside the picture is the window's, not the simulator's.
            super.mouseDown(with: event)
            return
        }
        if takesKeys { window?.makeFirstResponder(self) }
        guard !isFolding else { return }
        endScroll()
        touching = true
        twoFingers = event.modifierFlags.contains(.option)
        onTouch?(1, fingers(at: place(event), two: twoFingers), pictureRect.size, event.timestamp)
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching else { return }
        let at = place(event)
        onTouch?(4, fingers(at: at, two: twoFingers), pictureRect.size, event.timestamp)
        showDots(at: twoFingers ? at : nil)
    }

    override func mouseUp(with event: NSEvent) {
        guard touching else { return }
        touching = false
        onTouch?(2, fingers(at: place(event), two: twoFingers), pictureRect.size, event.timestamp)
        twoFingers = false
        showDots(at: optionDown ? hover : nil)
    }

    override func mouseMoved(with event: NSEvent) {
        let here = convert(event.locationInWindow, from: nil)
        hover = pictureRect.contains(here) ? place(event) : nil
        showDots(at: optionDown ? hover : nil)
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        if !touching { showDots(at: nil) }
    }

    /// The two fingers Option gives, drawn where they would touch, as Simulator draws them.
    private func showDots(at place: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let picture = pictureRect
        for (dot, point) in zip(dots, place.map { fingers(at: $0, two: true) } ?? []) {
            dot.position = CGPoint(x: picture.minX + point.x, y: picture.minY + point.y)
        }
        dots.forEach { $0.isHidden = place == nil || isFolding }
        CATransaction.commit()
    }

    // MARK: Scrolling

    /// A scroll is a finger that goes down at the pointer and moves as far as the scroll does. A
    /// trackpad says when its fingers lift; a wheel does not, so its finger lifts when the wheel rests.
    override func scrollWheel(with event: NSEvent) {
        // Beside the picture, a scroll moves a picture drawn larger than its room.
        guard isFolding || scrollAt != nil || pictureRect.contains(convert(event.locationInWindow, from: nil)) else {
            super.scrollWheel(with: event)
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
        scroll(at: convert(event.locationInWindow, from: nil), by: CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step),
               phase: event.phase, timestamp: event.timestamp)
    }

    /// One step of a scroll, with the pointer at `here` in this view. A test calls it as a wheel does.
    func scroll(at here: CGPoint, by delta: CGSize, phase: NSEvent.Phase, timestamp: TimeInterval) {
        guard !isFolding, !touching else { return }
        if scrollAt == nil {
            guard pictureRect.contains(here), phase.isEmpty || phase.contains(.began) || phase.contains(.changed) else { return }
            let picture = pictureRect
            let start = CGPoint(x: min(max(here.x - picture.minX, 0), picture.width), y: min(max(here.y - picture.minY, 0), picture.height))
            scrollAt = start
            onTouch?(1, [start], pictureRect.size, timestamp)
        }
        guard var at = scrollAt else { return }
        at.x = min(max(at.x + delta.width, 0), pictureRect.width)
        at.y = min(max(at.y + delta.height, 0), pictureRect.height)
        scrollAt = at
        onTouch?(4, [at], pictureRect.size, timestamp)
        scrollEnds?.cancel()
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endScroll()
        } else if phase.isEmpty {
            let end = DispatchWorkItem { [weak self] in self?.endScroll() }
            scrollEnds = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: end)
        }
    }

    private func endScroll() {
        scrollEnds?.cancel()
        scrollEnds = nil
        guard let at = scrollAt else { return }
        scrollAt = nil
        onTouch?(2, [at], pictureRect.size, ProcessInfo.processInfo.systemUptime)
    }

    // MARK: The keyboard

    private func send(_ changes: [KeyChange]) {
        for change in changes { onKey?(change.usage, change.isDown) }
    }

    override func keyDown(with event: NSEvent) {
        guard !isFolding else { return }
        send(keys.keyDown(code: event.keyCode, isRepeat: event.isARepeat))
    }

    override func keyUp(with event: NSEvent) {
        send(keys.keyUp(code: event.keyCode))
    }

    override func flagsChanged(with event: NSEvent) {
        let flags = event.modifierFlags
        optionDown = flags.contains(.option)
        if !touching { showDots(at: optionDown ? hover : nil) }
        guard !isFolding else { return }
        send(keys.modifierChanged(code: event.keyCode, shift: flags.contains(.shift), control: flags.contains(.control),
                                  option: flags.contains(.option), command: flags.contains(.command), capsLock: flags.contains(.capsLock)))
    }

    /// The window lost the keyboard: nothing stays held on the other Mac.
    override func resignFirstResponder() -> Bool {
        letGo()
        return super.resignFirstResponder()
    }

    /// Lifts every key and finger this view has down.
    func letGo() {
        send(keys.releaseAll())
        endScroll()
        optionDown = false
        showDots(at: nil)
    }
}

extension SurfaceView {
    /// Turns the flat picture into the 3D Duo, which takes its place exactly, then picks it up. The
    /// halves' renderers must already be getting frames. The mouse folds the device until `endFolding`.
    func beginFolding(at degrees: Double, outerLit: Bool) {
        letGo()
        foldView.model.matchPicture(pictureRect, outerLit: outerLit, innerIsWide: pictureRect.width >= pictureRect.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foldView.isHidden = false
        display.isHidden = true
        CATransaction.commit()
        foldView.model.pickUp(at: degrees)
    }

    /// Lays the Duo flat over the picture as it now is, then gives way to the flat picture.
    func endFolding(outerLit: Bool, done: @escaping () -> Void) {
        layoutSubtreeIfNeeded()
        foldView.model.layDown(over: pictureRect, outerLit: outerLit, innerIsWide: pictureRect.width >= pictureRect.height) { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.display.isHidden = false
            self.foldView.isHidden = true
            CATransaction.commit()
            done()
        }
    }
}
