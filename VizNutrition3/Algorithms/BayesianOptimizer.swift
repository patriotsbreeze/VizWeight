import Foundation

struct OptimizationInput {
    let foodName: String
    let volumeCM3: Double
    let densityPrior: Double
    let densityMin: Double
    let densityMax: Double
    let variance: Double
}

struct OptimizationResult {
    let foodName: String
    let resolvedMassGrams: Double
    let adjustedDensity: Double
    let deltaFromPrior: Double
}

final class BayesianOptimizer {

    func optimize(
        inputs: [OptimizationInput],
        targetWeightGrams: Double,
        iterations: Int = 100
    ) -> [OptimizationResult] {
        guard !inputs.isEmpty else { return [] }

        // Single ingredient: scale weight is ground truth, assign it directly
        if inputs.count == 1 {
            let input = inputs[0]
            let density = input.volumeCM3 > 0
                ? min(max(targetWeightGrams / input.volumeCM3, input.densityMin), input.densityMax)
                : input.densityPrior
            return [OptimizationResult(
                foodName: input.foodName,
                resolvedMassGrams: targetWeightGrams,
                adjustedDensity: density,
                deltaFromPrior: density - input.densityPrior
            )]
        }

        // Multiple ingredients: distribute total weight proportionally by volume,
        // then refine using density priors as soft constraints via gradient descent.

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

        // Start from volume-proportional shares
        var shares = inputs.map { $0.volumeCM3 / totalVolume }

        // Bayesian refinement: bias shares toward density-prior-consistent values
        for _ in 0..<iterations {
            var refinedShares = shares

            for i in inputs.indices {
                let input = inputs[i]
                let currentMass = shares[i] * targetWeightGrams
                let impliedDensity = input.volumeCM3 > 0
                    ? currentMass / input.volumeCM3
                    : input.densityPrior

                // Pull implied density toward prior — high variance = weak pull
                let pullStrength = 1.0 / (1.0 + input.variance * 20)
                let targetDensity = impliedDensity + (input.densityPrior - impliedDensity) * pullStrength * 0.02

                // Clamp to physical range
                let clampedDensity = min(max(targetDensity, input.densityMin), input.densityMax)
                let adjustedMass = input.volumeCM3 * clampedDensity
                refinedShares[i] = adjustedMass
            }

            // Normalize refined masses to sum = targetWeightGrams, convert to shares
            let refinedTotal = refinedShares.reduce(0, +)
            if refinedTotal > 0 {
                shares = refinedShares.map { ($0 / refinedTotal) }
            }
        }

        // Final: multiply shares by totalWeight — guaranteed to sum to targetWeightGrams
        return inputs.enumerated().map { i, input in
            let mass = shares[i] * targetWeightGrams
            let density = input.volumeCM3 > 0
                ? min(max(mass / input.volumeCM3, input.densityMin), input.densityMax)
                : input.densityPrior
            return OptimizationResult(
                foodName: input.foodName,
                resolvedMassGrams: mass,
                adjustedDensity: density,
                deltaFromPrior: density - input.densityPrior
            )
        }
    }
}
