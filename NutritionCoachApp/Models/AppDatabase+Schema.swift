import Foundation
import GRDB

// MARK: - AppDatabase

final class AppDatabase {
    static let shared = AppDatabase()
    var dbQueue: DatabaseQueue!

    func setup() throws {
        let t0 = StartupTimer.mark("DB.persistentStoreURL")
        let path = try Self.persistentStoreURL().path
        StartupTimer.end("DB.persistentStoreURL", since: t0)

        let t1 = StartupTimer.mark("DB.DatabaseQueue(path:)")
        dbQueue = try DatabaseQueue(path: path)
        StartupTimer.end("DB.DatabaseQueue(path:)", since: t1)

        let t2 = StartupTimer.mark("DB.migrate()")
        try migrate()
        StartupTimer.end("DB.migrate()", since: t2)
    }

    func read<T>(_ block: (Database) throws -> T) throws -> T {
        #if DEBUG
        if Thread.isMainThread { print("[DB] WARNING: read on main thread") }
        #endif
        return try dbQueue.read(block)
    }

    func write<T>(_ block: (Database) throws -> T) throws -> T {
        #if DEBUG
        if Thread.isMainThread { print("[DB] WARNING: write on main thread") }
        #endif
        return try dbQueue.write(block)
    }

    func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "foodLog", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("date", .text).notNull()
                t.column("mealTime", .text)
                t.column("rawText", .text)
                t.column("foodName", .text).notNull()
                t.column("quantityStr", .text)
                t.column("calories", .double)
                t.column("proteinG", .double)
                t.column("carbsG", .double)
                t.column("fatG", .double)
                t.column("fiberG", .double)
                t.column("sodiumMg", .double)
                t.column("source", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "workoutLog", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("date", .text).notNull()
                t.column("description", .text).notNull()
                t.column("durationMin", .integer)
                t.column("caloriesBurned", .integer)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "conversationMessage", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("role", .text).notNull()
                t.column("content", .text).notNull()
                t.column("actionType", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "conversationSummary", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("periodStart", .datetime).notNull()
                t.column("periodEnd", .datetime).notNull()
                t.column("summary", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "nutritionCache", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("foodName", .text).notNull()
                t.column("quantity", .double).notNull()
                t.column("unit", .text).notNull()
                t.column("calories", .double)
                t.column("proteinG", .double)
                t.column("carbsG", .double)
                t.column("fatG", .double)
                t.column("fiberG", .double)
                t.column("sodiumMg", .double)
                t.column("source", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["foodName", "quantity", "unit"])
            }
        }
        migrator.registerMigration("addParentId") { db in
            try db.alter(table: "foodLog") { t in
                t.add(column: "parentId", .integer).references("foodLog", onDelete: .cascade)
            }
        }
        migrator.registerMigration("addAlcoholG") { db in
            try db.alter(table: "foodLog") { t in
                t.add(column: "alcoholG", .double)
            }
            try db.alter(table: "nutritionCache") { t in
                t.add(column: "alcoholG", .double)
            }
        }
        migrator.registerMigration("addCaffeineMg") { db in
            try db.alter(table: "foodLog") { t in
                t.add(column: "caffeineMg", .double)
            }
            try db.alter(table: "nutritionCache") { t in
                t.add(column: "caffeineMg", .double)
            }
        }
        migrator.registerMigration("addIsFavorite") { db in
            try db.alter(table: "foodLog") { t in
                t.add(column: "isFavorite", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("addWeightLog") { db in
            try db.create(table: "weightLog", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("date", .text).notNull()
                t.column("weightLb", .double).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("addSavedRecipe") { db in
            try db.create(table: "savedRecipe", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("itemsJSON", .text).notNull()
                t.column("notes", .text)
                t.column("createdAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("renameSnackMealTimeToSnacks") { db in
            try db.execute(
                sql: "UPDATE foodLog SET mealTime = ? WHERE mealTime = ?",
                arguments: [MealTime.snacks.rawValue, "snack"]
            )
        }
        try migrator.migrate(dbQueue)
    }

    static func persistentStoreURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return support.appendingPathComponent("nutritioncoach.sqlite")
    }

    static func resetPersistentStore() throws {
        shared.dbQueue = nil
        let storeURL = try persistentStoreURL()
        let fileManager = FileManager.default
        let paths = [
            storeURL.path,
            storeURL.path + "-wal",
            storeURL.path + "-shm",
        ]
        for path in paths where fileManager.fileExists(atPath: path) {
            try fileManager.removeItem(atPath: path)
        }
    }
}

// MARK: - Shared Helpers

extension AppDatabase {
    static func todayString() -> String {
        DateHelpers.ymd.string(from: Date())
    }
}

// MARK: - Debug

#if DEBUG
extension AppDatabase {
    static func makeInMemory() throws -> AppDatabase {
        let db = AppDatabase()
        db.dbQueue = try DatabaseQueue()
        try db.migrate()
        return db
    }
}
#endif
