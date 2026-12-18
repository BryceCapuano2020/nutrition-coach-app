import SwiftUI

struct NutritionCacheView: View {
    @State private var entries: [NutritionCache] = []
    @State private var searchText = ""
    @State private var showClearAllAlert = false
    @State private var editingEntry: NutritionCache?
    @State private var errorMessage: String?

    private var filteredEntries: [NutritionCache] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return entries }
        return entries.filter { entry in
            entry.foodName.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Cached Foods Yet",
                    systemImage: "fork.knife.circle",
                    description: Text("Nutrition lookups you make will appear here.")
                )
            } else if filteredEntries.isEmpty {
                ContentUnavailableView(
                    "No Matches",
                    systemImage: "magnifyingglass",
                    description: Text("No cache entries match \"\(searchText)\".")
                )
            } else {
                ForEach(filteredEntries) { entry in
                    Button { editingEntry = entry } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.foodName).font(.body).bold().foregroundStyle(.primary)
                                Text("\(entry.quantity.formatted()) \(entry.unit)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(Int(entry.calories ?? 0)) kcal")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(entry.source)
                                    .font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(sourceBadgeColor(entry.source).opacity(0.15))
                                    .foregroundStyle(sourceBadgeColor(entry.source))
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { indexSet in
                    let entriesToDelete = indexSet.compactMap { index in
                        filteredEntries.indices.contains(index) ? filteredEntries[index] : nil
                    }
                    Task {
                        for entry in entriesToDelete {
                            if let id = entry.id {
                                do {
                                    try AppDatabase.shared.deleteNutritionCacheEntry(id: id)
                                } catch {
                                    errorMessage = "Could not delete that cache entry."
                                    return
                                }
                            }
                        }
                        let deletedIDs = Set(entriesToDelete.compactMap(\.id))
                        entries.removeAll { entry in
                            guard let id = entry.id else { return false }
                            return deletedIDs.contains(id)
                        }
                    }
                }
            }
        }
        .navigationTitle("Nutrition Cache")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search foods")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear All") { showClearAllAlert = true }
                    .foregroundStyle(.red)
            }
        }
        .alert("Clear All?", isPresented: $showClearAllAlert) {
            Button("Clear All", role: .destructive) {
                Task {
                    do {
                        try AppDatabase.shared.clearNutritionCache()
                        entries = []
                    } catch {
                        errorMessage = "Could not clear the nutrition cache."
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will delete all cached nutrition data.")
        }
        .alert("Cache Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $editingEntry) { entry in
            NutritionCacheEditView(entry: entry) {
                Task { await loadEntries() }
            }
        }
        .task { await loadEntries() }
    }

    private func loadEntries() async {
        entries = await Task.detached(priority: .userInitiated) {
            (try? AppDatabase.shared.getAllNutritionCache()) ?? []
        }.value
    }

    private func sourceBadgeColor(_ source: String) -> Color {
        switch NutritionSource(rawValue: source) {
        case .usda:             return .blue
        case .openFoodFacts:    return .green
        case .llmEstimate:      return .orange
        case .cache:            return .teal
        case .label:            return .indigo
        case .composite:        return .purple
        case .error:            return .red
        case nil:               return .secondary
        }
    }
}

private struct NutritionCacheEditView: View {
    @Environment(\.dismiss) private var dismiss
    let entry: NutritionCache
    let onSave: () -> Void

    @State private var calories: String
    @State private var protein: String
    @State private var carbs: String
    @State private var fat: String
    @State private var fiber: String
    @State private var sodium: String
    @State private var alcohol: String
    @State private var caffeine: String
    @State private var errorMessage: String?

    init(entry: NutritionCache, onSave: @escaping () -> Void) {
        self.entry = entry
        self.onSave = onSave
        _calories = State(initialValue: entry.calories.map { String($0) } ?? "")
        _protein  = State(initialValue: entry.proteinG.map { String($0) } ?? "")
        _carbs    = State(initialValue: entry.carbsG.map { String($0) } ?? "")
        _fat      = State(initialValue: entry.fatG.map { String($0) } ?? "")
        _fiber    = State(initialValue: entry.fiberG.map { String($0) } ?? "")
        _sodium   = State(initialValue: entry.sodiumMg.map { String($0) } ?? "")
        _alcohol  = State(initialValue: entry.alcoholG.map { String($0) } ?? "")
        _caffeine = State(initialValue: entry.caffeineMg.map { String($0) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Food") {
                    LabeledContent("Name", value: entry.foodName)
                    LabeledContent("Quantity", value: "\(entry.quantity.formatted()) \(entry.unit)")
                    LabeledContent("Source", value: entry.source)
                }
                Section("Macros") {
                    macroField("Calories (kcal)", text: $calories)
                    macroField("Protein (g)", text: $protein)
                    macroField("Carbs (g)", text: $carbs)
                    macroField("Fat (g)", text: $fat)
                    macroField("Fiber (g)", text: $fiber)
                    macroField("Sodium (mg)", text: $sodium)
                    macroField("Alcohol (g)", text: $alcohol)
                    macroField("Caffeine (mg)", text: $caffeine)
                }
            }
            .navigationTitle("Edit Cache Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Cache Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() {
        var updated = entry
        updated.calories  = Double(calories)
        updated.proteinG  = Double(protein)
        updated.carbsG    = Double(carbs)
        updated.fatG      = Double(fat)
        updated.fiberG    = Double(fiber)
        updated.sodiumMg  = Double(sodium)
        updated.alcoholG  = Double(alcohol)
        updated.caffeineMg = Double(caffeine)
        do {
            try AppDatabase.shared.updateNutritionCacheEntry(updated)
            onSave()
            dismiss()
        } catch {
            errorMessage = "Could not save that cache entry."
        }
    }
}
