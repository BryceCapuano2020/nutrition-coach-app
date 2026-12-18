import Foundation

enum FoodLogger {
    struct MacroSegment: Equatable {
        enum Kind: String, CaseIterable {
            case protein = "P"
            case carbs = "C"
            case fat = "F"
            case alcohol = "A"
        }

        let kind: Kind
        let grams: Int
        let energyFraction: Double
    }

    struct MealVisualSummary: Equatable {
        let totalCalories: Int
        let proteinG: Int
        let carbsG: Int
        let fatG: Int
        let alcoholG: Int
        let dayShare: Double
        let daySharePercent: Int
        let macroSegments: [MacroSegment]
    }

    // MARK: - Meal Time

    /// Infers meal time from the current hour.
    static func mealTimeForHour(_ hour: Int) -> String {
        if hour < 10 { return MealTime.breakfast.rawValue }
        else if hour < 14 { return MealTime.lunch.rawValue }
        else if hour < 17 { return MealTime.snacks.rawValue }
        else { return MealTime.dinner.rawValue }
    }

    /// Infers the best unfilled meal slot given today's logs and current hour.
    static func inferMealTime(db: AppDatabase) -> String {
        let h = Calendar.current.component(.hour, from: Date())
        let timeBased = mealTimeForHour(h)

        let filledMeals = Set((try? db.getToday())?.compactMap { $0.mealTime } ?? [])
        guard filledMeals.contains(timeBased) else { return timeBased }
        let order = MealTime.ordered.map(\.rawValue)
        let currentIdx = order.firstIndex(of: timeBased) ?? 3
        for i in stride(from: currentIdx - 1, through: 0, by: -1) {
            if !filledMeals.contains(order[i]) { return order[i] }
        }
        return timeBased
    }

    static func mealVisualSummary(
        items: [FoodLog],
        dayCalories: Double
    ) -> MealVisualSummary {
        let calories = items.reduce(0.0) { $0 + ($1.calories ?? 0) }
        let protein = items.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
        let carbs = items.reduce(0.0) { $0 + ($1.carbsG ?? 0) }
        let fat = items.reduce(0.0) { $0 + ($1.fatG ?? 0) }
        let alcohol = items.reduce(0.0) { $0 + ($1.alcoholG ?? 0) }

        let proteinCalories = protein * 4
        let carbCalories = carbs * 4
        let fatCalories = fat * 9
        let alcoholCalories = alcohol * 7
        let totalMacroCalories = NutritionConstants.computeCalories(
            proteinG: protein,
            carbsG: carbs,
            fatG: fat,
            alcoholG: alcohol
        )

        let dayShare = dayCalories > 0 ? min(max(calories / dayCalories, 0), 1) : 0
        let segments: [MacroSegment] = [
            MacroSegment(
                kind: .protein,
                grams: Int(protein.rounded()),
                energyFraction: totalMacroCalories > 0 ? proteinCalories / totalMacroCalories : 0
            ),
            MacroSegment(
                kind: .carbs,
                grams: Int(carbs.rounded()),
                energyFraction: totalMacroCalories > 0 ? carbCalories / totalMacroCalories : 0
            ),
            MacroSegment(
                kind: .fat,
                grams: Int(fat.rounded()),
                energyFraction: totalMacroCalories > 0 ? fatCalories / totalMacroCalories : 0
            ),
            MacroSegment(
                kind: .alcohol,
                grams: Int(alcohol.rounded()),
                energyFraction: totalMacroCalories > 0 ? alcoholCalories / totalMacroCalories : 0
            ),
        ]
        .filter { $0.kind != .alcohol || alcohol > 0 }

        return MealVisualSummary(
            totalCalories: Int(calories.rounded()),
            proteinG: Int(protein.rounded()),
            carbsG: Int(carbs.rounded()),
            fatG: Int(fat.rounded()),
            alcoholG: Int(alcohol.rounded()),
            dayShare: dayShare,
            daySharePercent: Int((dayShare * 100).rounded()),
            macroSegments: segments
        )
    }

    // MARK: - Formatting

    /// Formats today's macros totals into a summary string.
    static func fmtTotals(_ logs: [FoodLog]) -> String {
        guard !logs.isEmpty else { return "" }
        let cal = logs.reduce(0.0) { $0 + ($1.calories ?? 0) }
        let p = logs.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
        let c = logs.reduce(0.0) { $0 + ($1.carbsG ?? 0) }
        let f = logs.reduce(0.0) { $0 + ($1.fatG ?? 0) }
        let a = logs.reduce(0.0) { $0 + ($1.alcoholG ?? 0) }
        var result = "Today: \(Int(cal)) kcal | P \(String(format: "%.1f", p))g | C \(String(format: "%.1f", c))g | F \(String(format: "%.1f", f))g"
        if a > 0 { result += " | A \(String(format: "%.1f", a))g" }
        return result
    }

    // MARK: - Macro Warnings

    /// Generates macro warning messages based on today's logs vs targets.
    static func macroWarnings(logs: [FoodLog], targets: (Int, Int, Int, Int)?) -> String {
        guard let (tKcal, tProtein, _, _) = targets else { return "" }
        guard !logs.isEmpty else { return "" }
        let kcal     = logs.reduce(0.0) { $0 + ($1.calories   ?? 0) }
        let protein  = logs.reduce(0.0) { $0 + ($1.proteinG   ?? 0) }
        let sodium   = logs.reduce(0.0) { $0 + ($1.sodiumMg   ?? 0) }
        let fiber    = logs.reduce(0.0) { $0 + ($1.fiberG     ?? 0) }
        let alcohol  = logs.reduce(0.0) { $0 + ($1.alcoholG   ?? 0) }
        let caffeine = logs.reduce(0.0) { $0 + ($1.caffeineMg ?? 0) }
        let h = Calendar.current.component(.hour, from: Date())
        let goals = UserDataService.loadGoals()
        var parts: [String] = []

        if kcal > Double(tKcal) * 1.05 {
            parts.append("Over calorie target (\(Int(kcal))/\(tKcal) kcal)")
        } else if h >= 18 && kcal < Double(tKcal) * 0.75 {
            parts.append("\(Int(Double(tKcal) - kcal)) kcal remaining — trending low")
        }
        if h >= 18 && protein < Double(tProtein) * 0.75 {
            parts.append("\(Int(Double(tProtein) - protein))g protein still needed")
        }
        if let max = goals["sodium_mg_max"], sodium > Double(max) {
            parts.append("Sodium over limit (\(Int(sodium))/\(max) mg)")
        }
        if h >= 18, let min = goals["fiber_g_min"], fiber < Double(min) * 0.75 {
            parts.append("\(Int(Double(min) - fiber))g fiber still needed")
        }
        if let max = goals["alcohol_g_max"], alcohol > Double(max) {
            parts.append("Alcohol over limit (\(String(format: "%.1f", alcohol))/\(max)g)")
        }
        if let max = goals["caffeine_mg_max"], caffeine > Double(max) {
            parts.append("Caffeine over limit (\(Int(caffeine))/\(max) mg)")
        }

        return parts.joined(separator: "\n")
    }

    // MARK: - Source Display

    /// Returns a human-readable label for a nutrition source string.
    static func friendlySource(_ source: String) -> String {
        switch NutritionSource(rawValue: source) {
        case .usda:             return "USDA"
        case .openFoodFacts:    return "OpenFoodFacts"
        case .cache:            return "cached"
        case .llmEstimate:      return "AI estimate"
        case .label:            return "chat"
        case .composite:        return "composite"
        case .error:            return "error"
        case nil:               return source
        }
    }
}
