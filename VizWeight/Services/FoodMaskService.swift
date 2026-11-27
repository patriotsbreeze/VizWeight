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

        // Every mask pixel gets exactly ONE owner. Vision often lifts two
        // touching foods as a single instance; both bboxes then claim it, and
        // simple bbox-cropping both leaks the neighbour's half into an
        // overlapping box AND double-counts the overlap zone (a real scan put
        // a mango slice into the peach segment this way — peach read 2.6×).
        // A pixel eligible for several foods goes to the nearest bbox centre
        // in bbox-scaled coordinates.
        let rects: [CGRect] = foods.map { $0.normalizedBoundingBox.insetBy(dx: -0.03, dy: -0.03) }
        var datas = [[Bool]](repeating: [Bool](repeating: false, count: mw * mh), count: foods.count)
        var setCounts = [Int](repeating: 0, count: foods.count)

        for y in 0..<mh {
            let ny = CGFloat(y) / CGFloat(mh)
            for x in 0..<mw {
                let label = labels[y * bytesPerRow + x]
                guard label != 0 else { continue }
                let nx = CGFloat(x) / CGFloat(mw)
                if let owner = Self.nearestOwner(
                    nx: nx, ny: ny, rects: rects,
                    eligible: chosenPerFood.map { $0.contains(label) }
                ) {
                    datas[owner][y * mw + x] = true
                    setCounts[owner] += 1
                }
            }
        }

        var result: [SegmentMask?] = []
        for (i, food) in foods.enumerated() {
            guard !chosenPerFood[i].isEmpty else {
                print("[Mask] '\(food.name)': no instance overlap — bbox fallback")
                result.append(nil)
                continue
            }
            let shared = chosenPerFood.enumerated().contains {
                $0.offset != i && !$0.element.isDisjoint(with: chosenPerFood[i])
            }
            print("[Mask] '\(food.name)': \(chosenPerFood[i].count) instance(s), \(setCounts[i]) px of \(mw)×\(mh)\(shared ? " (shared instance, ownership-split)" : "")")
            result.append(setCounts[i] > 50 ? SegmentMask(width: mw, height: mh, data: datas[i], pixelCount: setCounts[i]) : nil)
        }
        return result
    }

    /// Instance-label grid for one image (one Vision run): each cell holds a
    /// foreground instance index, 0 = background. Row-major, compacted.
    struct LabelMap {
        let labels: [UInt8]
        let width: Int
        let height: Int

        func label(nx: CGFloat, ny: CGFloat) -> UInt8 {
            guard nx >= 0, nx < 1, ny >= 0, ny < 1 else { return 0 }
            return labels[Int(ny * CGFloat(height)) * width + Int(nx * CGFloat(width))]
        }
    }

    /// Runs Vision subject lifting once and returns the raw label grid, from
    /// which both the union-foreground mask and per-instance masks derive.
    func labelMap(for image: UIImage) -> LabelMap? {
        guard #available(iOS 17.0, *), let cgImage = image.cgImage else { return nil }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first,
              !observation.allInstances.isEmpty else { return nil }

        let maskBuffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }
        let mw = CVPixelBufferGetWidth(maskBuffer)
        let mh = CVPixelBufferGetHeight(maskBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
        guard mw > 0, mh > 0, let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return nil }
        let raw = base.bindMemory(to: UInt8.self, capacity: bytesPerRow * mh)

        var labels = [UInt8](repeating: 0, count: mw * mh)
        for y in 0..<mh {
            for x in 0..<mw {
                labels[y * mw + x] = raw[y * bytesPerRow + x]
            }
        }
        return LabelMap(labels: labels, width: mw, height: mh)
    }

    /// Union of ALL foreground instances, dilated one pixel — the generic
    /// carving constraint for a view. Dilation absorbs LiDAR noise (~4 mm) and
    /// mask-edge tightness so real silhouette-edge points aren't carved off.
    static func unionMask(from map: LabelMap) -> SegmentMask? {
        mask(from: map) { $0 != 0 }
    }

    /// Single instance's silhouette, dilated — the per-food carving constraint
    /// once the food's instance in a view is known.
    static func instanceMask(from map: LabelMap, label: UInt8) -> SegmentMask? {
        guard label != 0 else { return nil }
        return mask(from: map) { $0 == label }
    }

    private static func mask(from map: LabelMap, where predicate: (UInt8) -> Bool) -> SegmentMask? {
        var data = [Bool](repeating: false, count: map.width * map.height)
        for i in map.labels.indices where predicate(map.labels[i]) {
            data[i] = true
        }
        let grown = dilated(data, width: map.width, height: map.height)
        let count = grown.lazy.filter { $0 }.count
        guard count > 100 else { return nil }
        return SegmentMask(width: map.width, height: map.height, data: grown, pixelCount: count)
    }

    /// One-pixel 8-neighbour morphological dilation. Internal for testing.
    static func dilated(_ data: [Bool], width: Int, height: Int) -> [Bool] {
        var out = data
        for y in 0..<height {
            for x in 0..<width where !data[y * width + x] {
                neighbours: for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, nx < width, ny >= 0, ny < height, data[ny * width + nx] {
                            out[y * width + x] = true
                            break neighbours
                        }
                    }
                }
            }
        }
        return out
    }

    /// Which food owns a mask pixel. A food is a candidate when the pixel's
    /// instance was chosen for it AND the pixel lies inside its (padded) bbox;
    /// among candidates, the nearest bbox centre wins, with distances scaled
    /// by each bbox's half-size so a small box isn't swallowed by a large
    /// neighbour. Internal (not private) for unit testing.
    static func nearestOwner(nx: CGFloat, ny: CGFloat, rects: [CGRect], eligible: [Bool]) -> Int? {
        var best = -1
        var bestDistance = CGFloat.infinity
        for i in rects.indices where eligible[i] {
            let r = rects[i]
            guard nx >= r.minX, nx <= r.maxX, ny >= r.minY, ny <= r.maxY else { continue }
            let dx = (nx - r.midX) / max(r.width / 2, 0.001)
            let dy = (ny - r.midY) / max(r.height / 2, 0.001)
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                best = i
            }
        }
        return best >= 0 ? best : nil
    }
}
