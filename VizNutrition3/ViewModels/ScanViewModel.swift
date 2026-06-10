import SwiftUI
import ARKit
import Combine

@MainActor
final class ScanViewModel: ObservableObject {
    @Published var currentCloud: PointCloud = PointCloud()
    @Published var capturedFrame: CapturedFrame? = nil
    @Published var scanState: ScanState = .idle
    @Published var depthQuality: Float = 0.0
    @Published var tableY: Float? = nil
    @Published var isLiDARAvailable: Bool = false

    let lidarService = LiDARCaptureService()
    private let cloudProcessor = PointCloudProcessor()

    init() {
        isLiDARAvailable = lidarService.isLiDARSupported
        lidarService.delegate = self
    }

    func startScanning() {
        scanState = .scanning
        lidarService.startSession()
    }

    func stopScanning() {
        lidarService.stopSession()
        scanState = .idle
    }

    func captureFrame() {
        scanState = .processing
        lidarService.captureCurrentFrame()
    }
}

extension ScanViewModel: LiDARCaptureDelegate {
    nonisolated func didUpdatePointCloud(_ cloud: PointCloud) {
        Task { @MainActor in
            self.currentCloud = cloud
            self.depthQuality = min(Float(cloud.count) / 5000.0, 1.0)
        }
    }

    nonisolated func didCaptureFrame(_ frame: CapturedFrame) {
        Task { @MainActor in
            self.capturedFrame = frame
            self.scanState = .captured
        }
    }

    nonisolated func didDetectTablePlane(at y: Float) {
        Task { @MainActor in
            self.tableY = y
        }
    }

    nonisolated func didFailWithError(_ error: Error) {
        Task { @MainActor in
            self.scanState = .error(error.localizedDescription)
        }
    }
}

enum ScanState: Equatable {
    case idle
    case scanning
    case processing
    case captured
    case error(String)
}
