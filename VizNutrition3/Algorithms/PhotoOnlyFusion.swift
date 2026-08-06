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
            // geometry prior and let the portion estimate carry the item. This
            // mirrors `densityClamped` on the weighted path.
            var volumeImplausible = false
            if let dMax = it.densityMax, dMax > 0, vPrime > 0 {
                volumeImplausible = (llm / vPrime) > dMax
            }
            if volumeImplausible {
                // The two signals contradict and one of them is physically
                // impossible: no blend of an impossible number is better than
                // the possible one alone, so the portion estimate carries the
                // item outright — the same treatment as an unmeasured volume.
                // (Validated offline: 7/31 replay grams 18.3%→16.6%.)
                let debug = String(format: " · llm %.0fg bias %.0fcm³ VOL! → llm", llm, bias)
                return ItemOutput(massGrams: llm,
                                  lowConfidence: true,
                                  usedLLM: true,
                                  debug: debug)
            }

            let sigmaGeom = gatePassed ? sigmaGeomGood : sigmaGeomBad
            let wG = 1 / (sigmaGeom * sigmaGeom)
            let wL = 1 / (sigmaLLM * sigmaLLM)
            let mass = exp((wG * log(gGeom) + wL * log(llm)) / (wG + wL))

            let debug = String(format: " · llm %.0fg bias %.0fcm³ r %.2f%@ → %.0fg",
                               llm, bias, r, gatePassed ? "" : " LOW", mass)
            return ItemOutput(massGrams: mass,
                              lowConfidence: !gatePassed,
                              usedLLM: true,
                              debug: debug)
        }
    }
}
