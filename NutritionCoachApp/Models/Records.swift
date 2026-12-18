import Foundation
import GRDB

// MARK: - GRDB Record Structs

struct FoodLog: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    var id: Int64?
    var date: String          // "YYYY-MM-DD"
    var mealTime: String?
    var rawText: String?
    var foodName: String
    var quantityStr: String?
    var calories: Double?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var alcoholG: Double? = nil
    var fiberG: Double?
    var sodiumMg: Double?
    var caffeineMg: Double? = nil
    var source: String?
    var parentId: Int64? = nil
    var isFavorite: Bool = false
    var createdAt: Date

    static let databaseTableName = "foodLog"

    var nutritionSource: NutritionSource? { NutritionSource(rawValue: source ?? "") }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct WorkoutLog: Codable, FetchableRecord, MutablePersistableRecord, Identifiable {
    var id: Int64?
    var date: String
    var description: String
    var durationMin: Int?
    var caloriesBurned: Int?
    var createdAt: Date

    static let databaseTableName = "workoutLog"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct ConversationMessage: Codable, FetchableRecord, MutablePersistableRecord, Identifiable {
    var id: Int64?
    var role: String
    var content: String
    var actionType: String?
    var createdAt: Date

    static let databaseTableName = "conversationMessage"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct ConversationDisplayMessage: Identifiable, Equatable, Sendable {
    let id: Int64
    let role: String
    let text: String
    let actionType: String?
    let createdAt: Date
    let isPreview: Bool
    let canLoadFullContent: Bool
}

struct ConversationSummary: Codable, FetchableRecord, MutablePersistableRecord, Identifiable {
    var id: Int64?
    var periodStart: Date
    var periodEnd: Date
    var summary: String
    var createdAt: Date

    static let databaseTableName = "conversationSummary"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct WeightLog: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    var id: Int64?
    var date: String          // "YYYY-MM-DD"
    var weightLb: Double
    var createdAt: Date

    static let databaseTableName = "weightLog"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct SavedRecipe: Codable, FetchableRecord, MutablePersistableRecord, Identifiable {
    var id: Int64?
    var name: String
    var itemsJSON: String
    var notes: String?
    var createdAt: Date

    static let databaseTableName = "savedRecipe"
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

struct NutritionCache: Codable, FetchableRecord, MutablePersistableRecord, Identifiable {
    var id: Int64?
    var foodName: String
    var quantity: Double
    var unit: String
    var calories: Double?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var alcoholG: Double? = nil
    var fiberG: Double?
    var sodiumMg: Double?
    var caffeineMg: Double? = nil
    var source: String
    var createdAt: Date

    static let databaseTableName = "nutritionCache"

    var nutritionSource: NutritionSource? { NutritionSource(rawValue: source) }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct QuickAddCandidate: Sendable {
    let foodLog: FoodLog   // most recent entry for this food (for display and prefill)
    let count: Int          // times logged in the lookback window
}
