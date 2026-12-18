import Foundation
import GRDB

struct FoodLogEntryDraft: Sendable {
    let foodName: String
    let quantityStr: String
    let rawText: String
    let mealTime: String?
    let nutrition: NutritionDict
    let source: String
    let date: String?
    let parentId: Int64?
}

enum FoodLogMutationError: Error {
    case emptyFoodName
    case emptyQuantity
}

extension AppDatabase {
    private func maybeCacheDraft(_ draft: FoodLogEntryDraft) {
        guard draft.parentId == nil else { return }
        let trimmedQuantity = draft.quantityStr.trimmingCharacters(in: .whitespacesAndNewlines)
        let (qty, unit) = parseQtyUnit(trimmedQuantity, isComposite: draft.source == NutritionSource.composite.rawValue)
        saveNutritionCache(
            foodName: draft.foodName,
            quantity: qty,
            unit: unit,
            nutrition: draft.nutrition,
            source: draft.source
        )
    }

    // MARK: - FoodLog CRUD

    @discardableResult
    func saveLog(foodName: String, quantityStr: String, rawText: String = "",
                 mealTime: String? = nil, nutrition: NutritionDict, source: String, date: String? = nil,
                 parentId: Int64? = nil) throws -> FoodLog {
        let draft = FoodLogEntryDraft(
            foodName: foodName,
            quantityStr: quantityStr,
            rawText: rawText,
            mealTime: mealTime,
            nutrition: nutrition,
            source: source,
            date: date,
            parentId: parentId
        )
        let log = try write { db in
            try Self.insertLog(draft: draft, in: db)
        }
        maybeCacheDraft(draft)
        return log
    }

    @discardableResult
    func saveResolvedMeal(
        entries: [FoodLogEntryDraft],
        mealTime: String,
        date: String?,
        parentName: String?
    ) throws -> [Int64] {
        let ids = try write { db in
            try Self.insertResolvedMeal(entries: entries, mealTime: mealTime, date: date, parentName: parentName, in: db)
        }
        for entry in entries {
            maybeCacheDraft(entry)
        }
        return ids
    }

    @discardableResult
    func replaceMealAtomically(
        date: String,
        mealTime: String,
        entries: [FoodLogEntryDraft],
        parentName: String?
    ) throws -> [Int64] {
        try write { db in
            let topLevelIds = try FoodLog
                .filter(Column("date") == date)
                .filter(Column("mealTime") == mealTime)
                .filter(Column("parentId") == nil)
                .fetchAll(db)
                .compactMap(\.id)
            if !topLevelIds.isEmpty {
                _ = try FoodLog.filter(topLevelIds.contains(Column("id"))).deleteAll(db)
            }
            return try Self.insertResolvedMeal(entries: entries, mealTime: mealTime, date: date, parentName: parentName, in: db)
        }
    }

    func getToday() throws -> [FoodLog] {
        try read { db in
            try FoodLog
                .filter(Column("date") == Self.todayString())
                .filter(Column("parentId") == nil)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    func getLogsByDate(date: String) throws -> [FoodLog] {
        try read { db in
            try FoodLog
                .filter(Column("date") == date)
                .filter(Column("parentId") == nil)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    func getAllLogsByDate(date: String) throws -> [FoodLog] {
        try read { db in
            try FoodLog
                .filter(Column("date") == date)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    func deleteLogs(ids: [Int64]) throws -> Int {
        try write { db in
            try FoodLog.filter(ids.contains(Column("id"))).deleteAll(db)
        }
    }

    @discardableResult
    func deleteLogsByDateAndMealTime(date: String, mealTime: String) throws -> [Int64] {
        // Only delete top-level items; children are removed by CASCADE
        let logs = try read { db in
            try FoodLog
                .filter(Column("date") == date)
                .filter(Column("mealTime") == mealTime)
                .filter(Column("parentId") == nil)
                .fetchAll(db)
        }
        let ids = logs.compactMap { $0.id }
        if !ids.isEmpty { try deleteLogs(ids: ids) }
        return ids
    }

    func deleteByNames(date: String, items: [[String: Any]]) throws -> (Int, [String]) {
        let logs = try read { db in try FoodLog.filter(Column("date") == date).fetchAll(db) }
        return try _deleteByNames(from: logs, items: items)
    }

    func deleteTodayByNames(items: [[String: Any]]) throws -> (Int, [String]) {
        let logs = try getToday()
        return try _deleteByNames(from: logs, items: items)
    }

    private func _deleteByNames(from logs: [FoodLog], items: [[String: Any]]) throws -> (Int, [String]) {
        var toDelete: [FoodLog] = []
        var targets: [(name: String, remaining: Int?)] = items.map { item in
            let name = (item["name"] as? String ?? "").lowercased()
            let count = item["count"] as? Int
            return (name: name, remaining: count)
        }
        for log in logs {
            let logName = log.foodName.lowercased()
            for i in 0..<targets.count {
                if targets[i].name.isEmpty { continue }
                if targets[i].name.contains(logName) || logName.contains(targets[i].name) {
                    if targets[i].remaining == nil || (targets[i].remaining ?? 0) > 0 {
                        toDelete.append(log)
                        if targets[i].remaining != nil {
                            targets[i].remaining! -= 1
                        }
                        break
                    }
                }
            }
        }
        guard !toDelete.isEmpty else { return (0, []) }
        let ids = toDelete.compactMap { $0.id }
        let names = toDelete.map { $0.foodName }
        try deleteLogs(ids: ids)
        return (ids.count, names)
    }

    func correctLastLog(ids: [Int64], newCalories: Double) throws {
        try write { db in
            let entries = try FoodLog.filter(ids.contains(Column("id"))).fetchAll(db)
            let total = entries.reduce(0.0) { $0 + ($1.calories ?? 0) }
            let scale = total > 0 ? newCalories / total : 1.0
            for var e in entries {
                let entryId = e.id
                e.proteinG = (e.proteinG ?? 0) * scale
                e.carbsG = (e.carbsG ?? 0) * scale
                e.fatG = (e.fatG ?? 0) * scale
                e.alcoholG = (e.alcoholG ?? 0) * scale
                e.fiberG = (e.fiberG ?? 0) * scale
                e.sodiumMg = (e.sodiumMg ?? 0) * scale
                e.caffeineMg = (e.caffeineMg ?? 0) * scale
                e.calories = NutritionConstants.computeCalories(proteinG: e.proteinG ?? 0, carbsG: e.carbsG ?? 0, fatG: e.fatG ?? 0, alcoholG: e.alcoholG ?? 0)
                try e.update(db)
                // If this is a composite parent, keep children consistent
                if e.parentId == nil, let parentId = entryId {
                    var children = try FoodLog.filter(Column("parentId") == parentId).fetchAll(db)
                    for var child in children {
                        child.proteinG = (child.proteinG ?? 0) * scale
                        child.carbsG = (child.carbsG ?? 0) * scale
                        child.fatG = (child.fatG ?? 0) * scale
                        child.alcoholG = (child.alcoholG ?? 0) * scale
                        child.fiberG = (child.fiberG ?? 0) * scale
                        child.sodiumMg = (child.sodiumMg ?? 0) * scale
                        child.caffeineMg = (child.caffeineMg ?? 0) * scale
                        child.calories = NutritionConstants.computeCalories(proteinG: child.proteinG ?? 0, carbsG: child.carbsG ?? 0, fatG: child.fatG ?? 0, alcoholG: child.alcoholG ?? 0)
                        try child.update(db)
                    }
                }
            }
        }
    }

    func updateLog(_ log: FoodLog) throws {
        try write { db in try log.update(db) }
    }

    func getRecentLogs(days: Int = 7) throws -> [FoodLog] {
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        return try read { db in
            try FoodLog
                .filter(Column("date") >= startStr)
                .filter(Column("parentId") == nil)
                .order(Column("date"), Column("createdAt"))
                .fetchAll(db)
        }
    }

    func getTopLevelLogs(date: String, mealTime: String) throws -> [FoodLog] {
        try read { db in
            try FoodLog
                .filter(Column("date") == date)
                .filter(Column("mealTime") == mealTime)
                .filter(Column("parentId") == nil)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    /// Override specific macro fields for the given log IDs. Unspecified fields are left unchanged.
    /// Calories are recomputed from all four macros after the update.
    func setLogMacros(ids: [Int64], protein: Double?, carbs: Double?, fat: Double?, alcohol: Double?) throws {
        try write { db in
            let entries = try FoodLog.filter(ids.contains(Column("id"))).fetchAll(db)
            for var e in entries {
                if let p = protein  { e.proteinG  = p }
                if let c = carbs    { e.carbsG    = c }
                if let f = fat      { e.fatG      = f }
                if let a = alcohol  { e.alcoholG  = a }
                e.calories = NutritionConstants.computeCalories(
                    proteinG: e.proteinG ?? 0, carbsG: e.carbsG ?? 0,
                    fatG: e.fatG ?? 0, alcoholG: e.alcoholG ?? 0)
                try e.update(db)
            }
        }
    }

    func getLogs(ids: [Int64]) throws -> [FoodLog] {
        guard !ids.isEmpty else { return [] }
        return try read { db in
            try FoodLog
                .filter(ids.contains(Column("id")))
                .fetchAll(db)
        }
    }

    func getChildren(parentId: Int64) throws -> [FoodLog] {
        try read { db in
            try FoodLog
                .filter(Column("parentId") == parentId)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    func updateParentMacros(parentId: Int64) throws {
        let children = try getChildren(parentId: parentId)
        let p = children.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
        let c = children.reduce(0.0) { $0 + ($1.carbsG ?? 0) }
        let f = children.reduce(0.0) { $0 + ($1.fatG ?? 0) }
        let a = children.reduce(0.0) { $0 + ($1.alcoholG ?? 0) }
        let caff = children.reduce(0.0) { $0 + ($1.caffeineMg ?? 0) }
        try write { db in
            if var parent = try FoodLog.fetchOne(db, key: parentId) {
                parent.proteinG = p
                parent.carbsG = c
                parent.fatG = f
                parent.alcoholG = a > 0 ? a : nil
                parent.caffeineMg = caff > 0 ? caff : nil
                parent.calories = NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a)
                try parent.update(db)
            }
        }
    }

    private static func insertResolvedMeal(
        entries: [FoodLogEntryDraft],
        mealTime: String,
        date: String?,
        parentName: String?,
        in db: Database
    ) throws -> [Int64] {
        guard !entries.isEmpty else { return [] }
        if let parentName, entries.count > 1 {
            let totalNutrition = entries.reduce(into: NutritionDict()) { partial, entry in
                for key in ["protein_g", "carbs_g", "fat_g", "alcohol_g", "fiber_g", "sodium_mg", "caffeine_mg"] {
                    partial[key, default: 0] += entry.nutrition[key] ?? 0
                }
            }
            var parentNutrition = totalNutrition
            let p = parentNutrition["protein_g"] ?? 0
            let c = parentNutrition["carbs_g"] ?? 0
            let f = parentNutrition["fat_g"] ?? 0
            let a = parentNutrition["alcohol_g"] ?? 0
            parentNutrition["calories"] = NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a)
            let parent = try insertLog(
                draft: FoodLogEntryDraft(
                    foodName: parentName,
                    quantityStr: "1 serving",
                    rawText: entries.first?.rawText ?? "",
                    mealTime: mealTime,
                    nutrition: parentNutrition,
                    source: NutritionSource.composite.rawValue,
                    date: date,
                    parentId: nil
                ),
                in: db
            )
            guard let parentId = parent.id else { return [] }
            for entry in entries {
                let childDraft = FoodLogEntryDraft(
                    foodName: entry.foodName,
                    quantityStr: entry.quantityStr,
                    rawText: "",
                    mealTime: mealTime,
                    nutrition: entry.nutrition,
                    source: entry.source,
                    date: date,
                    parentId: parentId
                )
                _ = try insertLog(draft: childDraft, in: db)
            }
            return [parentId]
        }

        var ids: [Int64] = []
        for entry in entries {
            let inserted = try insertLog(
                draft: FoodLogEntryDraft(
                    foodName: entry.foodName,
                    quantityStr: entry.quantityStr,
                    rawText: entry.rawText,
                    mealTime: mealTime,
                    nutrition: entry.nutrition,
                    source: entry.source,
                    date: date,
                    parentId: nil
                ),
                in: db
            )
            if let id = inserted.id {
                ids.append(id)
            }
        }
        return ids
    }

    private static func insertLog(draft: FoodLogEntryDraft, in db: Database) throws -> FoodLog {
        let trimmedName = draft.foodName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw FoodLogMutationError.emptyFoodName }
        let trimmedQuantity = draft.quantityStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuantity.isEmpty else { throw FoodLogMutationError.emptyQuantity }
        let p = draft.nutrition["protein_g"] ?? 0
        let c = draft.nutrition["carbs_g"] ?? 0
        let f = draft.nutrition["fat_g"] ?? 0
        let a = draft.nutrition["alcohol_g"] ?? 0
        var log = FoodLog(
            date: draft.date ?? Self.todayString(),
            mealTime: draft.mealTime,
            rawText: draft.rawText,
            foodName: trimmedName.capitalized,
            quantityStr: trimmedQuantity,
            calories: NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a),
            proteinG: p,
            carbsG: c,
            fatG: f,
            alcoholG: a > 0 ? a : nil,
            fiberG: draft.nutrition["fiber_g"],
            sodiumMg: draft.nutrition["sodium_mg"],
            caffeineMg: draft.nutrition["caffeine_mg"].flatMap { $0 > 0 ? $0 : nil },
            source: draft.source,
            parentId: draft.parentId,
            createdAt: Date()
        )
        try log.insert(db)
        return log
    }

    // MARK: - DailyTotal

    struct DailyTotal: Sendable {
        let date: String
        let calories: Double
        let proteinG: Double
        let carbsG: Double
        let fatG: Double
        let alcoholG: Double
        let fiberG: Double
        let sodiumMg: Double
        let caffeineMg: Double
    }

    func getDailyTotals(days: Int = 14) throws -> [DailyTotal] {
        let t = StartupTimer.mark("DB.getDailyTotals(days:\(days))")
        defer { StartupTimer.end("DB.getDailyTotals", since: t) }
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        return try read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT date,
                       SUM(calories) as calories,
                       SUM(proteinG) as proteinG,
                       SUM(carbsG) as carbsG,
                       SUM(fatG) as fatG,
                       SUM(alcoholG) as alcoholG,
                       SUM(fiberG) as fiberG,
                       SUM(sodiumMg) as sodiumMg,
                       SUM(caffeineMg) as caffeineMg
                FROM foodLog WHERE date >= ? AND parentId IS NULL GROUP BY date ORDER BY date
                """, arguments: [startStr])
            return rows.map { DailyTotal(
                date: $0["date"] as String? ?? "",
                calories: $0["calories"] as Double? ?? 0,
                proteinG: $0["proteinG"] as Double? ?? 0,
                carbsG: $0["carbsG"] as Double? ?? 0,
                fatG: $0["fatG"] as Double? ?? 0,
                alcoholG: $0["alcoholG"] as Double? ?? 0,
                fiberG: $0["fiberG"] as Double? ?? 0,
                sodiumMg: $0["sodiumMg"] as Double? ?? 0,
                caffeineMg: $0["caffeineMg"] as Double? ?? 0
            )}
        }
    }

    func getDailyTotals(from startDate: Date, to endDate: Date) throws -> [DailyTotal] {
        let startStr = DateHelpers.ymd.string(from: startDate)
        let endStr = DateHelpers.ymd.string(from: endDate)
        return try read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT date,
                       SUM(calories) as calories,
                       SUM(proteinG) as proteinG,
                       SUM(carbsG) as carbsG,
                       SUM(fatG) as fatG,
                       SUM(alcoholG) as alcoholG,
                       SUM(fiberG) as fiberG,
                       SUM(sodiumMg) as sodiumMg,
                       SUM(caffeineMg) as caffeineMg
                FROM foodLog WHERE date >= ? AND date <= ? AND parentId IS NULL GROUP BY date ORDER BY date
                """, arguments: [startStr, endStr])
            return rows.map { DailyTotal(
                date: $0["date"] as String? ?? "",
                calories: $0["calories"] as Double? ?? 0,
                proteinG: $0["proteinG"] as Double? ?? 0,
                carbsG: $0["carbsG"] as Double? ?? 0,
                fatG: $0["fatG"] as Double? ?? 0,
                alcoholG: $0["alcoholG"] as Double? ?? 0,
                fiberG: $0["fiberG"] as Double? ?? 0,
                sodiumMg: $0["sodiumMg"] as Double? ?? 0,
                caffeineMg: $0["caffeineMg"] as Double? ?? 0
            )}
        }
    }

    func getRecentUniqueFoods(days: Int = 30, limit: Int = 100) throws -> [FoodLog] {
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        let all = try read { db in
            try FoodLog
                .filter(Column("date") >= startStr)
                .filter(Column("parentId") == nil)
                .order(Column("createdAt").desc)
                .fetchAll(db)
        }
        var seen = Set<String>()
        var result: [FoodLog] = []
        for log in all {
            guard seen.insert(log.foodName.lowercased()).inserted else { continue }
            result.append(log)
            if result.count >= limit { break }
        }
        return result
    }

    func getQuickAddCandidates(days: Int = 30, limit: Int = 60) throws -> [QuickAddCandidate] {
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        return try read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH ranked AS (
                    SELECT
                        id,
                        ROW_NUMBER() OVER (
                            PARTITION BY LOWER(foodName)
                            ORDER BY createdAt DESC
                        ) AS rn,
                        COUNT(*) OVER (
                            PARTITION BY LOWER(foodName)
                        ) AS cnt
                    FROM foodLog
                    WHERE date >= ?
                      AND parentId IS NULL
                )
                SELECT f.*, r.cnt
                FROM ranked r
                JOIN foodLog f ON f.id = r.id
                WHERE r.rn = 1
                LIMIT ?
                """, arguments: [startStr, limit])
            return try rows.map { row in
                QuickAddCandidate(foodLog: try FoodLog(row: row), count: row["cnt"] as Int? ?? 1)
            }
        }
    }

    // MARK: - FoodFreq

    struct FoodFreq { let foodName: String; let count: Int; let totalCalories: Double }

    func getFoodFrequency(days: Int = 30, limit: Int = 10) throws -> [FoodFreq] {
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date())!
        let startStr = DateHelpers.ymd.string(from: start)
        return try read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT foodName, COUNT(*) as cnt, SUM(calories) as totalCal
                FROM foodLog WHERE date >= ? GROUP BY foodName ORDER BY cnt DESC LIMIT ?
                """, arguments: [startStr, limit])
            return rows.map { FoodFreq(
                foodName: $0["foodName"] as String? ?? "",
                count: $0["cnt"] as Int? ?? 0,
                totalCalories: $0["totalCal"] as Double? ?? 0
            )}
        }
    }

    func getLastLogIds() throws -> [Int64] {
        let t = StartupTimer.mark("DB.getLastLogIds")
        defer { StartupTimer.end("DB.getLastLogIds", since: t) }
        return try read { db in
            guard let last = try FoodLog
                .filter(Column("date") == Self.todayString())
                .order(Column("createdAt").desc)
                .fetchOne(db) else { return [] }
            let windowStart = last.createdAt.addingTimeInterval(-2)
            return try FoodLog
                .filter(Column("date") == Self.todayString())
                .filter(Column("createdAt") >= windowStart)
                .fetchAll(db)
                .compactMap { $0.id }
        }
    }

    func clearToday() throws -> Int {
        try write { db in
            try FoodLog.filter(Column("date") == Self.todayString()).deleteAll(db)
        }
    }

    func getFavorites() throws -> [FoodLog] {
        let all = try read { db in
            try FoodLog
                .filter(Column("isFavorite") == true)
                .filter(Column("parentId") == nil)
                .order(Column("createdAt").desc)
                .fetchAll(db)
        }
        var seen = Set<String>()
        var result: [FoodLog] = []
        for log in all {
            guard seen.insert(log.foodName.lowercased()).inserted else { continue }
            result.append(log)
        }
        return result
    }

    func setFavorite(id: Int64, isFavorite: Bool) throws {
        try write { db in
            try db.execute(sql: "UPDATE foodLog SET isFavorite = ? WHERE id = ?",
                           arguments: [isFavorite ? 1 : 0, id])
        }
        if isFavorite, let log = try? read({ db in
            try FoodLog.filter(Column("id") == id).fetchOne(db)
        }) {
            let (qty, unit) = parseQtyUnit(log.quantityStr, isComposite: log.source == NutritionSource.composite.rawValue)
            let nutrition: NutritionDict = [
                "calories": log.calories ?? 0, "protein_g": log.proteinG ?? 0,
                "carbs_g": log.carbsG ?? 0, "fat_g": log.fatG ?? 0,
                "fiber_g": log.fiberG ?? 0, "sodium_mg": log.sodiumMg ?? 0,
                "caffeine_mg": log.caffeineMg ?? 0, "alcohol_g": log.alcoholG ?? 0
            ]
            saveNutritionCache(foodName: log.foodName, quantity: qty, unit: unit,
                               nutrition: nutrition, source: NutritionSource.cache.rawValue)
        }
    }

    func isFavorited(foodName: String) throws -> Bool {
        try read { db in
            try FoodLog
                .filter(Column("foodName") == foodName)
                .filter(Column("isFavorite") == true)
                .fetchCount(db) > 0
        }
    }

    private func parseQtyUnit(_ str: String?, isComposite: Bool) -> (Double, String) {
        if isComposite { return (1.0, "serving") }
        guard let str = str, !str.isEmpty else { return (1.0, "serving") }
        let parts = str.trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces)
        if let qty = Double(parts[0]) {
            let unit = parts.count > 1 ? parts[1...].joined(separator: " ") : "serving"
            return (qty, unit)
        }
        return (1.0, "serving")
    }
}
