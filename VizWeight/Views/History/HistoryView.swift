import SwiftUI
import SwiftData

struct HistoryView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var allMeals: [MealEntry]
    @StateObject private var viewModel = HistoryViewModel()
    @State private var selectedMeal: MealEntry? = nil

    var body: some View {
        NavigationView {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    DatePickerBar(selectedDate: $viewModel.selectedDate)

                    if mealsForDate.isEmpty {
                        emptyState
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(mealsForDate) { meal in
                                    HistoryMealCard(meal: meal)
                                        .onTapGesture { selectedMeal = meal }
                                }
                            }
                            .padding(20)
                        }
                    }
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.light, for: .navigationBar)
            .sheet(item: $selectedMeal) { meal in
                MealDetailView(meal: meal)
                    .preferredColorScheme(.light)
            }
            .onChange(of: viewModel.selectedDate) { _, _ in
                viewModel.loadMeals(from: allMeals)
            }
            .onChange(of: allMeals.count) { _, _ in
                viewModel.loadMeals(from: allMeals)
            }
            .onAppear {
                viewModel.loadMeals(from: allMeals)
            }
            #if DEBUG
            .onAppear {
                // Screenshot fixture: open on the newest history meal's day.
                if let day = ScreenshotFixture.active?.historyDay { viewModel.selectedDate = day }
            }
            #endif
        }
    }

    private var mealsForDate: [MealEntry] {
        let calendar = Calendar.current
        return allMeals.filter { calendar.isDate($0.timestamp, inSameDayAs: viewModel.selectedDate) }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 52))
                .foregroundColor(.secondary.opacity(0.4))
            Text("No meals on this day")
                .font(.headline)
                .foregroundColor(.secondary)
            Text("Scan a meal to start tracking")
                .font(.subheadline)
                .foregroundColor(.secondary.opacity(0.7))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct DatePickerBar: View {
    @Binding var selectedDate: Date

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(-7..<1) { offset in
                    let date = Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now
                    DateChip(date: date, isSelected: Calendar.current.isDate(date, inSameDayAs: selectedDate))
                        .onTapGesture { selectedDate = date }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Color.vizCard)
    }
}

struct DateChip: View {
    let date: Date
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(dayOfWeek)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(isSelected ? .white : .secondary)
            Text(dayNumber)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundColor(isSelected ? .white : .vizText)
        }
        .frame(width: 44, height: 56)
        .background(isSelected ? Color.vizGreen : Color.vizBackground)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.clear : Color.vizBorder, lineWidth: 1)
        )
    }

    private var dayOfWeek: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter.string(from: date).uppercased()
    }

    private var dayNumber: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d"
        return formatter.string(from: date)
    }
}

struct HistoryMealCard: View {
    let meal: MealEntry

    var body: some View {
        HStack(spacing: 14) {
            if let data = meal.photoData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .cornerRadius(12)
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.vizBackground)
                    .frame(width: 64, height: 64)
                    .overlay(
                        Image(systemName: "fork.knife")
                            .font(.title2)
                            .foregroundColor(.secondary)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(meal.timestamp.formatted(.dateTime.hour().minute()))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(meal.components.map { $0.name.capitalized }.joined(separator: ", "))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.vizText)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    MacroBadge(label: "\(meal.totalProtein.tenthText)g P", color: .vizGreen)
                    MacroBadge(label: "\(meal.totalCarbs.tenthText)g C", color: .vizAmber)
                    MacroBadge(label: "\(meal.totalFat.tenthText)g F", color: Color(red: 0.3, green: 0.7, blue: 1.0))
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(meal.totalCalories.wholeKcalText)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizAmber)
                Text("kcal")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
    }
}

struct MacroBadge: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .cornerRadius(6)
    }
}
