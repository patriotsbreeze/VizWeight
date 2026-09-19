import Foundation
import CoreGraphics
import ARKit
import simd

/// Shared identify → segment → per-item volume pipeline.
/// Used by both the single-meal `ResultsViewModel` and the before/after `ConsumedViewModel`.
struct MealAnalyzer {
    private let foodIDService = FoodIdentificationService()
    private let densityDB = DensityDatabaseService.shared
    private let heightMap = HeightMapVolume()
    private let chbs = ConvexHullBySlices()
    private let meshVolume = MeshVolume()
    private let topSide = TopSideVolume()
    private let maskService = FoodMaskService()

    /// Identifies foods in the frame and computes a geometric volume (cm³) for each.
    /// Returns one `FoodComponentResult` per identified food (mass/nutrition unresolved).
    func analyze(frame: CapturedFrame) async throws -> [FoodComponentResult] {
        let identified = try await identify(frame: frame)
        return try await computeVolumes(frame: frame, foods: identified)
    }

    /// Just the identification step — returns each food with its alternatives so a
    /// confirm UI can let the user correct labels before volumes are computed.
    func identify(frame: CapturedFrame) async throws -> [FoodIdentification] {
        try await foodIDService.identify(image: frame.rgbImage)
    }

    /// Computes a geometric volume (cm³) for each already-identified food. Split
    /// from `analyze` so the multi-view flow can insert a user confirm/correct
    /// step between identification and volume estimation without re-running Gemini.
    func computeVolumes(frame: CapturedFrame, foods identified: [FoodIdentification], useTopSide: Bool = false) async throws -> [FoodComponentResult] {
        let processor = PointCloudProcessor()
        let imageSize = CGSize(
            width: frame.rgbImage.size.width,
            height: frame.rgbImage.size.height
        )

        // Remove the table/plate surface before segmenting so it can't inflate
        // any item's footprint. Columns are later integrated down to this plane.
        // Also cap the height: keep only a band just above the table so tall
        // background (walls, the rest of the room) can't be swept into a segment.
        let tableY = processor.detectTablePlaneY(frame.pointCloud)
        // Band above the table to keep. 0.15 m truncated tall plated items
        // (stacked burgers, sandwiches, filled glasses), collapsing their height
        // and undercounting volume → mass → calories. 0.30 m clears realistic
        // food heights while still excluding walls / the rest of the room.
        let maxFoodHeight: Float = 0.30  // metres above the table
        let foodCloud = tableY.map {
            frame.pointCloud
                .keepingAbove(planeY: $0)
                .keepingBelow(planeY: $0 + maxFoodHeight)
        } ?? frame.pointCloud

        // Pipeline version marker — bump when segmentation/volume logic changes
        // so a device log proves which build produced it.
        let (bbMin, bbMax) = frame.pointCloud.boundingBox
        print("[Analyze] pipeline v11 · cloud \(frame.pointCloud.count) pts, Y range [\(String(format: "%.3f", bbMin.y)), \(String(format: "%.3f", bbMax.y))], tableY \(tableY.map { String(format: "%.3f", $0) } ?? "nil"), aboveTable \(foodCloud.count) pts")

        // Pixel-accurate subject masks (on-device Vision). Where available they
        // replace the rectangular bbox for segmentation, so table/plate pixels
        // never enter a segment; nil entries fall back to the bbox.
        let masks = maskService.masks(for: frame.rgbImage, foods: identified)

        // Visual-hull carving constraints from the secondary keyframes: a point
        // must sit inside the foreground silhouette of every view that sees it.
        // The capture view's own mask already constrains one angle; these add
        // the others, which is what removes the misregistration shell that a
        // single silhouette cannot. One Vision run per keyframe produces the
        // label grid; the union mask carves generically first, and the same
        // grid later provides per-food instance masks for refinement.
        struct KeyframeMap {
            let map: FoodMaskService.LabelMap
            let camera: ARCamera
            let imageSize: CGSize
        }
        let keyframeMaps: [KeyframeMap] = frame.keyframes.compactMap { kf in
            guard let m = maskService.labelMap(for: kf.image) else { return nil }
            return KeyframeMap(map: m, camera: kf.camera, imageSize: kf.imageSize)
        }
        let carveViews: [CarveView] = keyframeMaps.compactMap { km in
            guard let fg = FoodMaskService.unionMask(from: km.map) else { return nil }
            return CarveView(mask: fg, camera: km.camera, imageSize: km.imageSize)
        }
        if !frame.keyframes.isEmpty {
            print("[Carve] \(carveViews.count)/\(frame.keyframes.count) keyframe(s) yielded foreground masks")
        }

        let segments = processor.buildSegments(
            from: foodCloud,
            foods: identified,
            camera: frame.camera,
            imageSize: imageSize,
            masks: masks
        )

        // Results are keyed by index, not food name: Gemini can return two items
        // with the same name (e.g. two fried eggs), and name-keyed maps would
        // collapse them into one volume entry.
        var volumes = [Double](repeating: 0, count: segments.count)
        var densities = [DensityEntry?](repeating: nil, count: segments.count)
        var debugs = [String](repeating: "", count: segments.count)
        var measured = [Bool](repeating: false, count: segments.count)
        // Provenance tags beside the numbers (diagnostics only — nothing reads
        // them to compute a volume or a mass): which estimator produced each
        // volume and which tier of the density chain produced each prior.
        var methods = [String](repeating: "", count: segments.count)
        var densitySources = [String](repeating: "", count: segments.count)
        // Photo-only counterfactual: same estimator chain, per-item support base
        // (see detectLocalSupportY). Computed for every mode but READ only by the
        // no-scale mass paths — weighted flows keep using `volumes`.
        var photoVolumes = [Double](repeating: 0, count: segments.count)

        for (segIdx, segment) in segments.enumerated() {
            let name = segment.food.name
            // Density priors: curated local DB → FAO/INFOODS local (offline,
            // 622 measured densities) → Aqua-Calc → USDA → category fallback.
            // Never nil, so the optimizer always gets a real prior.
            let entry: DensityEntry
            if let local = densityDB.lookup(foodName: name) {
                entry = local
                densitySources[segIdx] = "curated:\(local.name)"
            } else if let fao = densityDB.lookupFAO(foodName: name) {
                entry = fao
                densitySources[segIdx] = "fao:\(fao.name)"
            } else if let aqua = await densityDB.lookupFromAquaCalc(foodName: name) {
                entry = aqua
                densitySources[segIdx] = "aquacalc"
            } else if let usda = await densityDB.lookupFromUSDA(foodName: name) {
                entry = usda
                densitySources[segIdx] = "usda"
            } else {
                entry = densityDB.fallbackEntry(for: name)
                densitySources[segIdx] = "fallback"
            }
            densities[segIdx] = entry

            // Carve against the secondary views first, then drop plate rim /
            // neighbouring-food points that fall inside the region but aren't
            // part of this item, then trim stray points sitting far above the
            // food's bulk (hand, taller neighbour) that would otherwise inflate
            // the measured top and every volume.
            let carvedCloud = segment.pointCloud.carved(by: carveViews)
            if carvedCloud.count != segment.pointCloud.count {
                print("[Analyze] '\(name)': carved \(segment.pointCloud.count) → \(carvedCloud.count) pts (\(carveViews.count) views)")
            }
            let clustered = carvedCloud.largestCluster()
            var cleanCloud = tableY.map { clustered.trimmingTopOutliers(baseY: $0) } ?? clustered

            // Shed a table/plate sheet the segment is resting on. The global
            // table cut removes the table's modal plane, but a tilted table (or
            // a plate above it) leaves a flat strip that stays 8-connected to
            // the food, stretches the footprint, and inflates the volume. If a
            // flat layer sits at the segment's bottom, cut below it and
            // integrate from that surface instead.
            //
            // Two guards decide whether the cut was RIGHT, not just possible:
            // - enough points must survive (a flat-topped food's top face also
            //   reads as a flat layer; cutting it would gut the segment), and
            // - the horizontal footprint must shrink meaningfully — that's the
            //   entire purpose of the cut. A dome losing its base ring shrinks
            //   only a few percent, a shed table strip shrinks a lot, so this
            //   cleanly separates "cut into the food" from "removed the table".
            func horizontalExtent(_ c: PointCloud) -> Float {
                let (mn, mx) = c.boundingBox
                return max(mx.x - mn.x, mx.z - mn.z)
            }
            var segmentBaseY = tableY

            // Iteratively shed table/plate strips. Candidate cut heights per
            // pass: the flatness detector's sheet, then blind cuts 10/15/20 mm
            // above the segment's current base (a tilted table spreads its strip
            // past the detector's 6 mm window, and a strip can sit ~2 cm above
            // the table's modal plane — a real scan had one at 21 mm the single
            // 10/15 mm cuts never reached). Blind cuts are safe because
            // acceptance is geometric, not threshold-tuned: the footprint must
            // shrink ≥15%. Shaving the base off any normal food barely moves its
            // footprint (a sphere's equator, a box's walls, a cone's slope), so
            // those cuts self-revert — and the same guard terminates the loop
            // the first pass nothing shrinks, so iteration cannot eat the food.
            // Hard ceiling on how deep shedding may cut, measured from the
            // segment's ORIGINAL base. A real table/plate strip sits within
            // ~2 cm of the base; on a smeared scan (junk at many heights) the
            // extent guard alone kept approving pass after pass and stacked
            // cuts 3–5 cm up — integrating a 7 cm peach from its shoulders.
            // Better to leave residual junk than to eat the food.
            let initialMinY = cleanCloud.points.map { $0.position.y }.min() ?? 0
            let maxCutY = initialMinY + 0.022
            // Where to integrate DOWN TO after shedding. A detector-found sheet
            // is a real flat surface the food rests on (a plate) → the base
            // rises to it. A blind cut removes misregistered junk strips around
            // TABLE-resting food → the food's true base is still the table, and
            // raising the base to the cut was silently discarding the fruit's
            // bottom 15–25 mm (mango read −45% from exactly this).
            var detectorBaseY: Float? = nil
            for _ in 0..<4 {
                let extentBefore = horizontalExtent(cleanCloud)
                // (cutY, cameFromDetector)
                var cutCandidates: [(Float, Bool)] = []
                if let detected = processor.detectSegmentSheetY(cleanCloud), detected <= maxCutY {
                    cutCandidates.append((detected, true))
                }
                let segYs = cleanCloud.points.map { $0.position.y }
                if let segMinY = segYs.min(), let segMaxY = segYs.max(), segMaxY - segMinY > 0.045 {
                    for depth in [Float(0.010), 0.015, 0.020] where segMinY + depth <= maxCutY {
                        cutCandidates.append((segMinY + depth, false))
                    }
                }
                var accepted = false
                for (cutY, fromDetector) in cutCandidates {
                    let shed = cleanCloud.keepingAbove(planeY: cutY, tolerance: 0.002).largestCluster()
                    let extentAfter = horizontalExtent(shed)
                    let enoughLeft = shed.count >= max(30, cleanCloud.count / 4)
                    let footprintShrank = extentBefore > 0 && extentAfter <= 0.85 * extentBefore
                    if enoughLeft && footprintShrank {
                        // A cut only counts as a PLATE (raising the integration
                        // base) when the sheet sits clearly above the table —
                        // plate thickness + rim is ≥ ~1.5 cm. The flatness
                        // detector also fires on misregistration strips hugging
                        // the table (a real scan called an 11 mm-high strip a
                        // "plate" and discarded the mango's bottom slab); those
                        // must shed as junk with the base staying on the table.
                        let heightAboveTable = tableY.map { cutY - $0 } ?? 0
                        let isPlate = fromDetector && heightAboveTable > 0.015
                        print("[Analyze] '\(name)': shed \(isPlate ? "plate" : "junk") at \(String(format: "%.3f", cutY)) (+\(String(format: "%.0f", heightAboveTable * 1000)) mm) — \(cleanCloud.count) → \(shed.count) pts, extent \(String(format: "%.2f", extentBefore)) → \(String(format: "%.2f", extentAfter)) m")
                        cleanCloud = shed
                        if isPlate { detectorBaseY = max(detectorBaseY ?? cutY, cutY) }
                        accepted = true
                        break
                    }
                }
                if !accepted { break }
            }
            // Plate found → integrate to the plate top. Only junk shed → the
            // food still rests on the table; keep the table as the base so its
            // bottom slab isn't discarded.
            if let plateY = detectorBaseY {
                segmentBaseY = max(segmentBaseY ?? plateY, plateY)
            }

            // Per-food instance refinement. The union carve keeps anything
            // inside ANY subject's silhouette — a neighbouring food, or shell
            // points between two foods, survive it. Identify WHICH Vision
            // instance this food is in each keyframe (project its own points
            // and vote on the label underneath), then carve against that
            // single instance's silhouette. When Vision merged neighbours into
            // one instance the vote returns that shared label and this is a
            // no-op — never worse than the union.
            if !keyframeMaps.isEmpty, cleanCloud.count >= 60 {
                var refineViews: [CarveView] = []
                for km in keyframeMaps {
                    guard let label = Self.dominantLabel(of: cleanCloud, in: km.map, camera: km.camera, imageSize: km.imageSize),
                          let m = FoodMaskService.instanceMask(from: km.map, label: label) else { continue }
                    refineViews.append(CarveView(mask: m, camera: km.camera, imageSize: km.imageSize))
                }
                if !refineViews.isEmpty {
                    let refined = cleanCloud.carved(by: refineViews).largestCluster()
                    if refined.count != cleanCloud.count, refined.count >= 30 {
                        print("[Analyze] '\(name)': instance-refined \(cleanCloud.count) → \(refined.count) pts (\(refineViews.count) views)")
                        cleanCloud = refined
                    }
                }
            }
            let usedMask = segIdx < masks.count && masks[segIdx] != nil
            print("[Analyze] '\(name)': \(usedMask ? "mask" : "bbox") subset \(segment.pointCloud.count) pts → cluster \(clustered.count) → trimmed \(cleanCloud.count) pts")

            // Mesh volume is shape-agnostic and preferred whenever ARKit produced
            // a reconstruction; it measures the real surface rather than assuming
            // a prism (height map) or spheroid (ellipsoid fit). Integrates down
            // to the segment's own base (plate surface when one was shed,
            // otherwise the table). Falls back to the point-cloud estimators
            // when the mesh hasn't covered the item (returns 0).
            let meshRes = segmentBaseY.map {
                meshVolume.computeVolume(triangles: frame.meshTriangles, footprint: cleanCloud, baseY: $0)
            }

            // Top+side capture: prefer the elliptical-slice estimator, which uses
            // the reliably-measured footprint width (top view) and height (side
            // view) instead of a shape assumption. Needs a base plane to measure
            // height from; falls back to the generic chain when degenerate.
            let topSideRes = (useTopSide ? segmentBaseY : nil).map {
                topSide.computeVolume(from: cleanCloud, baseY: $0)
            }
            let topSideCM3 = topSideRes?.volumeCM3 ?? 0

            let volume: Double
            let method: String
            if useTopSide && topSideCM3 > 0.5 {
                volume = topSideCM3
                method = "topside"
            } else if let meshRes, meshRes.volumeCM3 > 0.5, meshRes.triangleCount >= 150 {
                // Require real mesh support: ARKit meshes fruit-sized objects
                // poorly, and a few dozen triangles produce garbage volumes
                // (39 tris read a 425 cm³ mango as 26 cm³ on a real scan).
                volume = meshRes.volumeCM3
                method = "mesh"
            } else if entry.algorithm == "chbs" || segment.food.isGranular {
                volume = chbs.computeVolume(from: cleanCloud)
                method = "hull"
            } else {
                volume = heightMap.computeVolume(from: cleanCloud, baseY: segmentBaseY)
                method = "heightmap"
            }
            volumes[segIdx] = max(volume, 0.1)
            methods[segIdx] = method
            // A segment with almost no LiDAR points, or one every estimator read
            // as ~zero, was not actually measured — its "volume" is noise.
            measured[segIdx] = cleanCloud.count >= 20 && volume > 0.5

            // Compact on-device diagnostic (no Xcode console when running
            // untethered): which estimator ran, the table base it integrated to,
            // the measured food top, and how much mesh was available.
            let baseStr = segmentBaseY.map { String(format: "%.3f", $0) } ?? "nil"
            var dbg = "\(method) · \(usedMask ? "mask" : "bbox") · base \(baseStr) · top \(String(format: "%.1f", meshRes?.topCM ?? 0))cm · \(meshRes?.triangleCount ?? 0)/\(frame.meshTriangles.count) tris · \(frame.meshAnchorCount) anch · \(cleanCloud.count) pts"
            if method == "topside", let r = topSideRes {
                // Surface the overhang decision so it's visible in-app without a
                // tethered Xcode console.
                dbg += " · oh \(r.overhang ? "Y" : "N") fill \(String(format: "%.2f", r.fill)) asp \(String(format: "%.2f", r.aspect)) tall \(String(format: "%.2f", r.tallRatio))"
            }

            // Photo-only counterfactual volume: re-integrate from the item's own
            // support surface when it sits meaningfully above the global base.
            // Input is segmentBaseY (not tableY) so this composes raise-only on
            // top of a shed-detected plate. Logged for every mode — a weighted
            // validation scan then carries both the scale ground truth and the
            // photo-only counterfactual (`pvol`) per item.
            var photoVolume = volumes[segIdx]
            if let gBase = segmentBaseY {
                let support = processor.detectLocalSupportY(
                    item: cleanCloud, scene: frame.pointCloud, globalBaseY: gBase)
                if support.raisedM > 0 {
                    photoVolume = photoOnlyVolume(
                        cleanCloud: cleanCloud, baseY: support.baseY, useTopSide: useTopSide,
                        meshTriangles: frame.meshTriangles, entry: entry,
                        isGranular: segment.food.isGranular)
                    // Two-sided clamp. Upper: shrink-only — a raised base can
                    // flip which estimator wins (e.g. the mesh triangle gate)
                    // and the replacement can read HIGHER than the uncorrected
                    // value; a correction for over-read must never increase
                    // the volume. Lower: the slab bound — the raise can only
                    // remove footprint × raise, so a bigger loss is an
                    // estimator artifact (see slabBoundedPhotoVolume).
                    let footprintCM2 = Self.footprintAreaCM2(of: cleanCloud)
                    photoVolume = Self.slabBoundedPhotoVolume(
                        photoVolume: photoVolume, rawVolume: volumes[segIdx],
                        footprintCellCM2: footprintCM2, raisedM: support.raisedM)
                    dbg += String(format: " · pbase %.3f(+%.0fmm %@) slab %.0f pvol %.0f",
                                  support.baseY, support.raisedM * 1000,
                                  support.source.rawValue,
                                  footprintCM2 * Double(support.raisedM) * 100.0 * 1.2,
                                  photoVolume)
                }
            }
            photoVolumes[segIdx] = photoVolume

            debugs[segIdx] = dbg
        }

        // An unmeasured item still sits on the plate and owns part of the scale
        // weight. Leaving its volume at the 0.1 floor would starve it of mass and
        // silently leak its calories into the other items, so substitute the mean
        // measured volume as a rough stand-in and let the optimizer's inflated
        // uncertainty (see ResultsViewModel) plus the UI flag do the honest work.
        let measuredVolumes = zip(volumes, measured).filter { $0.1 }.map { $0.0 }
        if !measuredVolumes.isEmpty {
            let meanVolume = measuredVolumes.reduce(0, +) / Double(measuredVolumes.count)
            for i in volumes.indices where !measured[i] {
                volumes[i] = meanVolume
                print("[Analyze] '\(segments[i].food.name)': volume not measured — substituting mean \(String(format: "%.1f", meanVolume)) cm³")
            }
        }
        // Mirror the stand-in substitution for the photo-only counterfactual.
        let measuredPhotoVolumes = zip(photoVolumes, measured).filter { $0.1 }.map { $0.0 }
        if !measuredPhotoVolumes.isEmpty {
            let meanPhotoVolume = measuredPhotoVolumes.reduce(0, +) / Double(measuredPhotoVolumes.count)
            for i in photoVolumes.indices where !measured[i] {
                photoVolumes[i] = meanPhotoVolume
            }
        }

        return buildResults(identified: identified, volumes: volumes, photoVolumes: photoVolumes, densities: densities,
                            debugs: debugs, measured: measured, methods: methods, densitySources: densitySources)
    }

    /// Votes on which Vision instance a segment IS in a given view: project a
    /// sample of the segment's points into the view and take the majority
    /// nonzero label under them. Requires enough visible samples and a clear
    /// majority (≥30%), else nil (that view then refines nothing).
    private static func dominantLabel(
        of cloud: PointCloud,
        in map: FoodMaskService.LabelMap,
        camera: ARCamera,
        imageSize: CGSize
    ) -> UInt8? {
        let pts = cloud.points
        guard !pts.isEmpty else { return nil }
        let t = camera.transform.columns.3
        let camPos = SIMD3<Float>(t.x, t.y, t.z)
        let c2 = camera.transform.columns.2
        let forward = -SIMD3<Float>(c2.x, c2.y, c2.z)

        var counts: [UInt8: Int] = [:]
        var visible = 0
        let step = max(1, pts.count / 150)
        var i = 0
        while i < pts.count {
            let p = pts[i]
            i += step
            guard simd_dot(p.position - camPos, forward) > 0.05 else { continue }
            let projected = camera.projectPoint(p.position, orientation: .landscapeRight, viewportSize: imageSize)
            let nx = projected.x / imageSize.width
            let ny = projected.y / imageSize.height
            guard nx >= 0, nx < 1, ny >= 0, ny < 1 else { continue }
            visible += 1
            let label = map.label(nx: nx, ny: ny)
            if label != 0 { counts[label, default: 0] += 1 }
        }
        guard visible >= 20,
              let best = counts.max(by: { $0.value < $1.value }),
              best.value * 10 >= visible * 3 else { return nil }
        return best.key
    }

    private func buildResults(
        identified: [FoodIdentification],
        volumes: [Double],
        photoVolumes: [Double] = [],
        densities: [DensityEntry?],
        debugs: [String],
        measured: [Bool],
        methods: [String] = [],
        densitySources: [String] = []
    ) -> [FoodComponentResult] {
        identified.enumerated().map { i, food in
            FoodComponentResult(
                food: food,
                volumeCM3: i < volumes.count ? volumes[i] : 1.0,
                densityEntry: i < densities.count ? densities[i] : densityDB.fallbackEntry(for: food.name),
                volumeDebug: i < debugs.count ? debugs[i] : "",
                volumeMeasured: i < measured.count ? measured[i] : false,
                volumeCM3PhotoOnly: i < photoVolumes.count ? photoVolumes[i] : 0,
                volumeMethod: i < methods.count ? methods[i] : "",
                densitySource: i < densitySources.count ? densitySources[i] : ""
            )
        }
    }

    /// Physical bound on the local-support correction. Raising the integration
    /// base by `raisedM` can remove at most the slab between the two bases —
    /// footprint area × raise (+20% slack for tilt and grid quantisation). A
    /// re-integration that loses MORE than that hit an artifact, not geometry:
    /// the raised base can flip which estimator wins, and a top+45 scan of a
    /// small item has no points below its visible shoulder, so the new
    /// integration silently drops whole columns (07/31: cherries re-read
    /// 23 cm³ for 40.7 g — 1.77 g/cm³, denser than any food). Clamp the
    /// corrected volume to [raw − slab, raw]. Pure and static for unit tests.
    static func slabBoundedPhotoVolume(
        photoVolume: Double,
        rawVolume: Double,
        footprintCellCM2: Double,
        raisedM: Float
    ) -> Double {
        let slabCM3 = footprintCellCM2 * Double(raisedM) * 100.0 * 1.2
        let floorCM3 = max(rawVolume - slabCM3, 0.1)
        return min(max(photoVolume, floorCM3), rawVolume)
    }

    /// Footprint area (cm²) on the same 1 cm XZ grid `detectLocalSupportY`
    /// uses, so the slab bound and the support detector agree on extent.
    static func footprintAreaCM2(of cloud: PointCloud, cellSize: Float = 0.01) -> Double {
        var cells = Set<SIMD2<Int32>>()
        for p in cloud.points {
            cells.insert(SIMD2(Int32(floorf(p.position.x / cellSize)),
                               Int32(floorf(p.position.z / cellSize))))
        }
        return Double(cells.count) * Double(cellSize * cellSize) * 10_000.0
    }

    /// Photo-only volume: the exact estimator-selection chain from
    /// `computeVolumes`, re-run against a per-item support base. Kept as a
    /// separate helper so the weighted path's chain is untouched line-for-line.
    private func photoOnlyVolume(
        cleanCloud: PointCloud,
        baseY: Float,
        useTopSide: Bool,
        meshTriangles: [MeshTriangle],
        entry: DensityEntry,
        isGranular: Bool
    ) -> Double {
        let meshRes = meshVolume.computeVolume(triangles: meshTriangles, footprint: cleanCloud, baseY: baseY)
        let topSideCM3 = useTopSide ? topSide.computeVolume(from: cleanCloud, baseY: baseY).volumeCM3 : 0
        if useTopSide && topSideCM3 > 0.5 {
            return topSideCM3
        } else if meshRes.volumeCM3 > 0.5, meshRes.triangleCount >= 150 {
            return meshRes.volumeCM3
        } else if entry.algorithm == "chbs" || isGranular {
            // CHBS slices from the cloud's own floor — base-free, no additive
            // error to correct; identical to the legacy value by construction.
            return chbs.computeVolume(from: cleanCloud)
        } else {
            return heightMap.computeVolume(from: cleanCloud, baseY: baseY)
        }
    }
}
