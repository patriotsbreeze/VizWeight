import SwiftUI
import SwiftData

@MainActor
final class HistoryViewModel: ObservableObject {
    @Published var selectedDate: Date = .now
    @Published var mealsForDate: [MealEntry] = []

    func loadMeals(from entries: [MealEntry]) {
        let calendar = Calendar.current
        mealsForDate = entries.filter {
            calendar.isDate($0.timestamp, inSameDayAs: selectedDate)
        }.sorted { $0.timestamp > $1.timestamp }
    }

    func todayTotals(from entries: [MealEntry]) -> MealMacros {
        let calendar = Calendar.current
        let todayMeals = entries.filter { calendar.isDateInToday($0.timestamp) }
        return todayMeals.reduce(MealMacros.zero) { acc, meal in
            MealMacros(
                calories: acc.calories + meal.totalCalories,
                protein: acc.protein + meal.totalProtein,
                carbohydrates: acc.carbohydrates + meal.totalCarbs,
                fat: acc.fat + meal.totalFat,
                fiber: acc.fiber + meal.totalFiber
            )
        }
    }

    func deleteMeal(_ meal: MealEntry, from context: ModelContext) {
        context.delete(meal)
        try? context.save()
    }
}
