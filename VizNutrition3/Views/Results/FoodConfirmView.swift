import SwiftUI

/// Multi-view confirm step: shows each identified food with its alternatives so
/// the user can correct a misidentification before it drives density/nutrition
/// lookups. Wrong food ID is a garbage-in error the geometry can't recover from,
/// so a one-tap correction here is the cheapest accuracy win in the pipeline.
struct FoodConfirmView: View {
    let foods: [FoodIdentification]
    let onConfirm: ([FoodIdentification]) -> Void

    /// Chosen name per food id (defaults to the identifier's best guess).
    @State private var selection: [UUID: String] = [:]
    /// Free-text override per food id, used when the user taps "Something else".
    @State private var customName: [UUID: String] = [:]
    @State private var editingCustomFor: UUID? = nil
    @FocusState private var customFocused: Bool
    /// Items the user marked as "nothing here" — the scanner hallucinated food
    /// where there is none (napkin, shadow, empty plate). Excluded on confirm.
    @State private var removed: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Confirm each item")
                    .font(.title3.bold())
                    .foregroundColor(.vizText)
                Text("Tap to correct anything the scanner got wrong. Accurate names mean accurate calories.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                ForEach(foods) { food in
                    foodCard(food)
                }

                Button(action: confirm) {
                    Text(removed.count == foods.count ? "Nothing to Log" : "Looks Good")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(16)
                }
                .padding(.top, 4)
            }
            .padding(20)
        }
        .background(Color.vizBackground.ignoresSafeArea())
    }

    /// Best guess first, then alternatives, de-duplicated (case-insensitive).
    private func options(for food: FoodIdentification) -> [String] {
        var seen = Set<String>()
        return ([food.name] + food.alternatives).filter { seen.insert($0.lowercased()).inserted }
    }

    private func customRowLabel(for food: FoodIdentification) -> String {
        let typed = (customName[food.id] ?? "").trimmingCharacters(in: .whitespaces)
        if editingCustomFor == food.id && !typed.isEmpty { return typed }
        return "Something else…"
    }

    @ViewBuilder
    private func foodCard(_ food: FoodIdentification) -> some View {
        let chosen = selection[food.id] ?? food.name
        let isCustom = editingCustomFor == food.id

        VStack(alignment: .leading, spacing: 10) {
            ForEach(options(for: food), id: \.self) { option in
                choiceRow(
                    label: option,
                    selected: !isCustom && !removed.contains(food.id) && chosen.caseInsensitiveCompare(option) == .orderedSame,
                    action: {
                        selection[food.id] = option
                        editingCustomFor = nil
                        customFocused = false
                        removed.remove(food.id)
                    }
                )
            }

            // Free-text escape hatch.
            choiceRow(
                label: customRowLabel(for: food),
                selected: isCustom,
                action: {
                    editingCustomFor = food.id
                    customFocused = true
                    removed.remove(food.id)
                }
            )

            if isCustom {
                TextField("Type the food name", text: Binding(
                    get: { customName[food.id] ?? "" },
                    set: { customName[food.id] = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($customFocused)
            }

            // Hallucination escape hatch: nothing is actually there.
            choiceRow(
                label: "Nothing here — not a food",
                selected: removed.contains(food.id),
                action: {
                    removed.insert(food.id)
                    editingCustomFor = nil
                    customFocused = false
                }
            )
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
        .opacity(removed.contains(food.id) ? 0.55 : 1)
    }

    private func choiceRow(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(selected ? .vizGreen : .secondary)
                Text(label.capitalized)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundColor(.vizText)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
        }
    }

    private func confirm() {
        let corrected = foods.filter { !removed.contains($0.id) }.map { food -> FoodIdentification in
            let resolved: String
            if editingCustomFor == food.id {
                let custom = (customName[food.id] ?? "").trimmingCharacters(in: .whitespaces)
                resolved = custom.isEmpty ? (selection[food.id] ?? food.name) : custom
            } else {
                resolved = selection[food.id] ?? food.name
            }
            return resolved.caseInsensitiveCompare(food.name) == .orderedSame
                ? food
                : food.renamed(to: resolved)
        }
        onConfirm(corrected)
    }
}
