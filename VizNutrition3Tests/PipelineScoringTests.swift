import XCTest
@testable import VizNutrition3

/// Scores the REAL grams -> calories path against the 20-meal-pair validation
/// workbook (`Downloads/Dataset .xlsx`), holding the grams fixed.
///
/// This is the whole shipping conversion, not a mirror: live USDA search,
/// `selectBestFood`, `FoodMatchService` adjudication, the CoFID tier, the
/// hardcoded estimate tier, `RefuseAdjustment` (SR-28 by fdcId, then the
/// keyword table), and `NutritionPer100g.scaled(toGrams:)` on the tenths grid.
/// Only the grams come from the sheet — nothing else about the food is given
/// to the app except the name.
///
/// NETWORKED and non-deterministic, so it is skipped unless explicitly asked
/// for. Run with:
///
///     RUN_SCORING=1 xcodebuild test -project VizNutrition3.xcodeproj \
///       -scheme VizNutrition3 -only-testing:VizNutrition3Tests/PipelineScoringTests \
///       -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGN_IDENTITY=-
final class PipelineScoringTests: XCTestCase {

    struct Plate {
        let foods: [String], method: String
        let gross: [Double], pred: [Double]
        let actKcal: Double, actKcalItems: [Double]
        let actP: Double, actC: Double, actF: Double
    }

    /// Generated from the workbook; do not hand-edit.
    static let plates: [Plate] = [
        Plate(foods: ["apple", "banana"], method: "Full method+Weight", gross: [293, 147], pred: [288, 156], actKcal: 220.8, actKcalItems: [137.1, 83.7], actP: 1.71, actC: 57.9, actF: 0.76),
        Plate(foods: ["apple", "banana"], method: "Full method-weight", gross: [293, 147], pred: [214, 120], actKcal: 220.8, actKcalItems: [137.1, 83.7], actP: 1.71, actC: 57.9, actF: 0.76),
        Plate(foods: ["apple", "banana"], method: "Snap Calorie", gross: [293, 147], pred: [182, 118], actKcal: 220.8, actKcalItems: [137.1, 83.7], actP: 1.71, actC: 57.9, actF: 0.76),
        Plate(foods: ["apple", "orange"], method: "Full method+Weight", gross: [293, 50], pred: [289, 58], actKcal: 154.3, actKcalItems: [137.1, 17.2], actP: 1.03, actC: 40.71, actF: 0.49),
        Plate(foods: ["apple", "orange"], method: "Full method-weight", gross: [293, 50], pred: [248, 75], actKcal: 154.3, actKcalItems: [137.1, 17.2], actP: 1.03, actC: 40.71, actF: 0.49),
        Plate(foods: ["apple", "orange"], method: "Snap Calorie", gross: [293, 50], pred: [182, 88], actKcal: 154.3, actKcalItems: [137.1, 17.2], actP: 1.03, actC: 40.71, actF: 0.49),
        Plate(foods: ["banana", "orange"], method: "Full method+Weight", gross: [147, 50], pred: [145, 52], actKcal: 100.9, actKcalItems: [83.7, 17.2], actP: 1.37, actC: 25.78, actF: 0.35),
        Plate(foods: ["banana", "orange"], method: "Full method-weight", gross: [147, 50], pred: [171, 62], actKcal: 100.9, actKcalItems: [83.7, 17.2], actP: 1.37, actC: 25.78, actF: 0.35),
        Plate(foods: ["banana", "orange"], method: "Snap Calorie", gross: [147, 50], pred: [118, 88], actKcal: 100.9, actKcalItems: [83.7, 17.2], actP: 1.37, actC: 25.78, actF: 0.35),
        Plate(foods: ["bread", "cucumber"], method: "Full method+Weight", gross: [46, 75], pred: [47, 74], actKcal: 126.25, actKcalItems: [115, 11.25], actP: 3.94, actC: 26.87, actF: 1.23),
        Plate(foods: ["bread", "cucumber"], method: "Full method-weight", gross: [46, 75], pred: [39, 42], actKcal: 126.25, actKcalItems: [115, 11.25], actP: 3.94, actC: 26.87, actF: 1.23),
        Plate(foods: ["bread", "cucumber"], method: "Snap Calorie", gross: [46, 75], pred: [32, 100], actKcal: 126.25, actKcalItems: [115, 11.25], actP: 3.94, actC: 26.87, actF: 1.23),
        Plate(foods: ["bagel", "cucumber"], method: "Full method+Weight", gross: [91, 75], pred: [106, 60], actKcal: 253.3, actKcalItems: [242, 11.3], actP: 10.17, actC: 52.09, actF: 2.02),
        Plate(foods: ["bagel", "cucumber"], method: "Full method-weight", gross: [91, 75], pred: [117, 50], actKcal: 253.3, actKcalItems: [242, 11.3], actP: 10.17, actC: 52.09, actF: 2.02),
        Plate(foods: ["bagel", "cucumber"], method: "Snap Calorie", gross: [91, 75], pred: [95, 50], actKcal: 253.3, actKcalItems: [242, 11.3], actP: 10.17, actC: 52.09, actF: 2.02),
        Plate(foods: ["tomato", "lemon"], method: "Full method+Weight", gross: [73, 94], pred: [62, 105], actKcal: 25.9, actKcalItems: [12, 13.9], actP: 1.11, actC: 7.05, actF: 0.28),
        Plate(foods: ["tomato", "lemon"], method: "Full method-weight", gross: [73, 94], pred: [97, 94], actKcal: 25.9, actKcalItems: [12, 13.9], actP: 1.11, actC: 7.05, actF: 0.28),
        Plate(foods: ["tomato", "lemon"], method: "Snap Calorie", gross: [73, 94], pred: [123, 120], actKcal: 25.9, actKcalItems: [12, 13.9], actP: 1.11, actC: 7.05, actF: 0.28),
        Plate(foods: ["bread", "apple"], method: "Full method+Weight", gross: [46, 293], pred: [56, 287], actKcal: 252.1, actKcalItems: [115, 137.1], actP: 4.14, actC: 60.57, actF: 1.6),
        Plate(foods: ["bread", "apple"], method: "Full method-weight", gross: [46, 293], pred: [35, 253], actKcal: 252.1, actKcalItems: [115, 137.1], actP: 4.14, actC: 60.57, actF: 1.6),
        Plate(foods: ["bread", "apple"], method: "Snap Calorie", gross: [46, 293], pred: [28, 182], actKcal: 252.1, actKcalItems: [115, 137.1], actP: 4.14, actC: 60.57, actF: 1.6),
        Plate(foods: ["bread", "banana"], method: "Full method+Weight", gross: [46, 147], pred: [38, 153], actKcal: 198.7, actKcalItems: [115, 83.7], actP: 4.48, actC: 45.64, actF: 1.46),
        Plate(foods: ["bread", "banana"], method: "Full method-weight", gross: [46, 147], pred: [40, 137], actKcal: 198.7, actKcalItems: [115, 83.7], actP: 4.48, actC: 45.64, actF: 1.46),
        Plate(foods: ["bread", "banana"], method: "Snap Calorie", gross: [46, 147], pred: [56, 118], actKcal: 198.7, actKcalItems: [115, 83.7], actP: 4.48, actC: 45.64, actF: 1.46),
        Plate(foods: ["bread", "orange"], method: "Full method+Weight", gross: [46, 50], pred: [39, 56], actKcal: 132.2, actKcalItems: [115, 17.2], actP: 3.79, actC: 28.44, actF: 1.19),
        Plate(foods: ["bread", "orange"], method: "Full method-weight", gross: [46, 50], pred: [44, 63], actKcal: 132.2, actKcalItems: [115, 17.2], actP: 3.79, actC: 28.44, actF: 1.19),
        Plate(foods: ["bread", "orange"], method: "Snap Calorie", gross: [46, 50], pred: [28, 80], actKcal: 132.2, actKcalItems: [115, 17.2], actP: 3.79, actC: 28.44, actF: 1.19),
        Plate(foods: ["bagel", "apple"], method: "Full method+Weight", gross: [91, 293], pred: [104, 282], actKcal: 379.1, actKcalItems: [242, 137.1], actP: 10.37, actC: 85.79, actF: 2.38),
        Plate(foods: ["bagel", "apple"], method: "Full method-weight", gross: [91, 293], pred: [95, 243], actKcal: 379.1, actKcalItems: [242, 137.1], actP: 10.37, actC: 85.79, actF: 2.38),
        Plate(foods: ["bagel", "apple"], method: "Snap Calorie", gross: [91, 293], pred: [50, 182], actKcal: 379.1, actKcalItems: [242, 137.1], actP: 10.37, actC: 85.79, actF: 2.38),
        Plate(foods: ["bagel", "banana"], method: "Full method+Weight", gross: [91, 147], pred: [90, 146], actKcal: 325.7, actKcalItems: [242, 83.7], actP: 10.71, actC: 70.86, actF: 2.25),
        Plate(foods: ["bagel", "banana"], method: "Full method-weight", gross: [91, 147], pred: [90, 146], actKcal: 325.7, actKcalItems: [242, 83.7], actP: 10.71, actC: 70.86, actF: 2.25),
        Plate(foods: ["bagel", "banana"], method: "Snap Calorie", gross: [91, 147], pred: [95, 118], actKcal: 325.7, actKcalItems: [242, 83.7], actP: 10.71, actC: 70.86, actF: 2.25),
        Plate(foods: ["bagel", "orange"], method: "Full method+Weight", gross: [91, 50], pred: [89, 51], actKcal: 259.2, actKcalItems: [242, 17.2], actP: 10.02, actC: 53.66, actF: 1.98),
        Plate(foods: ["bagel", "orange"], method: "Full method-weight", gross: [91, 50], pred: [119, 73], actKcal: 259.2, actKcalItems: [242, 17.2], actP: 10.02, actC: 53.66, actF: 1.98),
        Plate(foods: ["bagel", "orange"], method: "Snap Calorie", gross: [91, 50], pred: [95, 80], actKcal: 259.2, actKcalItems: [242, 17.2], actP: 10.02, actC: 53.66, actF: 1.98),
        Plate(foods: ["bread", "grapefruit"], method: "Full method+Weight", gross: [46, 266], pred: [27, 283], actKcal: 170.9, actKcalItems: [115, 55.9], actP: 4.47, actC: 38.33, actF: 1.34),
        Plate(foods: ["bread", "grapefruit"], method: "Full method-weight", gross: [46, 266], pred: [52, 219], actKcal: 170.9, actKcalItems: [115, 55.9], actP: 4.47, actC: 38.33, actF: 1.34),
        Plate(foods: ["bread", "grapefruit"], method: "Snap Calorie", gross: [46, 266], pred: [28, 256], actKcal: 170.9, actKcalItems: [115, 55.9], actP: 4.47, actC: 38.33, actF: 1.34),
        Plate(foods: ["bagel", "grapefruit"], method: "Full method+Weight", gross: [91, 266], pred: [129, 226], actKcal: 297.9, actKcalItems: [242, 55.9], actP: 10.7, actC: 63.55, actF: 2.12),
        Plate(foods: ["bagel", "grapefruit"], method: "Full method-weight", gross: [91, 266], pred: [150, 231], actKcal: 297.9, actKcalItems: [242, 55.9], actP: 10.7, actC: 63.55, actF: 2.12),
        Plate(foods: ["bagel", "grapefruit"], method: "Snap Calorie", gross: [91, 266], pred: [100, 150], actKcal: 297.9, actKcalItems: [242, 55.9], actP: 10.7, actC: 63.55, actF: 2.12),
        Plate(foods: ["apple", "grapefruit"], method: "Full method+Weight", gross: [293, 266], pred: [205, 357], actKcal: 193, actKcalItems: [137.1, 55.9], actP: 1.71, actC: 50.59, actF: 0.63),
        Plate(foods: ["apple", "grapefruit"], method: "Full method-weight", gross: [293, 266], pred: [200, 356], actKcal: 193, actKcalItems: [137.1, 55.9], actP: 1.71, actC: 50.59, actF: 0.63),
        Plate(foods: ["apple", "grapefruit"], method: "Snap Calorie", gross: [293, 266], pred: [182, 256], actKcal: 193, actKcalItems: [137.1, 55.9], actP: 1.71, actC: 50.59, actF: 0.63),
        Plate(foods: ["banana", "grapefruit"], method: "Full method+Weight", gross: [147, 266], pred: [161, 251], actKcal: 139.6, actKcalItems: [83.7, 55.9], actP: 2.05, actC: 35.67, actF: 0.5),
        Plate(foods: ["banana", "grapefruit"], method: "Full method-weight", gross: [147, 266], pred: [183, 290], actKcal: 139.6, actKcalItems: [83.7, 55.9], actP: 2.05, actC: 35.67, actF: 0.5),
        Plate(foods: ["banana", "grapefruit"], method: "Snap Calorie", gross: [147, 266], pred: [118, 256], actKcal: 139.6, actKcalItems: [83.7, 55.9], actP: 2.05, actC: 35.67, actF: 0.5),
        Plate(foods: ["orange", "grapefruit"], method: "Full method+Weight", gross: [50, 266], pred: [52, 264], actKcal: 73.1, actKcalItems: [17.2, 55.9], actP: 1.37, actC: 18.47, actF: 0.23),
        Plate(foods: ["orange", "grapefruit"], method: "Full method-weight", gross: [50, 266], pred: [47, 225], actKcal: 73.1, actKcalItems: [17.2, 55.9], actP: 1.37, actC: 18.47, actF: 0.23),
        Plate(foods: ["orange", "grapefruit"], method: "Snap Calorie", gross: [50, 266], pred: [80, 230], actKcal: 73.1, actKcalItems: [17.2, 55.9], actP: 1.37, actC: 18.47, actF: 0.23),
        Plate(foods: ["cucumber", "oreo"], method: "Full method+Weight", gross: [76, 10], pred: [79, 7], actKcal: 66.4, actKcalItems: [11.4, 55], actP: 0.99, actC: 10.93, actF: 2.25),
        Plate(foods: ["cucumber", "oreo"], method: "Full method-weight", gross: [76, 10], pred: [81, 10], actKcal: 66.4, actKcalItems: [11.4, 55], actP: 0.99, actC: 10.93, actF: 2.25),
        Plate(foods: ["cucumber", "oreo"], method: "Snap Calorie", gross: [76, 10], pred: [200, 12], actKcal: 66.4, actKcalItems: [11.4, 55], actP: 0.99, actC: 10.93, actF: 2.25),
        Plate(foods: ["oreo", "grapefruit"], method: "Full method+Weight", gross: [10, 266], pred: [10, 260], actKcal: 110.9, actKcalItems: [55, 55.9], actP: 1.52, actC: 22.34, actF: 2.35),
        Plate(foods: ["oreo", "grapefruit"], method: "Full method-weight", gross: [10, 266], pred: [13, 226], actKcal: 110.9, actKcalItems: [55, 55.9], actP: 1.52, actC: 22.34, actF: 2.35),
        Plate(foods: ["oreo", "grapefruit"], method: "Snap Calorie", gross: [10, 266], pred: [11, 250], actKcal: 110.9, actKcalItems: [55, 55.9], actP: 1.52, actC: 22.34, actF: 2.35),
        Plate(foods: ["cannoli", "cucumber"], method: "Full method+Weight", gross: [100, 42], pred: [85, 57], actKcal: 506.3, actKcalItems: [500, 6.3], actP: 5.27, actC: 58.52, actF: 28.05),
        Plate(foods: ["cannoli", "cucumber"], method: "Full method-weight", gross: [100, 42], pred: [97, 45], actKcal: 506.3, actKcalItems: [500, 6.3], actP: 5.27, actC: 58.52, actF: 28.05),
        Plate(foods: ["cannoli", "cucumber"], method: "Snap Calorie", gross: [100, 42], pred: [120, 120], actKcal: 506.3, actKcalItems: [500, 6.3], actP: 5.27, actC: 58.52, actF: 28.05),
    ]

    // MARK: - stats

    static func pctl(_ v: [Double], _ q: Double) -> Double {
        let a = v.sorted(); if a.count == 1 { return a[0] }
        let pos = (q / 100.0) * Double(a.count - 1)
        let lo = Int(floor(pos)), hi = Int(ceil(pos))
        return lo == hi ? a[lo] : a[lo] + (pos - Double(lo)) * (a[hi] - a[lo])
    }
    static func line(_ label: String, _ v: [Double]) -> String {
        String(format: "  %-30s %7.1f%% (%.1f, %.1f)   mean %.1f%%",
               (label as NSString).utf8String!, pctl(v, 50) * 100, pctl(v, 10) * 100,
               pctl(v, 90) * 100, v.reduce(0, +) / Double(v.count) * 100)
    }

    // MARK: - the run

    func testScoreRealPipelineAgainstWorkbook() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_SCORING"] == "1",
                          "networked scoring run; set RUN_SCORING=1")

        // One resolution per distinct food name — exactly what the app's
        // per-process cache would do inside a single session.
        let service = NutritionService()
        var resolved: [String: NutritionPer100g] = [:]
        for name in Set(Self.plates.flatMap(\.foods)).sorted() {
            let n = (try? await service.fetchNutrition(for: name))
                ?? NutritionPer100g(foodName: name, calories: 150, protein: 8,
                                    carbohydrates: 18, fat: 5, fiber: 2, isEstimate: true)
            resolved[name] = n
            let edible = RefuseAdjustment.edibleFraction(
                name: name, fdcId: n.fdcId, matchedDescription: n.matchedDescription)
            print(String(format: "[row] %-12s -> %-52s  %6.1f kcal/100g  edible %.2f%@",
                         (name as NSString).utf8String!,
                         ((n.matchedDescription ?? (n.isEstimate ? "(flagged estimate)" : "?")) as NSString).utf8String!,
                         n.calories, edible, n.isEstimate ? "  ESTIMATE" : ""))
        }

        func macros(_ foods: [String], _ grams: [Double]) -> MealMacros {
            var total = MealMacros.zero
            for (f, g) in zip(foods, grams) {
                guard let n = resolved[f] else { continue }
                let edible = RefuseAdjustment.edibleFraction(
                    name: f, fdcId: n.fdcId, matchedDescription: n.matchedDescription)
                total = total + n.scaled(toGrams: g * edible)
            }
            return total
        }

        struct Bucket { var cal: [Double] = [], p: [Double] = [], c: [Double] = [], f: [Double] = [] }
        var byArm: [String: Bucket] = [:]
        var zeroErr = Bucket()
        var foodCal: [String: [Double]] = [:]
        var seenPlate = Set<String>()

        for pl in Self.plates {
            let key = pl.foods.joined(separator: "+") + pl.gross.map { String($0) }.joined()
            let out = macros(pl.foods, pl.pred)
            var b = byArm[pl.method] ?? Bucket()
            b.cal.append(abs(out.calories - pl.actKcal) / pl.actKcal)
            b.p.append(abs(out.protein - pl.actP) / pl.actP)
            b.c.append(abs(out.carbohydrates - pl.actC) / pl.actC)
            b.f.append(abs(out.fat - pl.actF) / pl.actF)
            byArm[pl.method] = b

            // per-food calories, n = 40 per arm (the sheet itemises these)
            for (i, f) in pl.foods.enumerated() where i < pl.actKcalItems.count {
                let one = macros([f], [pl.pred[i]])
                foodCal[pl.method, default: []].append(
                    abs(one.calories - pl.actKcalItems[i]) / pl.actKcalItems[i])
            }

            if !seenPlate.contains(key) {
                seenPlate.insert(key)
                let z = macros(pl.foods, pl.gross)
                zeroErr.cal.append(abs(z.calories - pl.actKcal) / pl.actKcal)
                zeroErr.p.append(abs(z.protein - pl.actP) / pl.actP)
                zeroErr.c.append(abs(z.carbohydrates - pl.actC) / pl.actC)
                zeroErr.f.append(abs(z.fat - pl.actF) / pl.actF)
            }
        }

        print("\n===== RUN C — real pipeline, grams from the workbook =====")
        print("PER PLATE  median (P10, P90) of absolute % error\n")
        for (label, b) in [("actual grams (n=\(zeroErr.cal.count))", zeroErr)]
            + byArm.sorted(by: { $0.key < $1.key }).map { ("\($0.key) (n=\($0.value.cal.count))", $0.value) } {
            print("\n\(label)")
            print(Self.line("Calories", b.cal)); print(Self.line("Protein", b.p))
            print(Self.line("Carbs", b.c));     print(Self.line("Fat", b.f))
        }
        print("\nPER FOOD calories, n = 40 per arm")
        for (m, v) in foodCal.sorted(by: { $0.key < $1.key }) { print(Self.line(m, v)) }
        print("===== end =====\n")
    }
}
