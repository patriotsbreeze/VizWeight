import UIKit
import ARKit
import SceneKit

final class ARScanViewController: UIViewController {
    var onCapture: ((CapturedFrame) -> Void)?
    var onPointCloudUpdate: ((PointCloud) -> Void)?
    var onTableDetected: ((Float) -> Void)?
    var onCameraForwardY: ((Float) -> Void)?
    /// Set before the view loads; selects the keyframe viewpoint bands.
    var scanQuality: ScanQuality = .quick
    var onTorchStateChange: ((TorchState) -> Void)?
    /// Flashlight mode. Seed it before the view loads; change it afterwards
    /// through `setTorchMode(_:)`.
    var torchMode: TorchMode = .off

    private var arView: ARSCNView!
    private var overlayView: UIView!
    private var scanningIndicator: UIView!
    private var lidarService: LiDARCaptureService!
    private var latestCloud: PointCloud = PointCloud()
    private var depthQualityLabel: UILabel!
    private var segmentOverlays: [CALayer] = []
    private var captureButton: UIButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        setupARView()
        setupOverlay()
        setupLiDAR()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        lidarService.startSession(using: arView.session)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        lidarService.stopSession()
    }

    private func setupARView() {
        arView = ARSCNView(frame: view.bounds)
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.automaticallyUpdatesLighting = true
        arView.antialiasingMode = .multisampling4X
        view.addSubview(arView)
    }

    private func setupOverlay() {
        overlayView = UIView(frame: view.bounds)
        overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlayView.backgroundColor = .clear
        overlayView.isUserInteractionEnabled = false
        view.addSubview(overlayView)

        scanningIndicator = UIView(frame: CGRect(x: 20, y: 60, width: 14, height: 14))
        scanningIndicator.backgroundColor = UIColor(red: 0.18, green: 0.95, blue: 0.42, alpha: 1)
        scanningIndicator.layer.cornerRadius = 7
        overlayView.addSubview(scanningIndicator)
        animatePulse(scanningIndicator)

        #if DEBUG
        // Developer readout: raw depth coverage and raw session errors.
        depthQualityLabel = UILabel(frame: CGRect(x: 44, y: 54, width: 200, height: 26))
        depthQualityLabel.textColor = UIColor(red: 0.18, green: 0.95, blue: 0.42, alpha: 1)
        depthQualityLabel.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        depthQualityLabel.text = "LiDAR: scanning…"
        #else
        // Release builds show no coverage readout (the Depth pill covers it).
        // The label stays hidden, centered on screen, until the AR session fails.
        depthQualityLabel = UILabel(frame: CGRect(x: 32, y: (view.bounds.height - 96) / 2,
                                                  width: view.bounds.width - 64, height: 96))
        depthQualityLabel.autoresizingMask = [.flexibleWidth, .flexibleTopMargin, .flexibleBottomMargin]
        depthQualityLabel.textColor = .white
        depthQualityLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        depthQualityLabel.textAlignment = .center
        depthQualityLabel.numberOfLines = 0
        depthQualityLabel.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        depthQualityLabel.layer.cornerRadius = 14
        depthQualityLabel.clipsToBounds = true
        depthQualityLabel.isHidden = true
        #endif
        overlayView.addSubview(depthQualityLabel)

        let scanFrame = UIView(frame: CGRect(x: 40, y: 100, width: view.bounds.width - 80, height: view.bounds.height - 240))
        scanFrame.layer.borderColor = UIColor(red: 0.18, green: 0.95, blue: 0.42, alpha: 0.6).cgColor
        scanFrame.layer.borderWidth = 1.5
        scanFrame.layer.cornerRadius = 16
        scanFrame.backgroundColor = .clear
        scanFrame.isUserInteractionEnabled = false
        overlayView.addSubview(scanFrame)
        addCornerDecorations(to: scanFrame)
    }

    private func addCornerDecorations(to view: UIView) {
        let cornerSize: CGFloat = 20
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: 0, y: cornerSize), CGPoint(x: 0, y: 0), CGPoint(x: cornerSize, y: 0)),
            (CGPoint(x: view.bounds.width - cornerSize, y: 0), CGPoint(x: view.bounds.width, y: 0), CGPoint(x: view.bounds.width, y: cornerSize)),
            (CGPoint(x: 0, y: view.bounds.height - cornerSize), CGPoint(x: 0, y: view.bounds.height), CGPoint(x: cornerSize, y: view.bounds.height)),
            (CGPoint(x: view.bounds.width - cornerSize, y: view.bounds.height), CGPoint(x: view.bounds.width, y: view.bounds.height), CGPoint(x: view.bounds.width, y: view.bounds.height - cornerSize))
        ]

        for (start, mid, end) in corners {
            let path = UIBezierPath()
            path.move(to: start)
            path.addLine(to: mid)
            path.addLine(to: end)
            let layer = CAShapeLayer()
            layer.path = path.cgPath
            layer.strokeColor = UIColor(red: 0.18, green: 0.95, blue: 0.42, alpha: 1).cgColor
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = 2.5
            view.layer.addSublayer(layer)
        }
    }

    private func animatePulse(_ view: UIView) {
        UIView.animate(withDuration: 0.8, delay: 0, options: [.repeat, .autoreverse]) {
            view.alpha = 0.2
        }
    }

    private func setupLiDAR() {
        lidarService = LiDARCaptureService()
        lidarService.delegate = self
        lidarService.viewpointBands = scanQuality.keyframeBands
        lidarService.setTorchMode(torchMode)
    }

    /// Flashlight mode change. SwiftUI calls this on every view update, so it
    /// only forwards real changes. Safe before `viewDidLoad`: `setupLiDAR`
    /// applies the stored value when the service is created.
    func setTorchMode(_ mode: TorchMode) {
        guard mode != torchMode else { return }
        torchMode = mode
        lidarService?.setTorchMode(mode)
    }

    func captureNow() {
        lidarService.captureCurrentFrame()
    }

    /// Stepwise capture: store the current pose as the top or 45° carve
    /// keyframe on the user's explicit step tap.
    func captureKeyframeNow(top: Bool) {
        lidarService.captureKeyframeNow(top: top)
    }

    func showFoodBoundingBoxes(_ foods: [FoodIdentification]) {
        segmentOverlays.forEach { $0.removeFromSuperlayer() }
        segmentOverlays.removeAll()

        let colors: [UIColor] = [
            UIColor(red: 0.18, green: 0.95, blue: 0.42, alpha: 1),
            UIColor(red: 1.0, green: 0.75, blue: 0.1, alpha: 1),
            UIColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 1),
            UIColor(red: 1.0, green: 0.4, blue: 0.6, alpha: 1)
        ]

        let frameRect = CGRect(x: 40, y: 100, width: view.bounds.width - 80, height: view.bounds.height - 240)

        for (i, food) in foods.enumerated() {
            let color = colors[i % colors.count]
            let bbox = food.normalizedBoundingBox

            let rect = CGRect(
                x: frameRect.minX + bbox.minX * frameRect.width,
                y: frameRect.minY + bbox.minY * frameRect.height,
                width: bbox.width * frameRect.width,
                height: bbox.height * frameRect.height
            )

            let boxLayer = CALayer()
            boxLayer.frame = rect
            boxLayer.borderColor = color.cgColor
            boxLayer.borderWidth = 2.0
            boxLayer.cornerRadius = 8
            boxLayer.backgroundColor = color.withAlphaComponent(0.1).cgColor
            overlayView.layer.addSublayer(boxLayer)
            segmentOverlays.append(boxLayer)

            let labelLayer = CATextLayer()
            labelLayer.string = food.name
            labelLayer.fontSize = 11
            labelLayer.foregroundColor = color.cgColor
            labelLayer.backgroundColor = UIColor.black.withAlphaComponent(0.7).cgColor
            labelLayer.frame = CGRect(x: rect.minX, y: rect.minY - 22, width: max(rect.width, 100), height: 20)
            labelLayer.cornerRadius = 4
            labelLayer.contentsScale = UIScreen.main.scale
            overlayView.layer.addSublayer(labelLayer)
            segmentOverlays.append(labelLayer)
        }
    }
}

extension ARScanViewController: LiDARCaptureDelegate {
    func didUpdatePointCloud(_ cloud: PointCloud) {
        latestCloud = cloud
        #if DEBUG
        // Coverage ramps as accumulated multi-view points grow (see ScanView).
        let quality = min(Double(cloud.count) / 50000.0, 1.0)
        DispatchQueue.main.async {
            let pct = Int(quality * 100)
            self.depthQualityLabel.text = "LiDAR: \(pct)% depth coverage"
        }
        #endif
        onPointCloudUpdate?(cloud)
    }

    func didCaptureFrame(_ frame: CapturedFrame) {
        onCapture?(frame)
    }

    func didDetectTablePlane(at y: Float) {
        onTableDetected?(y)
    }

    func didUpdateCameraForwardY(_ forwardY: Float) {
        onCameraForwardY?(forwardY)
    }

    func didUpdateTorchState(_ state: TorchState) {
        onTorchStateChange?(state)
    }

    func didFailWithError(_ error: Error) {
        print("[LiDAR] session error: \(error)")
        DispatchQueue.main.async {
            #if DEBUG
            self.depthQualityLabel.text = "LiDAR Error: \(error.localizedDescription)"
            #else
            self.depthQualityLabel.text = "Scanning stopped.\nClose this screen and try again."
            self.depthQualityLabel.isHidden = false
            self.overlayView.bringSubviewToFront(self.depthQualityLabel)
            #endif
        }
    }
}
