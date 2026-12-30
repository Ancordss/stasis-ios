import AVFoundation
import SwiftUI
import UIKit

/// Camera view that detects a QR and delivers the first scanned value.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.onCode = onCode
        uiViewController.onError = onError
    }
}

/// Capture pipeline confined to its own queue; delivers callbacks on main.
private final class QRCameraPipeline: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.stasis.qr.camera")
    private var configured = false
    private var completed = false

    var onCode: (@Sendable (String) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureAndStart()
                } else {
                    self.reportError("Camera permission is missing. Enable Camera for Stasis in Settings.")
                }
            }
        case .denied, .restricted:
            reportError("Camera permission is missing. Enable Camera for Stasis in Settings.")
        @unknown default:
            reportError("Could not access the camera.")
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func configureAndStart() {
        queue.async { [self] in
            if !configured {
                session.beginConfiguration()
                if session.canSetSessionPreset(.high) {
                    session.sessionPreset = .high
                }
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else {
                    session.commitConfiguration()
                    reportError("The camera is not available on this device.")
                    return
                }
                session.addInput(input)
                let output = AVCaptureMetadataOutput()
                guard session.canAddOutput(output) else {
                    session.commitConfiguration()
                    reportError("Could not start QR detection.")
                    return
                }
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                if output.availableMetadataObjectTypes.contains(.qr) {
                    output.metadataObjectTypes = [.qr]
                }
                configured = true
                session.commitConfiguration()
            }
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    private func reportError(_ message: String) {
        let callback = onError
        DispatchQueue.main.async {
            callback?(message)
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !completed,
              let object = metadataObjects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject })
                .first(where: { $0.type == .qr }),
              let value = object.stringValue,
              !value.isEmpty else {
            return
        }
        completed = true
        stop()
        let callback = onCode
        DispatchQueue.main.async {
            callback?(value)
        }
    }
}

@MainActor
final class QRScannerViewController: UIViewController {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let pipeline = QRCameraPipeline()
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let layer = AVCaptureVideoPreviewLayer(session: pipeline.session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer

        pipeline.onCode = { [weak self] code in
            Task { @MainActor in
                self?.onCode?(code)
            }
        }
        pipeline.onError = { [weak self] message in
            Task { @MainActor in
                self?.onError?(message)
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pipeline.start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pipeline.stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }
}

/// Sheet with a camera preview, instructions, and permission recovery.
struct QRScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let message {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(message)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Open app Settings")
                    }
                    .padding(24)
                } else {
                    QRScannerView(
                        onCode: { code in
                            onCode(code)
                            dismiss()
                        },
                        onError: { error in
                            message = error
                        }
                    )
                    .ignoresSafeArea()

                    VStack {
                        Spacer()
                        Label("Point the camera at the Server QR code", systemImage: "qrcode.viewfinder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(.bottom, 28)
                    }
                    .allowsHitTesting(false)
                }
            }
            .navigationTitle("Scan QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityLabel("Close scanner")
                }
            }
        }
    }
}
