import Foundation
import UIKit
import Vision

/// Binary pixel mask in the captured image's normalized coordinate space
/// (same raw sensor-landscape space the detector bboxes and the point-cloud
/// projection use). Row-major.
struct SegmentMask {
    let width: Int
    let height: Int
    let data: [Bool]
    /// Set pixels — cached so consumers can log coverage cheaply.
    let pixelCount: Int

    /// Whether the mask is set at a normalized image coordinate.
    func contains(nx: CGFloat, ny: CGFloat) -> Bool {
        guard nx >= 0, nx < 1, ny >= 0, ny < 1 else { return false }
        let x = Int(nx * CGFloat(width))
        let y = Int(ny * CGFloat(height))
        return data[y * width + x]
    }
}

/// Pixel-accurate food segmentation via on-device VisionKit subject lifting.
///
/// The detector returns rectangular bboxes; a rectangle over a plate
/// unavoidably contains table/plate pixels, which become 3D junk that the
/// downstream cleanup (cluster / shed / MAD) has to fight — and a fused
/// misregistration shell at food height survives all of it. Cutting the junk
/// at the SOURCE with a per-pixel foreground mask makes every later stage's
/// job trivial. Falls back to nil (→ bbox segmentation) below iOS 17 or when
/// Vision finds no subject.
final class FoodMaskService {

    /// One mask per food, aligned with `foods` order; nil where no foreground
    /// instance meaningfully overlaps that food's bbox.
    func masks(for image: UIImage, foods: [FoodIdentification]) -> [SegmentMask?] {
        let none = [SegmentMask?](repeating: nil, count: foods.count)
        guard #available(iOS 17.0, *), let cgImage = image.cgImage else { return none }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            print("[Mask] Vision failed: \(error.localizedDescription)")
            return none
        }
        guard let observation = request.results?.first,
              !observation.allInstances.isEmpty else {
            print("[Mask] no foreground instances found — bbox fallback")
            return none
        }

        // Low-res label map: each pixel holds an instance index (0 = background).
        let maskBuffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }
        let mw = CVPixelBufferGetWidth(maskBuffer)
        let mh = CVPixelBufferGetHeight(maskBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
        guard mw > 0, mh > 0, let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return none }
        let labels = base.bindMemory(to: UInt8.self, capacity: bytesPerRow * mh)

        // Per bbox: which instances meaningfully cover it (≥8% of sampled px).
        var chosenPerFood: [Set<UInt8>] = []
        for food in foods {
            let r = food.normalizedBoundingBox
            let x0 = max(0, Int(r.minX * CGFloat(mw)))
            let x1 = min(mw - 1, Int(r.maxX * CGFloat(mw)))
            let y0 = max(0, Int(r.minY * CGFloat(mh)))
            let y1 = min(mh - 1, Int(r.maxY * CGFloat(mh)))
            guard x1 > x0, y1 > y0 else { chosenPerFood.append([]); continue }

            var counts: [UInt8: Int] = [:]
            var sampled = 0
            var y = y0
            while y <= y1 {
                var x = x0
                while x <= x1 {
                    let label = labels[y * bytesPerRow + x]
                    if label != 0 { counts[label, default: 0] += 1 }
                    sampled += 1
                    x += 2
                }
                y += 2
            }
            chosenPerFood.append(Set(counts.filter { $0.value * 100 >= sampled * 8 }.map(\.key)))
        }

        var result: [SegmentMask?] = []
        for (i, food) in foods.enumerated() {
            let keep = chosenPerFood[i]
            guard !keep.isEmpty else {
                print("[Mask] '\(food.name)': no instance overlap — bbox fallback")
                result.append(nil)
                continue
            }
            // When Vision merged neighbouring foods into one instance, both
            // boxes claim it — crop each strictly to its own bbox so the
            // neighbour's half doesn't leak in. Otherwise pad slightly, since
            // detector boxes are often a hair tight on the subject.
            let shared = chosenPerFood.enumerated().contains {
                $0.offset != i && !$0.element.isDisjoint(with: keep)
            }
            let pad: CGFloat = shared ? 0 : 0.03
            let r = food.normalizedBoundingBox.insetBy(dx: -pad, dy: -pad)

            var data = [Bool](repeating: false, count: mw * mh)
            var setCount = 0
            for y in 0..<mh {
                let ny = CGFloat(y) / CGFloat(mh)
                guard ny >= r.minY, ny <= r.maxY else { continue }
                for x in 0..<mw {
                    let label = labels[y * bytesPerRow + x]
                    guard label != 0, keep.contains(label) else { continue }
                    let nx = CGFloat(x) / CGFloat(mw)
                    if nx >= r.minX, nx <= r.maxX {
                        data[y * mw + x] = true
                        setCount += 1
                    }
                }
            }
            print("[Mask] '\(food.name)': \(keep.count) instance(s), \(setCount) px of \(mw)×\(mh)\(shared ? " (shared instance, bbox-cropped)" : "")")
            result.append(setCount > 50 ? SegmentMask(width: mw, height: mh, data: data, pixelCount: setCount) : nil)
        }
        return result
    }
}
