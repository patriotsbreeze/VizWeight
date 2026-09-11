import UIKit
import SwiftUI
import AVFoundation
import Vision

/// Plain camera for photographing a Nutrition Facts panel. Not ARKit: no depth,
/// no table lock, no tilt gates — a preview, a shutter, and a passive barcode
/// watcher on the live frames. If a UPC/EAN drifts through the viewfinder while
/// the user lines up the panel, `onBarcode` fires once per code; the user is
/// never asked to go find the barcode.
final class LabelCameraController: UIViewController {
    var onPhoto: ((UIImage) -> Void)?
    var onBarcode: ((String) -> Void)?
    var onPermissionDenied: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "viznutrition.label-camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false
    private var frameCounter = 0
    private var reportedBarcodes = Set<String>()
    private let barcodeRequest: VNDetectBarcodesRequest = {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.ean13, .ean8, .upce]
        return request
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        requestAccessAndStart()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = self.session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    private func requestAccessAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startSession() } else { self?.onPermissionDenied?() }
                }
            }
        default:
            // Deferred like the other paths: this runs inside viewWillAppear during
            // SwiftUI's update pass, and the callback writes @Published state.
            DispatchQueue.main.async { [weak self] in self?.onPermissionDenied?() }
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.configured { self.configure() }
            if self.configured, !self.session.isRunning { self.session.startRunning() }
        }
    }

    /// Runs on `sessionQueue`. No back camera (simulator) → reports as denied
    /// so the SwiftUI layer falls back to the photo picker.
    private func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { [weak self] in self?.onPermissionDenied?() }
            return
        }
        session.addInput(input)

        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isAutoFocusRangeRestrictionSupported {
                device.autoFocusRangeRestriction = .near   // labels are read up close
            }
            device.unlockForConfiguration()
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            // Output connections default to the sensor's landscape angle, so a
            // portrait-held still would arrive sideways. The label sheet is a
            // portrait UI; 90° makes the still (and its EXIF) upright.
            if let connection = photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: sessionQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        configured = true
    }

    /// Shutter. The still is delivered through `onPhoto` on the main queue.
    func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    /// One-shot barcode detection for a picked photo (no live session). Pure
    /// Vision work, so callers can run it off the main actor.
    nonisolated static func detectBarcode(in image: UIImage) -> String? {
        guard let cg = image.cgImage else { return nil }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.ean13, .ean8, .upce]
        let handler = VNImageRequestHandler(cgImage: cg, orientation: cgOrientation(image.imageOrientation), options: [:])
        try? handler.perform([request])
        return request.results?.compactMap(\.payloadStringValue).first
    }

    nonisolated static func cgOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

extension LabelCameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else { return }
        DispatchQueue.main.async { [weak self] in self?.onPhoto?(image) }
    }
}

extension LabelCameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frameCounter &+= 1
        // Every 4th frame is plenty for a barcode and keeps the preview smooth.
        guard frameCounter % 4 == 0,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Portrait back-camera frames arrive landscape; .right is AVFoundation's default.
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        try? handler.perform([barcodeRequest])
        guard let codes = barcodeRequest.results?.compactMap(\.payloadStringValue), !codes.isEmpty else { return }
        for code in codes where !reportedBarcodes.contains(code) {
            reportedBarcodes.insert(code)
            DispatchQueue.main.async { [weak self] in self?.onBarcode?(code) }
        }
    }
}

/// SwiftUI bridge, mirroring `ARViewContainer`.
struct LabelCameraPreview: UIViewControllerRepresentable {
    var onPhoto: (UIImage) -> Void
    var onBarcode: (String) -> Void
    var onPermissionDenied: () -> Void
    @Binding var controllerRef: LabelCameraController?

    func makeUIViewController(context: Context) -> LabelCameraController {
        let vc = LabelCameraController()
        vc.onPhoto = onPhoto
        vc.onBarcode = onBarcode
        vc.onPermissionDenied = onPermissionDenied
        DispatchQueue.main.async { controllerRef = vc }
        return vc
    }

    func updateUIViewController(_ uiViewController: LabelCameraController, context: Context) {}
}
