import Foundation

struct OptimizationInput {
    let foodName: String
    let volumeCM3: Double
    let densityPrior: Double
    let densityMin: Double
    let densityMax: Double
    /// Standard deviation σ of the density prior in g/cm³ (NOT σ²). Matches
    /// `DensityEntry.variance`; the optimizer squares it internally.
    let densitySigma: Double
}

struct OptimizationResult {
    let foodName: String
    let resolvedMassGrams: Double
    let adjustedDensity: Double
    let deltaFromPrior: Double
    /// True when the volume implied a density outside the food's plausible
    /// [min,max] range and had to be clamped — a strong signal the geometric
    /// volume is unreliable (e.g. an undersampled scan) even though the mass is
    /// still pinned to the scale weight.
    var densityClamped: Bool = false
}

final class BayesianOptimizer {

    func optimize(
        inputs: [OptimizationInput],
        targetWeightGrams: Double
    ) -> [OptimizationResult] {
        guard !inputs.isEmpty else { return [] }

        // Single ingredient: scale weight is ground truth, assign it directly
        if inputs.count == 1 {
            let input = inputs[0]
            let impliedDensity = input.volumeCM3 > 0 ? targetWeightGrams / input.volumeCM3 : input.densityPrior
            let density = input.volumeCM3 > 0
                ? min(max(impliedDensity, input.densityMin), input.densityMax)
                : input.densityPrior
            let clamped = input.volumeCM3 > 0 && (impliedDensity > input.densityMax || impliedDensity < input.densityMin)
            if clamped {
                print("[Optimizer] '\(input.foodName)': implied density \(String(format: "%.2f", impliedDensity)) g/cm³ outside [\(String(format: "%.2f", input.densityMin)), \(String(format: "%.2f", input.densityMax))] — volume \(String(format: "%.1f", input.volumeCM3)) cm³ likely unreliable for \(String(format: "%.0f", targetWeightGrams)) g (expected ≈ \(String(format: "%.0f", targetWeightGrams / input.densityPrior)) cm³)")
            }
            return [OptimizationResult(
                foodName: input.foodName,
                resolvedMassGrams: targetWeightGrams,
                adjustedDensity: density,
                deltaFromPrior: density - input.densityPrior,
                densityClamped: clamped
            )]
        }

        // Multiple ingredients: Bayesian MAP estimate of per-item density.
        //
        // Each density ρᵢ has a Gaussian prior N(μᵢ, σᵢ²); mass mᵢ = ρᵢ·Vᵢ; the
        // scale weight W is a hard constraint Σmᵢ = W. Minimising the prior cost
        // Σ(ρᵢ−μᵢ)²/2σᵢ² subject to ΣρᵢVᵢ = W has the closed form (Lagrange):
        //
        //   λ  = (Σ Vᵢμᵢ − W) / (Σ σᵢ²Vᵢ²)
        //   ρᵢ = μᵢ − λ·σᵢ²·Vᵢ
        //
        // The weight discrepancy is absorbed in proportion to σᵢ²Vᵢ², so
        // high-uncertainty / high-volume items move most while confident priors
        // stay put. Box constraints [min,max] are enforced by iteratively pinning
        // violators and re-solving over the remaining free items.

        let totalVolume = inputs.reduce(0.0) { $0 + $1.volumeCM3 }
        guard totalVolume > 0 else {
            let equalShare = targetWeightGrams / Double(inputs.count)
            return inputs.map { input in
                OptimizationResult(
                    foodName: input.foodName,
                    resolvedMassGrams: equalShare,
                    adjustedDensity: input.densityPrior,
                    deltaFromPrior: 0
                )
            }
        }

        let n = inputs.count
        // Effective prior variance σ² per item (the stored value is σ). Floor
        // avoids a zero-weight denominator and lets even a confident item flex
        // slightly under the hard constraint.
        let sigma2 = inputs.map { max($0.densitySigma * $0.densitySigma, 1e-6) }
        var density = inputs.map { $0.densityPrior }
        var pinned = [Bool](repeating: false, count: n)

        for _ in 0..<n {  // at most n pin events
            // Mass already committed by pinned items.
            var pinnedMass = 0.0
            var freeVolMu = 0.0   // Σ Vᵢμᵢ over free items
            var freeDenom = 0.0   // Σ σᵢ²Vᵢ² over free items
            for i in 0..<n where !pinned[i] {
                let v = inputs[i].volumeCM3
                freeVolMu += v * inputs[i].densityPrior
                freeDenom += sigma2[i] * v * v
            }
            for i in 0..<n where pinned[i] {
                pinnedMass += density[i] * inputs[i].volumeCM3
            }

            let remainingWeight = targetWeightGrams - pinnedMass
            guard freeDenom > 1e-12 else { break }

            let lambda = (freeVolMu - remainingWeight) / freeDenom

            // Solve free densities, find the worst box violation.
            var worstIndex = -1
            var worstExcess = 0.0
            for i in 0..<n where !pinned[i] {
                let v = inputs[i].volumeCM3
                let rho = inputs[i].densityPrior - lambda * sigma2[i] * v
                density[i] = rho
                let over = rho - inputs[i].densityMax
                let under = inputs[i].densityMin - rho
                let excess = max(over, under)
                if excess > worstExcess {
                    worstExcess = excess
                    worstIndex = i
                }
            }

            if worstIndex < 0 { break }  // all within bounds → solved

            // Pin the worst violator at its clamped bound, then re-solve the rest.
            let i = worstIndex
            density[i] = min(max(density[i], inputs[i].densityMin), inputs[i].densityMax)
            pinned[i] = true
        }

        // If every item ended pinned, the sum constraint may be unmet; rescale
        // masses proportionally so Σmᵢ = W is still guaranteed.
        var masses = (0..<n).map { density[$0] * inputs[$0].volumeCM3 }
        let massSum = masses.reduce(0, +)
        if massSum > 0, abs(massSum - targetWeightGrams) > 1e-6 {
            let factor = targetWeightGrams / massSum
            masses = masses.map { $0 * factor }
        }

        return inputs.enumerated().map { i, input in
            let mass = masses[i]
            let resolvedDensity = input.volumeCM3 > 0 ? mass / input.volumeCM3 : input.densityPrior
            return OptimizationResult(
                foodName: input.foodName,
                resolvedMassGrams: mass,
                adjustedDensity: resolvedDensity,
                deltaFromPrior: resolvedDensity - input.densityPrior,
                densityClamped: pinned[i]
            )
        }
    }
}
