import AVFoundation
import MirrorProtocol
import SwiftUI
import UIKit

/// A live camera view that reports the text of the first QR code it sees, at most once a second.
struct QRScanner: UIViewRepresentable {
    var isActive: Bool
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIView(context: Context) -> ScannerView {
        let view = ScannerView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: ScannerView, context: Context) {
        context.coordinator.onCode = onCode
        context.coordinator.setRunning(isActive)
    }

    static func dismantleUIView(_ view: ScannerView, coordinator: Coordinator) {
        coordinator.setRunning(false)
    }

    final class ScannerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        let message = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            previewLayer.videoGravity = .resizeAspectFill
            message.textColor = .white
            message.font = .preferredFont(forTextStyle: .subheadline)
            message.adjustsFontForContentSizeCategory = true
            message.numberOfLines = 0
            message.textAlignment = .center
            addSubview(message)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            message.frame = bounds.insetBy(dx: 24, dy: 24)
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: (String) -> Void
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "axemirror.scanner")
        private var configured = false
        private var wanted = false
        private var lastReport = Date.distantPast
        private weak var view: ScannerView?

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func attach(to view: ScannerView) {
            self.view = view
            view.previewLayer.session = session
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configure()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async { granted ? self?.configure() : self?.show("Camera access is off. Allow it in Settings, or type the code instead.") }
                }
            default:
                show("Camera access is off. Allow it in Settings, or type the code instead.")
            }
        }

        private func show(_ text: String) { view?.message.text = text }

        private func configure() {
            guard !configured else { return }
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else {
                show("This device has no camera to scan with. Type the code instead.")
                return
            }
            let output = AVCaptureMetadataOutput()
            session.beginConfiguration()
            session.addInput(input)
            guard session.canAddOutput(output) else { session.commitConfiguration(); return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []
            session.commitConfiguration()
            configured = true
            setRunning(wanted)
        }

        func setRunning(_ running: Bool) {
            wanted = running
            guard configured else { return }
            let session = session
            queue.async {
                if running, !session.isRunning { session.startRunning() }
                if !running, session.isRunning { session.stopRunning() }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first,
                  MirrorPairingCode.fromScan(text) != nil, Date().timeIntervalSince(lastReport) > 1 else { return }
            lastReport = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCode(text)
        }
    }
}
