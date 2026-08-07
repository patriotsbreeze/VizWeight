import Foundation

/// Fuses geometric mass (LiDAR volume × density prior) with an LLM portion
/// estimate for the photo-only flow, where no scale weight anchors the result.
///
/// Validated offline against the combined validation spreadsheet
/// (scripts/simulate_photoonly_fusion.py — keep the constants in sync): on the
/// broken-base 07/24 session fusion cut mean gram error 183% → ~35%; on a
/// good-base 07/17-style session it holds a ~10% median.
///
/// Pure functions, no I/O — mirrors `BayesianOptimizer`'s testable style. The
/// optimizer itself is deliberately NOT reused here: its hard Σρ·V = W
/// constraint treats the target as ground truth, and hard-pinning to a ~33%%-
/// error LLM total measured worse than per-item soft fusion.
enum PhotoOnlyFusion {

    struct ItemInput {
        let volumeCM3: Double
        let densityMean: Double
        let volumeMeasured: Bool
        /// LLM grams estimate for this item; nil when the call failed or the
        /// model's entry was invalid.
        let llmGrams: Double?
        /// Upper bound of the food's plausible density band (`DensityEntry
        /// .density_max`). Used to catch an impossibly SMALL volume — see the
        /// plausibility check in `fuse`. nil disables that check.
        var densityMax: Double? = nil
    }

    struct ItemOutput {
        let massGrams: Double
        /// Geometry and LLM disagreed beyond the gate (or only one weak signal
        /// existed) — surface in the UI.
        let lowConfidence: Bool
        let usedLLM: Bool
        /// Compact diagnostic, appended to the item's volumeDebug.
        let debug: String
    }

    // Constants shared with the Python harness — change both together.
    static let sigmaLLM = 0.33          // measured photo-estimator proxy error
    static let sigmaGeomGood = 0.10     // geometry error with a trustworthy base
    static let sigmaGeomBad = 0.60      // soft distrust when the gate fails
    static let gateLow = 0.6
    static let gateHigh = 1.6
    static let biasVolumeFloor = 0.2    // V' >= 0.2 * V after bias subtraction

    /// H2 hybrid allocation for WEIGHTED captures: the fusion decides the
    /// SPLIT, the scale decides the TOTAL. Each item's fused mass (geometry ×
    /// LLM portion estimate, with all of `fuse`'s self-defense) is rescaled by
    /// one factor so the plate sums exactly to the scale weight.
    ///
    /// Validated offline on the 07/31 + 08/07 sessions (scripts/
    /// simulate_photoonly_fusion.py): vs the V×ρ Bayesian split, grams MAE
    /// 26.5%→12.1% on 08/07 (broken egg volumes) at the cost of 10.5%→13.7%
    /// on 07/31 (LLM noise on an already-good split); plate kcal improved on
    /// both dates (12.1→10.2%, 19.1→8.8%).
    ///
    /// Returns nil when it cannot honestly allocate — no scale weight, no LLM
    /// signal on any item (the split would be pure geometry ratios, which the
    /// Bayesian optimizer handles better via density bands), or a degenerate
    /// fused total. The caller keeps its legacy split in that case.
    static func allocate(items: [ItemInput], totalWeightGrams: Double) -> [ItemOutput]? {
        guard totalWeightGrams > 0, !items.isEmpty else { return nil }
        let fused = fuse(items: items)
        guard fused.contains(where: { $0.usedLLM }) else { return nil }
        let fusedTotal = fused.reduce(0) { $0 + $1.massGrams }
        guard fusedTotal > 0 else { return nil }
        let scale = totalWeightGrams / fusedTotal
        return fused.map { out in
            ItemOutput(massGrams: out.massGrams * scale,
                       lowConfidence: out.lowConfidence,
                       usedLLM: out.usedLLM,
                       debug: out.debug + String(format: " · h2 ×%.2f → %.0fg",
                                                 scale, out.massGrams * scale))
        }
    }

    static func fuse(items: [ItemInput]) -> [ItemOutput] {
        // Stage 1 — shared base-plane bias. A too-low base adds roughly the
        // same phantom volume to every item on the support; the smallest
        // (volume − LLM-implied volume) across items is a conservative estimate
        // of that shared excess. `min` (not median) protects good sessions:
        // one honest item pins the bias near zero. Needs ≥2 dual-signal items.
        var deltas: [Double] = []
        for it in items where it.volumeMeasured {
            if let llm = it.llmGrams, llm > 0 {
                deltas.append(it.volumeCM3 - llm / it.densityMean)
            }
        }
        let bias = deltas.count >= 2 ? max(0, deltas.min() ?? 0) : 0

        return items.map { it in
            let geomRaw = it.volumeCM3 * it.densityMean
            guard let llm = it.llmGrams, llm > 0 else {
                // No LLM signal: exactly today's math (V × ρ), flagged only when
                // the volume itself was never measured.
                return ItemOutput(massGrams: geomRaw,
                                  lowConfidence: !it.volumeMeasured,
                                  usedLLM: false,
                                  debug: "")
            }
            guard it.volumeMeasured else {
                // No real geometry: the LLM estimate is strictly better than the
                // mean-volume stand-in, but it is a single soft signal — flag it.
                return ItemOutput(massGrams: llm,
                                  lowConfidence: true,
                                  usedLLM: true,
                                  debug: String(format: " · llm %.0fg (no vol)", llm))
            }

            // Stage 2 — gate + log-domain inverse-variance blend.
            let vPrime = max(it.volumeCM3 - bias, biasVolumeFloor * it.volumeCM3)
            let gGeom = vPrime * it.densityMean
            let r = gGeom / llm
            let gatePassed = r >= gateLow && r <= gateHigh

            // Stage 2b — is the VOLUME itself physically possible? The ratio
            // gate compares two estimates, so a density prior that is wrong in
            // the same direction as the volume cancels out and the gate passes.
            // On 07/31 the photo-only volume for cherries read 23 cm³ for 40.7 g
            // of fruit — 1.77 g/cm³, denser than any food — yet r was 0.66 and
            // the gate waved it through, so the item resolved 43% light. When
            // the portion estimate cannot fit inside the measured volume at ANY
            // plausible density, the volume is the term at fault: drop the tight
            // geometry prior. This mirrors `densityClamped` on the weighted path.
            //
            // Demote, don't hand over: an outright LLM takeover was tried and
            // measured WORSE on the full 07/31 live-LLM replay (grams MAE 25.6%
            // vs 22.0%, plate kcal 18.0% vs 14.1% — see session_0731 in
            // scripts/simulate_photoonly_fusion.py). The broken volume still
            // carries signal, and the sigma-bad blend caps the LLM's own
            // overshoots (KFC red pepper: llm +111% → blend +80%).
            var volumeImplausible = false
            if let dMax = it.densityMax, dMax > 0, vPrime > 0 {
                volumeImplausible = (llm / vPrime) > dMax
            }

            let distrustGeometry = !gatePassed || volumeImplausible
            let sigmaGeom = distrustGeometry ? sigmaGeomBad : sigmaGeomGood
            let wG = 1 / (sigmaGeom * sigmaGeom)
            let wL = 1 / (sigmaLLM * sigmaLLM)
            let mass = exp((wG * log(gGeom) + wL * log(llm)) / (wG + wL))

            let flag = volumeImplausible ? " VOL!" : (gatePassed ? "" : " LOW")
            let debug = String(format: " · llm %.0fg bias %.0fcm³ r %.2f%@ → %.0fg",
                               llm, bias, r, flag, mass)
            return ItemOutput(massGrams: mass,
                              lowConfidence: distrustGeometry,
                              usedLLM: true,
                              debug: debug)
        }
    }
}
