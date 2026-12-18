import Foundation

enum QueryExecutor {

    /// Executes a query_data tool call and returns a formatted string result.
    static func run(params: [String: Any], db: AppDatabase) -> String {
        let qtype = params["type"] as? String ?? "daily_totals"
        let days = min((params["days"] as? Int) ?? 14, 365)
        let targets = UserDataService.parseTargets()

        if qtype == "food_items" {
            let dateStr: String
            if let d = params["date"] as? String {
                dateStr = d
            } else {
                let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
                dateStr = DateHelpers.ymd.string(from: yesterday)
            }
            guard let logs = try? db.getLogsByDate(date: dateStr), !logs.isEmpty else {
                return "No food items logged on \(dateStr)."
            }
            let display = DateHelpers.ymd.date(from: dateStr).map { DateHelpers.display.string(from: $0) } ?? dateStr
            var lines = ["Food items for \(display):"]
            var currentMeal: String? = nil
            for log in logs {
                let cal = Int(log.calories ?? 0)
                let p = Int(log.proteinG ?? 0)
                let c = Int(log.carbsG ?? 0)
                let f = Int(log.fatG ?? 0)
                let meal = log.mealTime ?? "unknown"
                let qty = log.quantityStr ?? ""
                if meal != currentMeal {
                    lines.append("  \(meal.capitalized):")
                    currentMeal = meal
                }
                lines.append("    \(qty) \(log.foodName): \(cal) kcal | P \(p)g C \(c)g F \(f)g")
                if let parentId = log.id {
                    let children = (try? db.getChildren(parentId: parentId)) ?? []
                    for child in children {
                        let childCal = Int(child.calories ?? 0)
                        let childP = Int(child.proteinG ?? 0)
                        let childC = Int(child.carbsG ?? 0)
                        let childF = Int(child.fatG ?? 0)
                        let childQty = child.quantityStr ?? ""
                        lines.append("      - \(childQty) \(child.foodName): \(childCal) kcal | P \(childP)g C \(childC)g F \(childF)g")
                    }
                }
            }
            return lines.joined(separator: "\n")
        } else if qtype == "food_frequency" {
            let limit = min((params["limit"] as? Int) ?? 10, 25)
            guard let rows = try? db.getFoodFrequency(days: days, limit: limit), !rows.isEmpty else {
                return "No food logs found in the last \(days) days."
            }
            var lines = ["Top foods (last \(days) days):"]
            for r in rows { lines.append("  \(r.foodName): \(r.count)x (\(Int(r.totalCalories)) kcal total)") }
            return lines.joined(separator: "\n")
        } else {
            guard let rows = try? db.getDailyTotals(days: days), !rows.isEmpty else {
                return "No logs found in the last \(days) days."
            }
            var lines = ["Daily totals (last \(days) days):"]
            for r in rows {
                let d = DateHelpers.ymd.date(from: r.date) ?? Date()
                let adj = DateHelpers.weekdayIndex(from: d)
                let (tKcal, tP, tC, tF) = targets[adj] ?? (2500, 175, 250, 80)
                var line = "  \(DateHelpers.display.string(from: d)): \(Int(r.calories))/\(tKcal) kcal | P \(Int(r.proteinG))/\(tP)g | C \(Int(r.carbsG))/\(tC)g | F \(Int(r.fatG))/\(tF)g"
                if r.alcoholG > 0 { line += " | A \(Int(r.alcoholG))g" }
                line += " | Fiber \(Int(r.fiberG))g | Na \(Int(r.sodiumMg))mg | Caffeine \(Int(r.caffeineMg))mg"
                lines.append(line)
            }
            return lines.joined(separator: "\n")
        }
    }
}
