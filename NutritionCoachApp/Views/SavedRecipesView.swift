import SwiftUI

struct SavedRecipesView: View {
    @State private var recipes: [SavedRecipe] = []
    @State private var showClearAllAlert = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if recipes.isEmpty {
                ContentUnavailableView(
                    "No Saved Recipes",
                    systemImage: "book.closed",
                    description: Text("Recipes you save in chat will show up here.")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(recipes) { recipe in
                    NavigationLink {
                        SavedRecipeDetailView(recipe: recipe)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recipe.name)
                                    .font(.body)
                                    .bold()
                                    .foregroundStyle(.primary)
                                Text(recipeSubtitle(recipe))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(recipe.createdAt, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { indexSet in
                    deleteRecipes(at: indexSet)
                }
            }
        }
        .navigationTitle("Saved Recipes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !recipes.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear All") { showClearAllAlert = true }
                        .foregroundStyle(.red)
                }
            }
        }
        .alert("Clear All?", isPresented: $showClearAllAlert) {
            Button("Clear All", role: .destructive) {
                clearAllRecipes()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will delete all saved recipes.")
        }
        .alert("Recipe Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .task { await loadRecipes() }
    }

    private func loadRecipes() async {
        recipes = await Task.detached(priority: .userInitiated) {
            AppDatabase.shared.getAllRecipes()
        }.value
    }

    private func deleteRecipes(at offsets: IndexSet) {
        for index in offsets {
            let recipe = recipes[index]
            guard AppDatabase.shared.deleteRecipe(name: recipe.name) else {
                errorMessage = "Could not delete that recipe."
                return
            }
        }
        recipes.remove(atOffsets: offsets)
    }

    private func clearAllRecipes() {
        let names = recipes.map(\.name)
        for name in names {
            guard AppDatabase.shared.deleteRecipe(name: name) else {
                errorMessage = "Could not clear saved recipes."
                return
            }
        }
        recipes = []
    }

    private func recipeSubtitle(_ recipe: SavedRecipe) -> String {
        let ingredientCount = decodedItems(from: recipe.itemsJSON).count
        let ingredientLabel = ingredientCount == 1 ? "1 ingredient" : "\(ingredientCount) ingredients"
        if let notes = recipe.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            return "\(ingredientLabel) - \(notes)"
        }
        return ingredientLabel
    }
}

private struct SavedRecipeDetailView: View {
    let recipe: SavedRecipe

    private var ingredients: [SavedRecipeIngredient] {
        decodedItems(from: recipe.itemsJSON)
    }

    var body: some View {
        List {
            Section("Recipe") {
                LabeledContent("Name", value: recipe.name)
                LabeledContent("Saved", value: recipe.createdAt.formatted(date: .abbreviated, time: .omitted))
                if let notes = recipe.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    Text(notes)
                        .foregroundStyle(.primary)
                }
            }

            Section("Ingredients") {
                if ingredients.isEmpty {
                    Text("No ingredients found for this recipe.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ingredients) { ingredient in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ingredient.name)
                                .font(.body)
                                .bold()
                            Text(ingredient.quantityLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let macroLine = ingredient.macroLine {
                                Text(macroLine)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle(recipe.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SavedRecipeIngredient: Identifiable {
    let id = UUID()
    let name: String
    let quantity: Double?
    let unit: String?
    let proteinG: Double?
    let carbsG: Double?
    let fatG: Double?
    let alcoholG: Double?
    let fiberG: Double?
    let sodiumMg: Double?
    let caffeineMg: Double?

    var quantityLine: String {
        guard let quantity else {
            guard let unit, !unit.isEmpty else { return "Quantity not specified" }
            return unit
        }
        let quantityText = quantity.formatted()
        guard let unit, !unit.isEmpty else { return quantityText }
        return "\(quantityText) \(unit)"
    }

    var macroLine: String? {
        var parts: [String] = []
        if let proteinG { parts.append("P \(proteinG.formatted())g") }
        if let carbsG { parts.append("C \(carbsG.formatted())g") }
        if let fatG { parts.append("F \(fatG.formatted())g") }
        if let alcoholG { parts.append("Alc \(alcoholG.formatted())g") }
        if let fiberG { parts.append("Fiber \(fiberG.formatted())g") }
        if let sodiumMg { parts.append("Sodium \(sodiumMg.formatted())mg") }
        if let caffeineMg { parts.append("Caffeine \(caffeineMg.formatted())mg") }
        return parts.isEmpty ? nil : parts.joined(separator: " | ")
    }
}

private func decodedItems(from itemsJSON: String) -> [SavedRecipeIngredient] {
    guard let data = itemsJSON.data(using: .utf8),
          let rawItems = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return []
    }

    return rawItems.compactMap { item in
        guard let name = item["name"] as? String, !name.isEmpty else { return nil }
        return SavedRecipeIngredient(
            name: name,
            quantity: jsonNumber(item["quantity"]),
            unit: item["unit"] as? String,
            proteinG: jsonNumber(item["protein_g"]),
            carbsG: jsonNumber(item["carbs_g"]),
            fatG: jsonNumber(item["fat_g"]),
            alcoholG: jsonNumber(item["alcohol_g"]),
            fiberG: jsonNumber(item["fiber_g"]),
            sodiumMg: jsonNumber(item["sodium_mg"]),
            caffeineMg: jsonNumber(item["caffeine_mg"])
        )
    }
}

private func jsonNumber(_ value: Any?) -> Double? {
    switch value {
    case let double as Double:
        return double
    case let int as Int:
        return Double(int)
    case let number as NSNumber:
        return number.doubleValue
    case let string as String:
        return Double(string)
    default:
        return nil
    }
}
