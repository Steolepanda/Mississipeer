import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Renders pairing codes and share keys. Returns nil when the value is too long
/// for a QR code, for example a share key with a very long folder name.
enum QRCodeRenderer {
    private static let moduleScale: CGFloat = 10

    static func image(for value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?
            .transformed(by: CGAffineTransform(scaleX: moduleScale, y: moduleScale)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

/// A QR code on a white card, so it still scans when the app is in Dark Mode.
struct QRCodeImage: View {
    let value: String
    var size: CGFloat = 260

    var body: some View {
        if let image = QRCodeRenderer.image(for: value) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(14)
                .frame(width: size, height: size)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("QR code")
        } else {
            Text("This key is too long for a QR code. Copy it instead.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Runs the camera and reports the first QR code it reads, once. Starting and
/// stopping the session block, so they run on a private queue, never the main actor.
final class QRCodeCapture: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.steolepanda.mississipeer.qr-capture")
    private let onCode: (String) -> Void
    private let onFailure: (String) -> Void
    private var delivered = false

    init(onCode: @escaping (String) -> Void, onFailure: @escaping (String) -> Void) {
        self.onCode = onCode
        self.onFailure = onFailure
    }

    @MainActor func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            onFailure(Self.cameraDeniedMessage)
            return
        }
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            onFailure("No camera is available. Paste the code instead.")
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            onFailure("The QR scanner could not start. Paste the code instead.")
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        sessionQueue.async { self.session.startRunning() }
    }

    func stop() {
        sessionQueue.async { self.session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered, let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        delivered = true
        stop()
        onCode(code)
    }

    private static var cameraDeniedMessage: String {
        #if os(macOS)
        "Camera access is off. Turn it on in System Settings → Privacy & Security → Camera, or paste the code."
        #else
        "Camera access is off. Turn it on in Settings → Mississipeer → Camera, or paste the code."
        #endif
    }
}

#if os(macOS)
struct QRCodeScannerView: NSViewRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> QRCodeCapture { QRCodeCapture(onCode: onCode, onFailure: onFailure) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let preview = AVCaptureVideoPreviewLayer(session: context.coordinator.session)
        preview.videoGravity = .resizeAspectFill
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.wantsLayer = true
        view.layer?.addSublayer(preview)
        Task { await context.coordinator.start() }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.layer?.sublayers?.first?.frame = view.bounds
    }

    static func dismantleNSView(_ view: NSView, coordinator: QRCodeCapture) { coordinator.stop() }
}
#else
struct QRCodeScannerView: UIViewRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> QRCodeCapture { QRCodeCapture(onCode: onCode, onFailure: onFailure) }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = context.coordinator.session
        view.previewLayer.videoGravity = .resizeAspectFill
        Task { await context.coordinator.start() }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    static func dismantleUIView(_ view: PreviewView, coordinator: QRCodeCapture) { coordinator.stop() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        /// Keeps the picture upright on an iPad held in any orientation.
        override func layoutSubviews() {
            super.layoutSubviews()
            let angle: CGFloat = switch window?.windowScene?.interfaceOrientation {
            case .landscapeLeft: 180
            case .landscapeRight: 0
            case .portraitUpsideDown: 270
            default: 90
            }
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}
#endif

/// The full scanner sheet used to read a share key on any platform.
struct ShareKeyScannerSheet: View {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        #if os(macOS)
        VStack(spacing: 16) {
            Text("Point the camera at a share key's QR code.").font(.headline)
            QRCodeScannerView(onCode: onCode, onFailure: onFailure)
                .frame(minWidth: 520, minHeight: 360)
            Button("Cancel", action: onCancel)
        }
        .padding()
        #else
        NavigationStack {
            QRCodeScannerView(onCode: onCode, onFailure: onFailure)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Scan a Share Key")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: onCancel)
                    }
                }
        }
        #endif
    }
}
