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

        var deltas = [Double](repeating: 0.0, count: inputs.count)
        let learningRate = 0.01

        for _ in 0..<iterations {
            let predictedWeight = inputs.enumerated().reduce(0.0) { acc, pair in
                let (i, input) = pair
                return acc + input.volumeCM3 * (input.densityPrior + deltas[i])
            }

            let residual = targetWeightGrams - predictedWeight
            let gradient = computeGradient(inputs: inputs, deltas: deltas, residual: residual)

            for i in inputs.indices {
                deltas[i] += learningRate * gradient[i]
                let adjustedDensity = inputs[i].densityPrior + deltas[i]
                deltas[i] = min(max(adjustedDensity, inputs[i].densityMin), inputs[i].densityMax) - inputs[i].densityPrior
            }
        }

        let finalWeight = inputs.enumerated().reduce(0.0) { acc, pair in
            let (i, input) = pair
            return acc + input.volumeCM3 * (input.densityPrior + deltas[i])
        }

        if abs(finalWeight - targetWeightGrams) > 1.0 {
            let correctionFactor = targetWeightGrams / max(finalWeight, 0.001)
            for i in inputs.indices {
                let rawMass = inputs[i].volumeCM3 * (inputs[i].densityPrior + deltas[i])
                let correctedMass = rawMass * correctionFactor
                let correctedDensity = correctedMass / max(inputs[i].volumeCM3, 0.001)
                let clampedDensity = min(max(correctedDensity, inputs[i].densityMin), inputs[i].densityMax)
                deltas[i] = clampedDensity - inputs[i].densityPrior
            }
        }

        return inputs.enumerated().map { i, input in
            let adjustedDensity = min(max(input.densityPrior + deltas[i], input.densityMin), input.densityMax)
            let mass = input.volumeCM3 * adjustedDensity
            return OptimizationResult(
                foodName: input.foodName,
                resolvedMassGrams: mass,
                adjustedDensity: adjustedDensity,
                deltaFromPrior: deltas[i]
            )
        }
    }

    private func computeGradient(inputs: [OptimizationInput], deltas: [Double], residual: Double) -> [Double] {
        var gradients = [Double](repeating: 0.0, count: inputs.count)

        let totalVariance = inputs.reduce(0.0) { $0 + $1.variance }
        guard totalVariance > 0 else {
            let equalShare = 1.0 / Double(inputs.count)
            return [Double](repeating: equalShare, count: inputs.count)
        }

        for i in inputs.indices {
            let varianceWeight = inputs[i].variance / totalVariance
            let constraintGradient = inputs[i].volumeCM3 * varianceWeight * residual

            let regularization = -2.0 * deltas[i] / max(inputs[i].variance * inputs[i].variance, 1e-8)
            gradients[i] = constraintGradient + regularization * 0.001
        }

        return gradients
    }
}
