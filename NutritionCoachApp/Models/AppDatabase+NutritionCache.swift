import Foundation
import GRDB

extension AppDatabase {

    // MARK: - Cache Key Helpers

    /// Normalize a food name for cache key consistency:
    /// lowercase, strip punctuation, trim edges, collapse internal whitespace runs to a single space.
    func cacheKey(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Round a quantity to 2 decimal places so that 4.0 and 4.00 share the same key.
    func roundQty(_ qty: Double) -> Double {
        (qty * 100).rounded() / 100
    }

    // MARK: - NutritionCache CRUD

    private func nutritionDict(from row: NutritionCache) -> NutritionDict {
        [
            "calories": row.calories ?? 0,
            "protein_g": row.proteinG ?? 0,
            "carbs_g": row.carbsG ?? 0,
            "fat_g": row.fatG ?? 0,
            "alcohol_g": row.alcoholG ?? 0,
            "fiber_g": row.fiberG ?? 0,
            "sodium_mg": row.sodiumMg ?? 0,
            "caffeine_mg": row.caffeineMg ?? 0,
        ]
    }

    func getNutritionCache(foodName: String, quantity: Double, unit: String) throws -> (NutritionDict, String)? {
        try read { db in
            guard let row = try NutritionCache
                .filter(Column("foodName") == cacheKey(foodName))
                .filter(Column("quantity") == roundQty(quantity))
                .filter(Column("unit") == unit.lowercased().trimmingCharacters(in: .whitespaces))
                .fetchOne(db) else { return nil }
            return (nutritionDict(from: row), row.source ?? "unknown")
        }
    }

    /// Find any cached entry for the same food regardless of unit, for cross-unit scaling.
    func getNutritionCacheAnyUnit(foodName: String) throws -> (NutritionDict, Double, String, String)? {
        try read { db in
            guard let row = try NutritionCache
                .filter(Column("foodName") == cacheKey(foodName))
                .fetchOne(db) else { return nil }
            return (nutritionDict(from: row), row.quantity, row.unit, row.source ?? "unknown")
        }
    }

    /// Find a cached entry for the same food+unit at any quantity, for proportional scaling.
    func getNutritionCacheAnyQty(foodName: String, unit: String) throws -> (NutritionDict, Double, String)? {
        try read { db in
            guard let row = try NutritionCache
                .filter(Column("foodName") == cacheKey(foodName))
                .filter(Column("unit") == unit.lowercased().trimmingCharacters(in: .whitespaces))
                .fetchOne(db) else { return nil }
            return (nutritionDict(from: row), row.quantity, row.source ?? "unknown")
        }
    }

    func saveNutritionCache(foodName: String, quantity: Double, unit: String, nutrition: NutritionDict, source: String) {
        var cache = NutritionCache(
            foodName: cacheKey(foodName),
            quantity: roundQty(quantity),
            unit: unit.lowercased().trimmingCharacters(in: .whitespaces),
            calories: nutrition["calories"],
            proteinG: nutrition["protein_g"],
            carbsG: nutrition["carbs_g"],
            fatG: nutrition["fat_g"],
            alcoholG: nutrition["alcohol_g"].flatMap { $0 > 0 ? $0 : nil },
            fiberG: nutrition["fiber_g"],
            sodiumMg: nutrition["sodium_mg"],
            caffeineMg: nutrition["caffeine_mg"].flatMap { $0 > 0 ? $0 : nil },
            source: source,
            createdAt: Date()
        )
        try? write { db in try cache.insert(db) }
    }

    func getAllNutritionCache() throws -> [NutritionCache] {
        try read { db in
            try NutritionCache.order(Column("foodName")).fetchAll(db)
        }
    }

    func deleteNutritionCacheEntry(id: Int64) throws {
        try write { db in
            try NutritionCache.deleteOne(db, id: id)
        }
    }

    func updateNutritionCacheEntry(_ entry: NutritionCache) throws {
        try write { db in
            try entry.update(db)
        }
    }

    func updateNutritionCache(
        foodName: String,
        quantity: Double,
        unit: String,
        nutrition: NutritionDict,
        source: String
    ) throws -> Bool {
        try write { db in
            guard var row = try NutritionCache
                .filter(Column("foodName") == cacheKey(foodName))
                .filter(Column("quantity") == roundQty(quantity))
                .filter(Column("unit") == unit.lowercased().trimmingCharacters(in: .whitespaces))
                .fetchOne(db) else { return false }
            row.calories = nutrition["calories"]
            row.proteinG = nutrition["protein_g"]
            row.carbsG = nutrition["carbs_g"]
            row.fatG = nutrition["fat_g"]
            row.alcoholG = nutrition["alcohol_g"].flatMap { $0 > 0 ? $0 : nil }
            row.fiberG = nutrition["fiber_g"]
            row.sodiumMg = nutrition["sodium_mg"]
            row.caffeineMg = nutrition["caffeine_mg"].flatMap { $0 > 0 ? $0 : nil }
            row.source = source
            try row.update(db)
            return true
        }
    }

    func clearNutritionCache() throws {
        try write { db in
            try db.execute(sql: "DELETE FROM nutritionCache")
        }
    }

    func deleteNutritionCacheByNames(_ names: [String]) throws -> Int {
        let keys = names.map { cacheKey($0) }
        return try write { db in
            var count = 0
            for key in keys {
                count += try NutritionCache
                    .filter(Column("foodName") == key)
                    .deleteAll(db)
            }
            return count
        }
    }
}
