import Foundation

struct USDASearchResponse: Decodable {
    let foods: [USDAFood]
}

struct USDAFood: Decodable {
    let fdcId: Int
    let description: String
    let foodNutrients: [USDANutrient]
}

struct USDANutrient: Decodable {
    let nutrientId: Int?
    let nutrientName: String?
    let nutrientNumber: String?
    let value: Double?
    let unitName: String?
}

final class NutritionService {
    private let session = URLSession.shared
    private var cache: [String: NutritionPer100g] = [:]

    func fetchNutrition(for foodName: String) async throws -> NutritionPer100g {
        if let cached = cache[foodName.lowercased()] {
            return cached
        }

        let encoded = foodName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? foodName
        let urlString = "\(APIConfig.usdaBaseURL)/foods/search?query=\(encoded)&api_key=\(APIConfig.usdaAPIKey)&dataType=Survey%20(FNDDS)&pageSize=5"

        guard let url = URL(string: urlString) else {
            throw NutritionError.invalidURL
        }

        let (data, response) = try await session.data(from: url)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NutritionError.apiError(statusCode: code)
        }

        guard let decoded = try? JSONDecoder().decode(USDASearchResponse.self, from: data),
              !decoded.foods.isEmpty else {
            return fallbackNutrition(for: foodName)
        }

        let nutrition = extractNutrition(from: decoded.foods[0], name: foodName)
        cache[foodName.lowercased()] = nutrition
        return nutrition
    }

    private func extractNutrition(from food: USDAFood, name: String) -> NutritionPer100g {
        var calories = 0.0
        var protein = 0.0
        var carbs = 0.0
        var fat = 0.0
        var fiber = 0.0

        for nutrient in food.foodNutrients {
            let val = nutrient.value ?? 0.0
            let numStr = nutrient.nutrientNumber ?? ""
            let nameStr = nutrient.nutrientName?.lowercased() ?? ""

            if numStr == "208" || nameStr.contains("energy") {
                calories = val
            } else if numStr == "203" || nameStr.contains("protein") {
                protein = val
            } else if numStr == "205" || nameStr.contains("carbohydrate") {
                carbs = val
            } else if numStr == "204" || nameStr.contains("total lipid") || nameStr.contains("fat") {
                fat = val
            } else if numStr == "291" || nameStr.contains("fiber") {
                fiber = val
            }
        }

        if calories == 0 {
            calories = protein * 4 + carbs * 4 + fat * 9
        }

        return NutritionPer100g(
            foodName: name,
            calories: calories,
            protein: protein,
            carbohydrates: carbs,
            fat: fat,
            fiber: fiber,
            fdcId: food.fdcId
        )
    }

    private func fallbackNutrition(for foodName: String) -> NutritionPer100g {
        let lower = foodName.lowercased()

        if lower.contains("chicken") || lower.contains("turkey") {
            return NutritionPer100g(foodName: foodName, calories: 165, protein: 31, carbohydrates: 0, fat: 3.6, fiber: 0)
        }
        if lower.contains("salmon") || lower.contains("fish") {
            return NutritionPer100g(foodName: foodName, calories: 208, protein: 20, carbohydrates: 0, fat: 13, fiber: 0)
        }
        if lower.contains("beef") || lower.contains("steak") {
            return NutritionPer100g(foodName: foodName, calories: 250, protein: 26, carbohydrates: 0, fat: 15, fiber: 0)
        }
        if lower.contains("rice") {
            return NutritionPer100g(foodName: foodName, calories: 130, protein: 2.7, carbohydrates: 28, fat: 0.3, fiber: 0.4)
        }
        if lower.contains("pasta") || lower.contains("noodle") {
            return NutritionPer100g(foodName: foodName, calories: 158, protein: 5.8, carbohydrates: 31, fat: 0.9, fiber: 1.8)
        }
        if lower.contains("salad") || lower.contains("lettuce") || lower.contains("green") {
            return NutritionPer100g(foodName: foodName, calories: 20, protein: 1.5, carbohydrates: 3, fat: 0.3, fiber: 2)
        }
        if lower.contains("potato") {
            return NutritionPer100g(foodName: foodName, calories: 93, protein: 2, carbohydrates: 21, fat: 0.1, fiber: 2.1)
        }
        if lower.contains("bread") {
            return NutritionPer100g(foodName: foodName, calories: 265, protein: 9, carbohydrates: 49, fat: 3.2, fiber: 2.7)
        }
        if lower.contains("egg") {
            return NutritionPer100g(foodName: foodName, calories: 155, protein: 13, carbohydrates: 1.1, fat: 11, fiber: 0)
        }
        return NutritionPer100g(foodName: foodName, calories: 150, protein: 8, carbohydrates: 18, fat: 5, fiber: 2)
    }
}

enum NutritionError: Error, LocalizedError {
    case invalidURL
    case apiError(statusCode: Int)
    case noData

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid USDA API URL"
        case .apiError(let code): return "USDA API error \(code)"
        case .noData: return "No nutrition data found"
        }
    }
}
