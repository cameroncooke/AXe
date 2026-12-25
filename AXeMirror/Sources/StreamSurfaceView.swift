import AVFoundation
import MirrorCore
import MirrorProtocol
import MirrorSession
import SwiftUI
import UIKit

/// Places a session's surface in SwiftUI. The session made it through `MirrorPlatform`, so on
/// this platform it is always the UIKit view below.
struct SurfaceHost: UIViewRepresentable {
    let session: StreamSession
    func makeUIView(context: Context) -> UIView { session.surface as? StreamSurfaceView ?? UIView() }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// The area the picture may use. Inside it the picture is laid out at the video's own shape, as
/// large as fits, with the touch layer exactly over it.
final class StreamSurfaceView: UIView, StreamSurface {
    let display = DisplayView()
    private let touches = TouchView()
    var onTouch: ((UInt8, [CGPoint], CGSize, TimeInterval) -> Void)?
    /// Not called yet: an iPad's hardware keyboard could send its keys here, as a Mac's does.
    var onKey: ((UInt32, Bool) -> Void)?
    var onPane: ((CGSize, Int) -> Void)?
    var videoSize = CGSize.zero { didSet { setNeedsLayout() } }
    /// The picture's size on screen, in points.
    var pictureSize: CGSize { display.bounds.size }
    var renderer: AVSampleBufferVideoRenderer { display.displayLayer.sampleBufferRenderer }
    var fold: (any FoldSurface)? { foldView.model }

    /// The trackpad's pointer, drawn over the picture: a small translucent disc, as iPadOS draws its own.
    private let pointerView = UIView()
    private var pointerAt: CGPoint?

    /// The iPhone Duo simulator as a 3D device, while it is being folded; hidden the rest of the time.
    let foldView = DuoFoldView()
    var isFolding: Bool { !foldView.isHidden }

    /// Shows the pointer at a share of the picture, smaller while a touch is down at it; nil hides it.
    func showPointer(at place: CGPoint?, pressed: Bool) {
        pointerAt = place
        pointerView.isHidden = place == nil
        if let place {
            pointerView.center = CGPoint(x: display.frame.minX + place.x * display.frame.width, y: display.frame.minY + place.y * display.frame.height)
        }
        UIView.animate(withDuration: 0.08) {
            self.pointerView.transform = pressed ? CGAffineTransform(scaleX: 0.72, y: 0.72) : .identity
            self.pointerView.backgroundColor = UIColor(white: pressed ? 0.25 : 0.5, alpha: pressed ? 0.75 : 0.55)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        display.displayLayer.videoGravity = .resizeAspect
        addSubview(display)
        addSubview(touches)
        // About the size of iPadOS's own pointer on a picture this size, not a fingertip.
        pointerView.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        pointerView.layer.cornerRadius = 6.5
        pointerView.layer.borderWidth = 1
        pointerView.layer.borderColor = UIColor(white: 1, alpha: 0.9).cgColor
        pointerView.layer.shadowColor = UIColor.black.cgColor
        pointerView.layer.shadowOpacity = 0.35
        pointerView.layer.shadowRadius = 3
        pointerView.layer.shadowOffset = CGSize(width: 0, height: 1)
        pointerView.backgroundColor = UIColor(white: 0.5, alpha: 0.55)
        pointerView.isUserInteractionEnabled = false
        pointerView.isHidden = true
        addSubview(pointerView)
        foldView.isHidden = true
        addSubview(foldView)
        touches.onTouch = { [weak self] kind, points, time in
            guard let self else { return }
            self.onTouch?(kind, points, self.touches.bounds.size, time)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let picture = MirrorViewerLayout.picture(video: videoSize, in: bounds.size)
        display.frame = picture
        touches.frame = picture
        foldView.frame = bounds
        if let pointerAt {
            pointerView.center = CGPoint(x: picture.minX + pointerAt.x * picture.width, y: picture.minY + pointerAt.y * picture.height)
        }
        // The Mac is told the whole area in pixels, so it can size the video to what can be shown.
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        let hertz = window?.screen.maximumFramesPerSecond ?? 60
        onPane?(CGSize(width: bounds.width * scale, height: bounds.height * scale), hertz)
    }
}

extension StreamSurfaceView {
    /// Turns the flat picture into the 3D Duo, which takes its place exactly, then picks it up. The
    /// halves' renderers must already be getting frames. Touches go to the device until `endFolding`.
    func beginFolding(at degrees: Double, outerLit: Bool) {
        foldView.model.matchPicture(display.frame, outerLit: outerLit, innerIsWide: display.frame.width >= display.frame.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foldView.isHidden = false
        display.isHidden = true
        pointerView.isHidden = true
        CATransaction.commit()
        touches.isUserInteractionEnabled = false
        foldView.model.pickUp(at: degrees)
    }

    /// Lays the Duo flat over the picture as it now is, then gives way to the flat picture.
    func endFolding(outerLit: Bool, done: @escaping () -> Void) {
        layoutIfNeeded()        // the picture's frame for the video as it is now
        foldView.model.layDown(over: display.frame, outerLit: outerLit, innerIsWide: display.frame.width >= display.frame.height) { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.display.isHidden = false
            self.foldView.isHidden = true
            CATransaction.commit()
            self.touches.isUserInteractionEnabled = true
            done()
        }
    }
}

final class DisplayView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Sits over the picture and passes one or two fingers on to the Mac. Kinds: 1 down, 2 up,
/// 3 cancel, 4 move, 5 a second finger joining one that is already down.
///
/// The simulator's input takes one contact or two, and a pair goes up together. So when one finger
/// of a pair lifts, the pair ends there. The finger that stays is not passed on unless it then moves
/// away, in which case it starts a new touch. Lifting it or starting it at once would read as a tap.
final class TouchView: UIView {
    var onTouch: ((UInt8, [CGPoint], TimeInterval) -> Void)?
    private var tracked: [UITouch] = []
    private var leftover: CGPoint?      // where the remaining finger was when its pair ended; nil when there is none
    private static let leftoverSlop: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Simulator screen"
        accessibilityIdentifier = "stream.picture"
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var points: [CGPoint] { tracked.map { $0.location(in: self) } }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let time = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        let before = tracked.count
        for touch in touches where tracked.count < 2 { tracked.append(touch) }
        guard tracked.count > before else { return }        // a third finger: not passed on
        // A finger already down and passed on is joined; otherwise this is a fresh touch-down.
        let joining = before == 1 && leftover == nil
        leftover = nil
        onTouch?(joining ? 5 : 1, points, time)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touches.contains(where: tracked.contains) else { return }
        let time = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        if let origin = leftover {
            guard let point = points.first, hypot(point.x - origin.x, point.y - origin.y) > Self.leftoverSlop else { return }
            leftover = nil
            onTouch?(1, points, time)
            return
        }
        onTouch?(4, points, time)
    }

    private func finish(_ kind: UInt8, _ touches: Set<UITouch>) {
        guard touches.contains(where: tracked.contains) else { return }
        let time = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        if leftover == nil { onTouch?(kind, points, time) }
        tracked.removeAll { touches.contains($0) }
        leftover = tracked.isEmpty ? nil : points.first
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(2, touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(3, touches) }
}
