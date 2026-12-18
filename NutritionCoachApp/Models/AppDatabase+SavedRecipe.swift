import Foundation
import GRDB

extension AppDatabase {

    private func recipeItem(from log: FoodLog) -> [String: Any] {
        let parsedQuantity = Self.parseRecipeQuantity(from: log.quantityStr)
        var item: [String: Any] = [
            "name": log.foodName,
            "quantity": parsedQuantity.quantity,
            "unit": parsedQuantity.unit,
        ]
        if let p = log.proteinG { item["protein_g"] = p }
        if let c = log.carbsG { item["carbs_g"] = c }
        if let f = log.fatG { item["fat_g"] = f }
        if let a = log.alcoholG { item["alcohol_g"] = a }
        if let fi = log.fiberG { item["fiber_g"] = fi }
        if let s = log.sodiumMg { item["sodium_mg"] = s }
        if let ca = log.caffeineMg { item["caffeine_mg"] = ca }
        return item
    }

    private static func parseRecipeQuantity(from quantityStr: String?) -> (quantity: Double, unit: String) {
        let parts = (quantityStr ?? "").components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard let first = parts.first, let quantity = Double(first) else {
            return (1.0, "serving")
        }
        let unit = parts.count > 1 ? parts[1...].joined(separator: " ") : "serving"
        return (quantity, unit)
    }

    @discardableResult
    func saveRecipe(name: String, items: [[String: Any]], notes: String?) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: items),
              let json = String(data: data, encoding: .utf8) else { return false }
        do {
            try write { db in
                try db.execute(sql: "DELETE FROM savedRecipe WHERE LOWER(name) = LOWER(?)", arguments: [name])
                var r = SavedRecipe(name: name, itemsJSON: json, notes: notes, createdAt: Date())
                try r.insert(db)
            }
            return true
        } catch {
            return false
        }
    }

    func recipeItems(forCompositeParentId parentId: Int64) -> [[String: Any]]? {
        let parentRecord: FoodLog? = (try? read { db in
            try FoodLog.fetchOne(db, key: parentId)
        }) ?? nil
        guard let parent = parentRecord,
              parent.source == NutritionSource.composite.rawValue else {
            return nil
        }
        let children = (try? getChildren(parentId: parentId)) ?? []
        guard !children.isEmpty else { return nil }
        return children.map { recipeItem(from: $0) }
    }

    @discardableResult
    func saveRecipe(name: String, fromCompositeParentId parentId: Int64, notes: String?) -> Int? {
        guard let items = recipeItems(forCompositeParentId: parentId),
              saveRecipe(name: name, items: items, notes: notes) else {
            return nil
        }
        return items.count
    }

    func getRecipeItems(name: String) -> [[String: Any]]? {
        guard let recipe = try? read({ db in
            try SavedRecipe.fetchAll(db).first {
                $0.name.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.name)
            }
        }),
        let data = recipe.itemsJSON.data(using: .utf8),
        let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        return items
    }

    func getAllRecipes() -> [SavedRecipe] {
        (try? read { db in try SavedRecipe.order(Column("name")).fetchAll(db) }) ?? []
    }

    func deleteRecipe(name: String) -> Bool {
        let count = (try? write { db -> Int in
            try db.execute(sql: "DELETE FROM savedRecipe WHERE LOWER(name) = LOWER(?)", arguments: [name])
            return db.changesCount
        }) ?? 0
        return count > 0
    }
}
