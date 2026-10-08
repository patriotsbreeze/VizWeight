import Foundation
import SwiftData

@Model
final class FoodComponent {
    var id: UUID
    var name: String
    var resolvedMassGrams: Double
    var volumeCM3: Double
    var densityGPerCM3: Double
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var fiber: Double
    var algorithmUsed: String
    /// Compact volume-estimator diagnostic (method, base, top, tris, pts).
    /// Surfaced in the meal detail view for on-device inspection. Defaulted so
    /// existing stored meals migrate without loss.
    var volumeDebug: String = ""
    /// `NutritionSource.rawValue` of the per-100 g profile behind the macros
    /// ("usda", "brandDB", "nutritionLabel", "webSearch", "cofid", "estimate").
    /// Empty for meals saved before provenance was recorded — the detail view
    /// hides the Source caption rather than inventing one. Defaulted so the
    /// SwiftData migration stays lightweight, like `volumeDebug`.
    var nutritionSource: String = ""
    /// The database row / product / page the profile was matched to.
    var matchedDescription: String = ""
    /// Brand owner (Brand Database, Nutrition Label) or web domain (Web Search).
    var sourceDetail: String = ""
    /// True when the user moved the results-screen portion slider off the
    /// app's estimate, so `resolvedMassGrams` is their number, not the scan's.
    var portionAdjusted: Bool = false
    /// How a label serving anchored the grams: "pieces" (the grams ARE count ×
    /// grams per piece — on a weighted plate, a label row the split held
    /// fixed), "density" (serving-derived density replaced the prior), or ""
    /// (no anchor — volume × density, fusion, or the scale split; also a
    /// weighted label row the split rescaled to the scale total, and a serving
    /// scanned only after the plate was measured that never set these grams).
    /// Defaulted so stored meals migrate lightweight, like `volumeDebug`.
    var servingAnchor: String = ""
    /// The countable serving's unit ("cookies") when `servingAnchor == "pieces"`.
    var pieceUnit: String = ""
    var perPieceGrams: Double = 0
    /// `resolvedMassGrams ÷ perPieceGrams` at save time, for the History line.
    var piecesEaten: Double = 0
    /// Mass provenance, so a bad gram count in History can be traced to the
    /// estimator and prior that produced it. `volumeMethod` is the volume
    /// estimator that ran ("topside", "mesh", "hull", "heightmap") — a NEW
    /// field, never `algorithmUsed`, which is the density entry's routing tag
    /// on the single-meal path. `volumeCM3PhotoOnly` is the per-item
    /// support-base volume the no-scale paths read; `densityPriorGPerCM3` and
    /// `densitySource` are the prior the masses used and the chain tier it
    /// came from ("curated:<name>", "fao:<name>", "aquacalc", "usda",
    /// "fallback", or "serving" for a label-derived density).
    /// `servedFromVolume` says whether the served grams were volume × that
    /// prior — when false, `densityGPerCM3` (served ÷ volume) is a ratio the
    /// scale, the LLM fusion or a label serving produced, not a density.
    /// All defaulted so stored meals migrate lightweight, like `volumeDebug`.
    var volumeMethod: String = ""
    var volumeCM3PhotoOnly: Double = 0
    var densityPriorGPerCM3: Double = 0
    var densitySource: String = ""
    var servedFromVolume: Bool = true

    init(
        name: String,
        resolvedMassGrams: Double = 0,
        volumeCM3: Double = 0,
        densityGPerCM3: Double = 1.0,
        calories: Double = 0,
        protein: Double = 0,
        carbs: Double = 0,
        fat: Double = 0,
        fiber: Double = 0,
        algorithmUsed: String = "voxel",
        volumeDebug: String = "",
        nutritionSource: String = "",
        matchedDescription: String = "",
        sourceDetail: String = "",
        portionAdjusted: Bool = false,
        servingAnchor: String = "",
        pieceUnit: String = "",
        perPieceGrams: Double = 0,
        piecesEaten: Double = 0,
        volumeMethod: String = "",
        volumeCM3PhotoOnly: Double = 0,
        densityPriorGPerCM3: Double = 0,
        densitySource: String = "",
        servedFromVolume: Bool = true
    ) {
        self.id = UUID()
        self.name = name
        self.resolvedMassGrams = resolvedMassGrams
        self.volumeCM3 = volumeCM3
        self.densityGPerCM3 = densityGPerCM3
        self.calories = calories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.fiber = fiber
        self.algorithmUsed = algorithmUsed
        self.volumeDebug = volumeDebug
        self.nutritionSource = nutritionSource
        self.matchedDescription = matchedDescription
        self.sourceDetail = sourceDetail
        self.portionAdjusted = portionAdjusted
        self.servingAnchor = servingAnchor
        self.pieceUnit = pieceUnit
        self.perPieceGrams = perPieceGrams
        self.piecesEaten = piecesEaten
        self.volumeMethod = volumeMethod
        self.volumeCM3PhotoOnly = volumeCM3PhotoOnly
        self.densityPriorGPerCM3 = densityPriorGPerCM3
        self.densitySource = densitySource
        self.servedFromVolume = servedFromVolume
    }
}
