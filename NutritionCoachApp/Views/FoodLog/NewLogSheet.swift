import SwiftUI

struct IngredientEntry: Identifiable {
    let id: UUID
    var name: String
    var quantityStr: String
    var proteinStr: String
    var carbsStr: String
    var fatStr: String
    var alcoholStr: String
    var caffeineStr: String

    init(name: String = "", quantityStr: String = "", proteinStr: String = "", carbsStr: String = "", fatStr: String = "", alcoholStr: String = "", caffeineStr: String = "") {
        id = UUID()
        self.name = name
        self.quantityStr = quantityStr
        self.proteinStr = proteinStr
        self.carbsStr = carbsStr
        self.fatStr = fatStr
        self.alcoholStr = alcoholStr
        self.caffeineStr = caffeineStr
    }

    var protein: Double { Double(proteinStr) ?? 0 }
    var carbs: Double { Double(carbsStr) ?? 0 }
    var fat: Double { Double(fatStr) ?? 0 }
    var alcohol: Double { Double(alcoholStr) ?? 0 }
    var caffeine: Double { Double(caffeineStr) ?? 0 }
    var calories: Double { NutritionConstants.computeCalories(proteinG: protein, carbsG: carbs, fatG: fat, alcoholG: alcohol) }
}

struct NewLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var quantityStr: String
    @State private var proteinStr: String
    @State private var carbsStr: String
    @State private var fatStr: String
    @State private var alcoholStr: String
    @State private var caffeineStr: String
    @State private var fiberStr: String
    @State private var sodiumStr: String
    @State private var mealTime: String
    @State private var selectedDate = Date()
    @State private var ingredients: [IngredientEntry]
    @State private var isFavorite: Bool
    @State private var showIngredientPicker = false
    @State private var recipeAlertTitle = "Recipe"
    @State private var recipeAlertMessage: String?
    private let isPrefilled: Bool
    private let origQuantityNum: Double
    private let origProtein: Double
    private let origCarbs: Double
    private let origFat: Double
    private let origAlcohol: Double
    private let origCaffeine: Double
    private let origFiber: Double
    private let origSodium: Double
    var editing: FoodLog?
    var onIngredient: ((IngredientEntry) -> Void)?
    var onDelete: (() -> Void)?
    var onToggleFavorite: (() -> Void)?
    var onSaveRecipe: (() -> (title: String, message: String)?)?
    var onSave: () -> Void

    private let mealOptions = MealTime.ordered.map(\.rawValue)

    init(
        prefill: FoodLog? = nil,
        editing: FoodLog? = nil,
        isFavoriteOverride: Bool? = nil,
        onIngredient: ((IngredientEntry) -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onToggleFavorite: (() -> Void)? = nil,
        onSaveRecipe: (() -> (title: String, message: String)?)? = nil,
        onSave: @escaping () -> Void
    ) {
        let source = editing ?? prefill
        _name = State(initialValue: source?.foodName ?? "")
        _quantityStr = State(initialValue: source?.quantityStr ?? "")
        _proteinStr = State(initialValue: source?.proteinG.map { String(format: "%.1f", $0) } ?? "")
        _carbsStr = State(initialValue: source?.carbsG.map { String(format: "%.1f", $0) } ?? "")
        _fatStr = State(initialValue: source?.fatG.map { String(format: "%.1f", $0) } ?? "")
        _alcoholStr = State(initialValue: source?.alcoholG.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } ?? "")
        _caffeineStr = State(initialValue: source?.caffeineMg.flatMap { $0 > 0 ? String(format: "%.0f", $0) : nil } ?? "")
        _fiberStr = State(initialValue: source?.fiberG.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } ?? "")
        _sodiumStr = State(initialValue: source?.sodiumMg.flatMap { $0 > 0 ? String(format: "%.0f", $0) : nil } ?? "")
        _mealTime = State(initialValue: source?.mealTime ?? "snacks")
        _selectedDate = State(initialValue: editing.flatMap { DateHelpers.ymd.date(from: $0.date) } ?? Date())
        _isFavorite = State(initialValue: isFavoriteOverride ?? source?.isFavorite ?? false)
        origQuantityNum = parseLeadingNumber(source?.quantityStr ?? "")
        origProtein = source?.proteinG ?? 0
        origCarbs = source?.carbsG ?? 0
        origFat = source?.fatG ?? 0
        origAlcohol = source?.alcoholG ?? 0
        origCaffeine = source?.caffeineMg ?? 0
        origFiber = source?.fiberG ?? 0
        origSodium = source?.sodiumMg ?? 0
        isPrefilled = source != nil
        self.editing = editing
        self.onIngredient = onIngredient
        self.onDelete = onDelete
        self.onToggleFavorite = onToggleFavorite
        self.onSaveRecipe = onSaveRecipe
        // Load children for composite items (both editing and prefill)
        if let source = source, source.source == "composite", let parentId = source.id {
            let children = (try? AppDatabase.shared.getChildren(parentId: parentId)) ?? []
            _ingredients = State(initialValue: children.map {
                IngredientEntry(
                    name: $0.foodName,
                    quantityStr: $0.quantityStr ?? "",
                    proteinStr: $0.proteinG.map { String(format: "%.1f", $0) } ?? "",
                    carbsStr: $0.carbsG.map { String(format: "%.1f", $0) } ?? "",
                    fatStr: $0.fatG.map { String(format: "%.1f", $0) } ?? "",
                    alcoholStr: $0.alcoholG.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } ?? "",
                    caffeineStr: $0.caffeineMg.flatMap { $0 > 0 ? String(format: "%.0f", $0) : nil } ?? ""
                )
            })
        } else {
            _ingredients = State(initialValue: [])
        }
        self.onSave = onSave
    }

    private var isEditMode: Bool { editing != nil }
    private var isIngredientMode: Bool { onIngredient != nil }
    private var canSaveRecipe: Bool {
        guard let editLog = editing else { return false }
        return editLog.parentId == nil && editLog.source == NutritionSource.composite.rawValue && onSaveRecipe != nil
    }

    private var computedCalories: Double {
        let p = Double(proteinStr) ?? 0
        let c = Double(carbsStr) ?? 0
        let f = Double(fatStr) ?? 0
        let a = Double(alcoholStr) ?? 0
        return NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a)
    }

    private var hasIngredients: Bool { !ingredients.isEmpty }
    private var totalProtein: Double { ingredients.reduce(0) { $0 + $1.protein } }
    private var totalCarbs: Double { ingredients.reduce(0) { $0 + $1.carbs } }
    private var totalFat: Double { ingredients.reduce(0) { $0 + $1.fat } }
    private var totalAlcohol: Double { ingredients.reduce(0) { $0 + $1.alcohol } }
    private var totalCaffeine: Double { ingredients.reduce(0) { $0 + $1.caffeine } }
    private var totalCalories: Double { NutritionConstants.computeCalories(proteinG: totalProtein, carbsG: totalCarbs, fatG: totalFat, alcoholG: totalAlcohol) }

    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("Food") {
                    TextField("Name", text: $name)
                    if !hasIngredients {
                        TextField("Quantity (e.g. 1 cup, 200 g)", text: $quantityStr)
                            .onChange(of: quantityStr) { _, newVal in
                                guard origQuantityNum > 0 else { return }
                                let newNum = parseLeadingNumber(newVal)
                                guard newNum > 0 else { return }
                                let scale = newNum / origQuantityNum
                                proteinStr = String(format: "%.1f", origProtein * scale)
                                carbsStr = String(format: "%.1f", origCarbs * scale)
                                fatStr = String(format: "%.1f", origFat * scale)
                                alcoholStr = origAlcohol * scale > 0.05 ? String(format: "%.1f", origAlcohol * scale) : ""
                                caffeineStr = origCaffeine * scale > 0.5 ? String(format: "%.0f", origCaffeine * scale) : ""
                                fiberStr = origFiber * scale > 0.05 ? String(format: "%.1f", origFiber * scale) : ""
                                sodiumStr = origSodium * scale > 0.5 ? String(format: "%.0f", origSodium * scale) : ""
                            }
                    }
                }
                Section("Macros") {
                    if hasIngredients {
                        LabeledContent("Protein (g)") { Text(String(format: "%.1f", totalProtein)).foregroundColor(.secondary) }
                        LabeledContent("Carbs (g)") { Text(String(format: "%.1f", totalCarbs)).foregroundColor(.secondary) }
                        LabeledContent("Fat (g)") { Text(String(format: "%.1f", totalFat)).foregroundColor(.secondary) }
                        LabeledContent("Alcohol (g)") { Text(String(format: "%.1f", totalAlcohol)).foregroundColor(.secondary) }
                        LabeledContent("Caffeine (mg)") { Text(String(format: "%.0f", totalCaffeine)).foregroundColor(.secondary) }
                        LabeledContent("Fiber (g)") { Text("—").foregroundColor(.secondary) }
                        LabeledContent("Sodium (mg)") { Text("—").foregroundColor(.secondary) }
                        LabeledContent("Calories") { Text("\(Int(totalCalories)) kcal").foregroundColor(.secondary) }
                    } else {
                        LabeledContent("Protein (g)") {
                            TextField("0", text: $proteinStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Carbs (g)") {
                            TextField("0", text: $carbsStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Fat (g)") {
                            TextField("0", text: $fatStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Alcohol (g)") {
                            TextField("0", text: $alcoholStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Caffeine (mg)") {
                            TextField("0", text: $caffeineStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Fiber (g)") {
                            TextField("0", text: $fiberStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Sodium (mg)") {
                            TextField("0", text: $sodiumStr).keyboardType(.decimalPad)
                        }
                        LabeledContent("Calories") {
                            Text("\(Int(computedCalories)) kcal").foregroundColor(.secondary)
                        }
                    }
                }
                Section("Ingredients") {
                    ForEach($ingredients) { $ing in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                TextField("Name", text: $ing.name)
                                Button {
                                    ingredients.removeAll { $0.id == ing.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill").foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            TextField("Quantity (e.g. 4 oz)", text: $ing.quantityStr)
                                .font(.caption).foregroundColor(.secondary)
                            HStack(spacing: 12) {
                                LabeledContent("P") { TextField("0", text: $ing.proteinStr).keyboardType(.decimalPad) }
                                LabeledContent("C") { TextField("0", text: $ing.carbsStr).keyboardType(.decimalPad) }
                                LabeledContent("F") { TextField("0", text: $ing.fatStr).keyboardType(.decimalPad) }
                                LabeledContent("A") { TextField("0", text: $ing.alcoholStr).keyboardType(.decimalPad) }
                                LabeledContent("Caff") { TextField("0", text: $ing.caffeineStr).keyboardType(.decimalPad) }
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }
                    Button("Add Ingredient") {
                        showIngredientPicker = true
                    }
                }
                if !isIngredientMode {
                    Section("When") {
                        DatePicker("Date", selection: $selectedDate, displayedComponents: .date)
                        Picker("Meal", selection: $mealTime) {
                            ForEach(mealOptions, id: \.self) { Text($0.capitalized).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                if isEditMode && !isIngredientMode {
                    Section("Entry Actions") {
                        if let onToggleFavorite {
                            Button {
                                onToggleFavorite()
                                isFavorite.toggle()
                            } label: {
                                Label(isFavorite ? "Unfavorite" : "Favorite",
                                      systemImage: isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                        if let onSaveRecipe, canSaveRecipe {
                            Button {
                                guard let result = onSaveRecipe() else { return }
                                recipeAlertTitle = result.title
                                recipeAlertMessage = result.message
                            } label: {
                                Label("Save as Recipe", systemImage: "book.closed")
                            }
                            .tint(.blue)
                        }
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete()
                                dismiss()
                            } label: {
                                Label("Delete Entry", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle(isEditMode ? "Edit Entry" : isIngredientMode ? "Add Ingredient" : "New Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isIngredientMode ? "Add" : "Save") {
                        if let callback = onIngredient {
                            // Ingredient mode: return IngredientEntry without saving to DB
                            let p = hasIngredients ? totalProtein : Double(proteinStr) ?? 0
                            let c = hasIngredients ? totalCarbs : Double(carbsStr) ?? 0
                            let f = hasIngredients ? totalFat : Double(fatStr) ?? 0
                            let a = hasIngredients ? totalAlcohol : Double(alcoholStr) ?? 0
                            let caff = hasIngredients ? totalCaffeine : Double(caffeineStr) ?? 0
                            let entry = IngredientEntry(
                                name: name.trimmingCharacters(in: .whitespaces),
                                quantityStr: hasIngredients ? "\(ingredients.count) items" : quantityStr.trimmingCharacters(in: .whitespaces),
                                proteinStr: String(format: "%.1f", p),
                                carbsStr: String(format: "%.1f", c),
                                fatStr: String(format: "%.1f", f),
                                alcoholStr: a > 0 ? String(format: "%.1f", a) : "",
                                caffeineStr: caff > 0 ? String(format: "%.0f", caff) : ""
                            )
                            callback(entry)
                            dismiss()
                        } else if let editLog = editing, let editId = editLog.id {
                            // Edit mode: update existing record
                            if hasIngredients {
                                // Delete old children, re-create from current list
                                let oldChildren = (try? AppDatabase.shared.getChildren(parentId: editId)) ?? []
                                try? AppDatabase.shared.deleteLogs(ids: oldChildren.compactMap { $0.id })
                                let newDateStr = DateHelpers.ymd.string(from: selectedDate)
                                var updated = editLog
                                updated.foodName = name.trimmingCharacters(in: .whitespaces)
                                updated.quantityStr = "\(ingredients.count) items"
                                updated.source = "composite"
                                updated.proteinG = totalProtein
                                updated.carbsG = totalCarbs
                                updated.fatG = totalFat
                                updated.calories = totalCalories
                                updated.mealTime = mealTime
                                updated.date = newDateStr
                                try? AppDatabase.shared.updateLog(updated)
                                for ing in ingredients {
                                    let ingN: NutritionDict = [
                                        "calories": ing.calories,
                                        "protein_g": ing.protein, "carbs_g": ing.carbs, "fat_g": ing.fat,
                                        "alcohol_g": ing.alcohol, "fiber_g": 0, "sodium_mg": 0, "caffeine_mg": ing.caffeine,
                                    ]
                                    try? AppDatabase.shared.saveLog(
                                        foodName: ing.name.trimmingCharacters(in: .whitespaces),
                                        quantityStr: ing.quantityStr.trimmingCharacters(in: .whitespaces),
                                        rawText: "[manual]", mealTime: mealTime,
                                        nutrition: ingN, source: "manual", date: newDateStr, parentId: editId
                                    )
                                }
                            } else {
                                // Remove any old children if converting composite → standalone
                                let oldChildren = (try? AppDatabase.shared.getChildren(parentId: editId)) ?? []
                                if !oldChildren.isEmpty {
                                    try? AppDatabase.shared.deleteLogs(ids: oldChildren.compactMap { $0.id })
                                }
                                var updated = editLog
                                updated.foodName = name.trimmingCharacters(in: .whitespaces)
                                updated.quantityStr = quantityStr.trimmingCharacters(in: .whitespaces)
                                updated.source = "manual"
                                updated.proteinG = Double(proteinStr) ?? 0
                                updated.carbsG = Double(carbsStr) ?? 0
                                updated.fatG = Double(fatStr) ?? 0
                                updated.alcoholG = (Double(alcoholStr) ?? 0) > 0 ? Double(alcoholStr) : nil
                                updated.caffeineMg = (Double(caffeineStr) ?? 0) > 0 ? Double(caffeineStr) : nil
                                updated.fiberG = (Double(fiberStr) ?? 0) > 0 ? Double(fiberStr) : nil
                                updated.sodiumMg = (Double(sodiumStr) ?? 0) > 0 ? Double(sodiumStr) : nil
                                updated.calories = computedCalories
                                updated.mealTime = mealTime
                                updated.date = DateHelpers.ymd.string(from: selectedDate)
                                try? AppDatabase.shared.updateLog(updated)
                            }
                            onSave()
                            dismiss()
                        } else {
                            // Create new: save to DB
                            let dateStr = DateHelpers.ymd.string(from: selectedDate)
                            if hasIngredients {
                                let totalN: NutritionDict = [
                                    "calories": totalCalories,
                                    "protein_g": totalProtein, "carbs_g": totalCarbs, "fat_g": totalFat,
                                    "alcohol_g": totalAlcohol, "fiber_g": 0, "sodium_mg": 0, "caffeine_mg": totalCaffeine,
                                ]
                                if let parent = try? AppDatabase.shared.saveLog(
                                    foodName: name.trimmingCharacters(in: .whitespaces),
                                    quantityStr: "\(ingredients.count) items",
                                    rawText: "[manual]", mealTime: mealTime,
                                    nutrition: totalN, source: "composite", date: dateStr
                                ), let parentId = parent.id {
                                    for ing in ingredients {
                                        let ingN: NutritionDict = [
                                            "calories": ing.calories,
                                            "protein_g": ing.protein, "carbs_g": ing.carbs, "fat_g": ing.fat,
                                            "alcohol_g": ing.alcohol, "fiber_g": 0, "sodium_mg": 0, "caffeine_mg": ing.caffeine,
                                        ]
                                        try? AppDatabase.shared.saveLog(
                                            foodName: ing.name.trimmingCharacters(in: .whitespaces),
                                            quantityStr: ing.quantityStr.trimmingCharacters(in: .whitespaces),
                                            rawText: "[manual]", mealTime: mealTime,
                                            nutrition: ingN, source: "manual", date: dateStr, parentId: parentId
                                        )
                                    }
                                }
                            } else {
                                let nutrition: NutritionDict = [
                                    "calories": computedCalories,
                                    "protein_g": Double(proteinStr) ?? 0,
                                    "carbs_g": Double(carbsStr) ?? 0,
                                    "fat_g": Double(fatStr) ?? 0,
                                    "alcohol_g": Double(alcoholStr) ?? 0,
                                    "fiber_g": Double(fiberStr) ?? 0,
                                    "sodium_mg": Double(sodiumStr) ?? 0,
                                    "caffeine_mg": Double(caffeineStr) ?? 0,
                                ]
                                try? AppDatabase.shared.saveLog(
                                    foodName: name.trimmingCharacters(in: .whitespaces),
                                    quantityStr: quantityStr.trimmingCharacters(in: .whitespaces),
                                    rawText: "[manual]", mealTime: mealTime,
                                    nutrition: nutrition, source: "manual", date: dateStr
                                )
                            }
                            onSave()
                            dismiss()
                        }
                    }
                    .bold()
                    .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showIngredientPicker) {
                IngredientPickerSheet { entry in
                    ingredients.append(entry)
                }
            }
            .alert(recipeAlertTitle, isPresented: Binding(
                get: { recipeAlertMessage != nil },
                set: { if !$0 { recipeAlertMessage = nil } }
            )) {
                Button("OK", role: .cancel) { recipeAlertMessage = nil }
            } message: {
                Text(recipeAlertMessage ?? "")
            }
        }
        .onAppear {
            guard !isPrefilled else { return }
            let h = Calendar.current.component(.hour, from: Date())
            mealTime = FoodLogger.mealTimeForHour(h)
        }
    }
}

// MARK: - Helpers

func parseLeadingNumber(_ s: String) -> Double {
    var numStr = ""
    for ch in s.trimmingCharacters(in: .whitespaces) {
        if ch.isNumber || ch == "." { numStr.append(ch) } else { break }
    }
    return Double(numStr) ?? 0
}
