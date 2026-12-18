import XCTest
@testable import NutritionCoachApp

final class DatabaseTests: XCTestCase {

    var db: AppDatabase!

    override func setUpWithError() throws {
        db = try AppDatabase.makeInMemory()
    }

    override func tearDown() {
        UserDataService._testDataDir = nil
        super.tearDown()
    }

    // MARK: - FoodLog: saveLog / getToday

    func test_saveLog_computesCaloriesFromMacros() throws {
        let nutrition: NutritionDict = ["protein_g": 30, "carbs_g": 50, "fat_g": 20,
                                         "fiber_g": 5, "sodium_mg": 200]
        let log = try db.saveLog(foodName: "chicken and rice", quantityStr: "1 serving",
                                  nutrition: nutrition, source: "usda")
        // 4*30 + 4*50 + 9*20 = 120 + 200 + 180 = 500
        XCTAssertEqual(log.calories, 500)
        XCTAssertEqual(log.proteinG, 30)
        XCTAssertEqual(log.carbsG, 50)
        XCTAssertEqual(log.fatG, 20)
    }

    func test_saveLog_ignoresCaloriesKeyInDict() throws {
        // saveLog always recomputes from macros — the "calories" key in the dict is irrelevant
        let nutrition: NutritionDict = ["calories": 9999, "protein_g": 10, "carbs_g": 10, "fat_g": 10,
                                         "fiber_g": 0, "sodium_mg": 0]
        let log = try db.saveLog(foodName: "test food", quantityStr: "1 serving",
                                  nutrition: nutrition, source: "usda")
        XCTAssertEqual(log.calories, 170) // 4*10 + 4*10 + 9*10, not 9999
    }

    func test_saveLog_withExplicitDate_usesProvidedDate() throws {
        let nutrition: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 10]
        let log = try db.saveLog(foodName: "egg", quantityStr: "1 large",
                                  nutrition: nutrition, source: "usda", date: "2024-01-01")
        XCTAssertEqual(log.date, "2024-01-01")
    }

    func test_getToday_onlyReturnsToday() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        try db.saveLog(foodName: "today food", quantityStr: "1 serving", nutrition: n, source: "usda")
        try db.saveLog(foodName: "old food", quantityStr: "1 serving", nutrition: n, source: "usda", date: "2020-01-01")

        let logs = try db.getToday()
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs[0].foodName, "Today Food")
    }

    func test_getToday_excludesChildEntries() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        let parent = try db.saveLog(foodName: "parent meal", quantityStr: "1 serving", nutrition: n, source: "usda")
        try db.saveLog(foodName: "child item", quantityStr: "1 serving", nutrition: n, source: "usda", parentId: parent.id)

        let logs = try db.getToday()
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs[0].foodName, "Parent Meal")
    }

    func test_replaceMealAtomically_replacesMealInSingleTransaction() throws {
        let original = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 bowl",
            mealTime: "dinner",
            nutrition: ["protein_g": 30, "carbs_g": 50, "fat_g": 12],
            source: NutritionSource.label.rawValue,
            date: "2026-03-15"
        )

        let entries = [
            FoodLogEntryDraft(
                foodName: "Zucchini",
                quantityStr: "1 cup",
                rawText: "Redo dinner",
                mealTime: "dinner",
                nutrition: ["protein_g": 2, "carbs_g": 4, "fat_g": 0],
                source: NutritionSource.usda.rawValue,
                date: "2026-03-15",
                parentId: nil
            )
        ]

        let ids = try db.replaceMealAtomically(
            date: "2026-03-15",
            mealTime: "dinner",
            entries: entries,
            parentName: nil
        )

        XCTAssertEqual(ids.count, 1)
        let logs = try db.getLogsByDate(date: "2026-03-15")
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs[0].foodName, "Zucchini")
        XCTAssertNotEqual(ids.first, original.id)
    }

    func test_replaceMealAtomically_rollsBackOnInsertFailure() throws {
        _ = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 bowl",
            mealTime: "dinner",
            nutrition: ["protein_g": 30, "carbs_g": 50, "fat_g": 12],
            source: NutritionSource.label.rawValue,
            date: "2026-03-15"
        )

        let invalidEntries = [
            FoodLogEntryDraft(
                foodName: "",
                quantityStr: "1 cup",
                rawText: "Redo dinner",
                mealTime: "dinner",
                nutrition: ["protein_g": 2, "carbs_g": 4, "fat_g": 0],
                source: NutritionSource.usda.rawValue,
                date: "2026-03-15",
                parentId: nil
            )
        ]

        XCTAssertThrowsError(
            try db.replaceMealAtomically(
                date: "2026-03-15",
                mealTime: "dinner",
                entries: invalidEntries,
                parentName: nil
            )
        )

        let logs = try db.getLogsByDate(date: "2026-03-15")
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs[0].foodName, "Turkey Pasta")
    }

    func test_saveResolvedMeal_compositeParentAndChildrenStayConsistent() throws {
        let entries = [
            FoodLogEntryDraft(
                foodName: "Zucchini",
                quantityStr: "1 cup",
                rawText: "Turkey pasta",
                mealTime: "dinner",
                nutrition: ["protein_g": 2, "carbs_g": 4, "fat_g": 0],
                source: NutritionSource.usda.rawValue,
                date: "2026-03-15",
                parentId: nil
            ),
            FoodLogEntryDraft(
                foodName: "Mushrooms",
                quantityStr: "1 cup",
                rawText: "Turkey pasta",
                mealTime: "dinner",
                nutrition: ["protein_g": 3, "carbs_g": 5, "fat_g": 1],
                source: NutritionSource.usda.rawValue,
                date: "2026-03-15",
                parentId: nil
            )
        ]

        let ids = try db.saveResolvedMeal(
            entries: entries,
            mealTime: "dinner",
            date: "2026-03-15",
            parentName: "Turkey Pasta"
        )

        XCTAssertEqual(ids.count, 1)
        let parent = try XCTUnwrap(db.getLogs(ids: ids).first)
        XCTAssertEqual(parent.foodName, "Turkey Pasta")
        XCTAssertEqual(parent.quantityStr, "1 serving")
        XCTAssertEqual(parent.calories ?? 0, 65, accuracy: 0.5)
        let children = try db.getChildren(parentId: try XCTUnwrap(parent.id))
        XCTAssertEqual(children.count, 2)
        XCTAssertEqual(Set(children.map(\.foodName)), ["Zucchini", "Mushrooms"])
    }

    func test_saveRecipe_fromCompositeParentSavesOnlyChildrenWithMacros() throws {
        let parent = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 serving",
            mealTime: "dinner",
            nutrition: ["protein_g": 30, "carbs_g": 40, "fat_g": 15],
            source: NutritionSource.composite.rawValue,
            date: "2026-03-15"
        )
        try db.saveLog(
            foodName: "Ground Turkey",
            quantityStr: "5 oz",
            mealTime: "dinner",
            nutrition: ["protein_g": 32, "carbs_g": 0, "fat_g": 9, "sodium_mg": 420],
            source: NutritionSource.usda.rawValue,
            date: "2026-03-15",
            parentId: parent.id
        )
        try db.saveLog(
            foodName: "Pasta",
            quantityStr: "2 cup",
            mealTime: "dinner",
            nutrition: ["protein_g": 12, "carbs_g": 62, "fat_g": 2, "fiber_g": 4],
            source: NutritionSource.usda.rawValue,
            date: "2026-03-15",
            parentId: parent.id
        )

        let savedCount = db.saveRecipe(name: "Turkey Pasta", fromCompositeParentId: try XCTUnwrap(parent.id), notes: nil)

        XCTAssertEqual(savedCount, 2)
        let items = try XCTUnwrap(db.getRecipeItems(name: "Turkey Pasta"))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.compactMap { $0["name"] as? String }, ["Ground Turkey", "Pasta"])

        let first = items[0]
        XCTAssertEqual(try XCTUnwrap(first["quantity"] as? Double), 5.0, accuracy: 0.01)
        XCTAssertEqual(first["unit"] as? String, "oz")
        XCTAssertEqual(try XCTUnwrap(first["protein_g"] as? Double), 32, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(first["sodium_mg"] as? Double), 420, accuracy: 0.01)

        let second = items[1]
        XCTAssertEqual(try XCTUnwrap(second["quantity"] as? Double), 2.0, accuracy: 0.01)
        XCTAssertEqual(second["unit"] as? String, "cup")
        XCTAssertEqual(try XCTUnwrap(second["fiber_g"] as? Double), 4, accuracy: 0.01)
        XCTAssertNil(items.first { ($0["name"] as? String) == "Turkey Pasta" })
    }

    func test_saveRecipe_fromCompositeParentFallsBackToOneServingForNonNumericQuantity() throws {
        let parent = try db.saveLog(
            foodName: "House Burrito",
            quantityStr: "1 serving",
            mealTime: "dinner",
            nutrition: ["protein_g": 20, "carbs_g": 30, "fat_g": 10],
            source: NutritionSource.composite.rawValue,
            date: "2026-03-15"
        )
        try db.saveLog(
            foodName: "Chipotle Mayo",
            quantityStr: "to taste",
            mealTime: "dinner",
            nutrition: ["protein_g": 0, "carbs_g": 2, "fat_g": 8],
            source: NutritionSource.label.rawValue,
            date: "2026-03-15",
            parentId: parent.id
        )

        let savedCount = db.saveRecipe(name: "House Burrito", fromCompositeParentId: try XCTUnwrap(parent.id), notes: nil)

        XCTAssertEqual(savedCount, 1)
        let items = try XCTUnwrap(db.getRecipeItems(name: "House Burrito"))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["name"] as? String, "Chipotle Mayo")
        XCTAssertEqual(try XCTUnwrap(items[0]["quantity"] as? Double), 1.0, accuracy: 0.01)
        XCTAssertEqual(items[0]["unit"] as? String, "serving")
    }

    // MARK: - FoodLog: deleteLogs

    func test_deleteLogs_removesOnlySpecifiedIds() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        let a = try db.saveLog(foodName: "apple", quantityStr: "1", nutrition: n, source: "usda")
        let b = try db.saveLog(foodName: "banana", quantityStr: "1", nutrition: n, source: "usda")
        try db.saveLog(foodName: "carrot", quantityStr: "1", nutrition: n, source: "usda")

        let removed = try db.deleteLogs(ids: [a.id!, b.id!])
        XCTAssertEqual(removed, 2)

        let remaining = try db.getToday()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].foodName, "Carrot")
    }

    // MARK: - FoodLog: deleteTodayByNames

    func test_deleteTodayByNames_substrMatch_caseInsensitive() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        try db.saveLog(foodName: "Scrambled Eggs", quantityStr: "2 large", nutrition: n, source: "usda")

        let (count, names) = try db.deleteTodayByNames(items: [["name": "eggs"]])
        XCTAssertEqual(count, 1)
        XCTAssertEqual(names, ["Scrambled Eggs"])
        XCTAssertEqual(try db.getToday().count, 0)
    }

    func test_deleteTodayByNames_withCount_deletesOnlyN() throws {
        let n: NutritionDict = ["protein_g": 6, "carbs_g": 0, "fat_g": 5]
        try db.saveLog(foodName: "egg", quantityStr: "1", nutrition: n, source: "usda")
        try db.saveLog(foodName: "egg", quantityStr: "1", nutrition: n, source: "usda")
        try db.saveLog(foodName: "egg", quantityStr: "1", nutrition: n, source: "usda")

        let (count, _) = try db.deleteTodayByNames(items: [["name": "egg", "count": 2]])
        XCTAssertEqual(count, 2)
        XCTAssertEqual(try db.getToday().count, 1)
    }

    func test_deleteTodayByNames_noMatch_returnsZero() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        try db.saveLog(foodName: "apple", quantityStr: "1", nutrition: n, source: "usda")

        let (count, names) = try db.deleteTodayByNames(items: [["name": "pizza"]])
        XCTAssertEqual(count, 0)
        XCTAssertTrue(names.isEmpty)
        XCTAssertEqual(try db.getToday().count, 1)
    }

    func test_migrateWeightFile_importsOnceAndRemovesLegacyFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NutritionCoachWeightMigration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        UserDataService._testDataDir = tempDir
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let legacyURL = tempDir.appendingPathComponent("weight_history.txt")
        try """
        2024-01-01: 180.0
        2024-01-02: 179.5
        """.write(to: legacyURL, atomically: true, encoding: .utf8)

        db.migrateWeightFile()

        let weights = try db.getWeightHistory()
        XCTAssertEqual(weights.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))

        db.migrateWeightFile()
        XCTAssertEqual(try db.getWeightHistory().count, 2)
    }

    // MARK: - FoodLog: correctLastLog

    func test_correctLastLog_scalesMacrosProportionally() throws {
        let n: NutritionDict = ["protein_g": 25, "carbs_g": 50, "fat_g": 10]
        // calories = 4*25 + 4*50 + 9*10 = 100 + 200 + 90 = 390
        let log = try db.saveLog(foodName: "meal", quantityStr: "1 serving", nutrition: n, source: "usda")
        let ids = [log.id!]

        try db.correctLastLog(ids: ids, newCalories: 195) // scale = 0.5

        let updated = try db.getToday().first!
        XCTAssertEqual(updated.proteinG!, 12.5, accuracy: 0.01)
        XCTAssertEqual(updated.carbsG!, 25.0, accuracy: 0.01)
        XCTAssertEqual(updated.fatG!, 5.0, accuracy: 0.01)
    }

    func test_correctLastLog_zeroCalories_doesNotCrash() throws {
        let n: NutritionDict = ["protein_g": 0, "carbs_g": 0, "fat_g": 0]
        let log = try db.saveLog(foodName: "water", quantityStr: "1 cup", nutrition: n, source: "usda")
        XCTAssertNoThrow(try db.correctLastLog(ids: [log.id!], newCalories: 100))
    }

    // MARK: - FoodLog: clearToday

    func test_clearToday_removesOnlyToday() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        try db.saveLog(foodName: "today", quantityStr: "1", nutrition: n, source: "usda")
        try db.saveLog(foodName: "yesterday", quantityStr: "1", nutrition: n, source: "usda", date: "2020-01-01")

        try db.clearToday()

        XCTAssertEqual(try db.getToday().count, 0)
        // yesterday's entry should still exist
        let all = try db.getRecentLogs(days: 9999)
        XCTAssertTrue(all.contains { $0.foodName == "Yesterday" })
    }

    // MARK: - FoodLog: getDailyTotals

    func test_getDailyTotals_aggregatesCorrectly() throws {
        let today = AppDatabase.todayString()
        let n1: NutritionDict = ["protein_g": 30, "carbs_g": 40, "fat_g": 10]
        let n2: NutritionDict = ["protein_g": 20, "carbs_g": 60, "fat_g": 20]
        try db.saveLog(foodName: "food1", quantityStr: "1", nutrition: n1, source: "usda")
        try db.saveLog(foodName: "food2", quantityStr: "1", nutrition: n2, source: "usda")

        let totals = try db.getDailyTotals(days: 1)
        XCTAssertEqual(totals.count, 1)
        XCTAssertEqual(totals[0].date, today)
        XCTAssertEqual(totals[0].proteinG, 50, accuracy: 0.01)
        XCTAssertEqual(totals[0].carbsG, 100, accuracy: 0.01)
        XCTAssertEqual(totals[0].fatG, 30, accuracy: 0.01)
        // calories = (4*30+4*40+9*10) + (4*20+4*60+9*20) = 370 + 500 = 870... let me verify
        // n1: 4*30+4*40+9*10 = 120+160+90 = 370
        // n2: 4*20+4*60+9*20 = 80+240+180 = 500
        XCTAssertEqual(totals[0].calories, 870, accuracy: 0.01)
    }

    func test_getDailyTotals_excludesChildEntries() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        let parent = try db.saveLog(foodName: "parent", quantityStr: "1", nutrition: n, source: "usda")
        try db.saveLog(foodName: "child", quantityStr: "1", nutrition: n, source: "usda", parentId: parent.id)

        let totals = try db.getDailyTotals(days: 1)
        // only parent's calories count: 4*10+4*10+9*5 = 40+40+45 = 125
        XCTAssertEqual(totals[0].calories, 125, accuracy: 0.01)
    }

    // MARK: - FoodLog: getLastLogIds

    func test_getLastLogIds_returnsIdsWithinTwoSecondWindow() throws {
        let n: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 5]
        let a = try db.saveLog(foodName: "item1", quantityStr: "1", nutrition: n, source: "usda")
        let b = try db.saveLog(foodName: "item2", quantityStr: "1", nutrition: n, source: "usda")

        let ids = try db.getLastLogIds()
        XCTAssertTrue(ids.contains(a.id!))
        XCTAssertTrue(ids.contains(b.id!))
    }

    // MARK: - NutritionCache

    func test_nutritionCache_roundTrip() throws {
        let nutrition: NutritionDict = ["calories": 185, "protein_g": 35, "carbs_g": 0,
                                         "fat_g": 4, "fiber_g": 0, "sodium_mg": 74]
        db.saveNutritionCache(foodName: "chicken breast", quantity: 4, unit: "oz",
                               nutrition: nutrition, source: "usda")

        let result = try db.getNutritionCache(foodName: "chicken breast", quantity: 4, unit: "oz")
        XCTAssertNotNil(result)
        XCTAssertEqual(result!.0["protein_g"], 35)
        XCTAssertEqual(result!.0["fat_g"], 4)
    }

    func test_nutritionCache_lowercasesKeyOnSaveAndLookup() throws {
        let nutrition: NutritionDict = ["calories": 70, "protein_g": 6, "carbs_g": 0,
                                         "fat_g": 5, "fiber_g": 0, "sodium_mg": 70]
        db.saveNutritionCache(foodName: "CHICKEN BREAST", quantity: 4, unit: "OZ",
                               nutrition: nutrition, source: "usda")

        // Should find it with any casing
        let result = try db.getNutritionCache(foodName: "chicken breast", quantity: 4, unit: "oz")
        XCTAssertNotNil(result)
    }

    func test_nutritionCache_normalizesPunctuationOnSaveAndLookup() throws {
        let nutrition: NutritionDict = ["calories": 70, "protein_g": 6, "carbs_g": 0,
                                         "fat_g": 5, "fiber_g": 0, "sodium_mg": 70]
        db.saveNutritionCache(foodName: "Trader Joe's Greek Yogurt", quantity: 1, unit: "cup",
                               nutrition: nutrition, source: "openfoodfacts")

        let result = try db.getNutritionCache(foodName: "trader joes greek yogurt", quantity: 1, unit: "cup")
        XCTAssertNotNil(result)
    }

    func test_nutritionCache_miss_returnsNil() throws {
        let result = try db.getNutritionCache(foodName: "nonexistent food", quantity: 1, unit: "cup")
        XCTAssertNil(result)
    }

    func test_deleteNutritionCacheByNames_removesMatchingEntries() throws {
        let n: NutritionDict = ["calories": 100, "protein_g": 5, "carbs_g": 20, "fat_g": 1]
        db.saveNutritionCache(foodName: "Chicken Breast", quantity: 4, unit: "oz", nutrition: n, source: "usda")
        db.saveNutritionCache(foodName: "Rice", quantity: 1, unit: "cup", nutrition: n, source: "usda")
        db.saveNutritionCache(foodName: "Broccoli", quantity: 1, unit: "cup", nutrition: n, source: "usda")

        let count = try db.deleteNutritionCacheByNames(["chicken breast", "rice"])
        XCTAssertEqual(count, 2)
        XCTAssertEqual(try db.getAllNutritionCache().count, 1)
        XCTAssertEqual(try db.getAllNutritionCache().first?.foodName, "broccoli")
    }

    func test_deleteNutritionCacheByNames_normalizesCase() throws {
        let n: NutritionDict = ["calories": 100, "protein_g": 5, "carbs_g": 20, "fat_g": 1]
        db.saveNutritionCache(foodName: "APPLE", quantity: 1, unit: "medium", nutrition: n, source: "usda")

        let count = try db.deleteNutritionCacheByNames(["Apple"])
        XCTAssertEqual(count, 1)
    }

    func test_deleteNutritionCacheByNames_noMatch_returnsZero() throws {
        let n: NutritionDict = ["calories": 100, "protein_g": 5, "carbs_g": 20, "fat_g": 1]
        db.saveNutritionCache(foodName: "banana", quantity: 1, unit: "medium", nutrition: n, source: "usda")

        let count = try db.deleteNutritionCacheByNames(["orange"])
        XCTAssertEqual(count, 0)
        XCTAssertEqual(try db.getAllNutritionCache().count, 1)
    }

    func test_nutritionCache_duplicateInsert_doesNotThrow() throws {
        let nutrition: NutritionDict = ["calories": 100, "protein_g": 5, "carbs_g": 20,
                                         "fat_g": 1, "fiber_g": 0, "sodium_mg": 0]
        db.saveNutritionCache(foodName: "apple", quantity: 1, unit: "medium",
                               nutrition: nutrition, source: "usda")
        // Second insert with same key should not crash
        XCTAssertNoThrow(
            db.saveNutritionCache(foodName: "apple", quantity: 1, unit: "medium",
                                   nutrition: nutrition, source: "usda")
        )
    }

    func test_updateNutritionCache_updatesExactKeyInPlace() throws {
        db.saveNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 0.5,
            unit: "lb",
            nutrition: ["calories": 220, "protein_g": 60, "carbs_g": 0, "fat_g": 2],
            source: "llm_estimate"
        )

        let updated = try db.updateNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 0.5,
            unit: "lb",
            nutrition: ["calories": 236.5, "protein_g": 52, "carbs_g": 0, "fat_g": 2.5],
            source: "label"
        )

        XCTAssertTrue(updated)
        let entries = try db.getAllNutritionCache()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(try XCTUnwrap(entries[0].proteinG), 52, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(entries[0].fatG), 2.5, accuracy: 0.01)
        XCTAssertEqual(entries[0].source, "label")
    }

    func test_updateNutritionCache_requiresExactKeyMatch() throws {
        db.saveNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 0.5,
            unit: "lb",
            nutrition: ["calories": 220, "protein_g": 60, "carbs_g": 0, "fat_g": 2],
            source: "llm_estimate"
        )

        let updated = try db.updateNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 1.0,
            unit: "lb",
            nutrition: ["calories": 236.5, "protein_g": 52, "carbs_g": 0, "fat_g": 2.5],
            source: "label"
        )

        XCTAssertFalse(updated)
        let entries = try db.getAllNutritionCache()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(try XCTUnwrap(entries[0].proteinG), 60, accuracy: 0.01)
    }

    // MARK: - ConversationMessage

    func test_saveMessage_roundTrip() throws {
        try db.saveMessage(role: "user", content: "I had eggs for breakfast")
        try db.saveMessage(role: "assistant", content: "Logged 2 eggs.")

        let messages = try db.getRecentMessages(limit: 10)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].role, "user")
        XCTAssertEqual(messages[1].role, "assistant")
    }

    func test_getRecentMessages_returnsChronologicalOrder() throws {
        for i in 1...5 {
            try db.saveMessage(role: "user", content: "message \(i)")
        }
        let messages = try db.getRecentMessages(limit: 10)
        for i in 0..<messages.count - 1 {
            XCTAssertLessThanOrEqual(messages[i].createdAt, messages[i+1].createdAt)
        }
    }

    func test_getRecentMessages_respectsLimit() throws {
        for i in 1...10 {
            try db.saveMessage(role: "user", content: "msg \(i)")
        }
        let messages = try db.getRecentMessages(limit: 5)
        XCTAssertEqual(messages.count, 5)
    }

    func test_countUnsummarized_allMessagesWhenNoSummary() throws {
        for i in 1...5 {
            try db.saveMessage(role: "user", content: "msg \(i)")
        }
        let count = try db.countUnsummarized()
        XCTAssertEqual(count, 5)
    }

    func test_countUnsummarized_onlyCountsAfterLastSummary() throws {
        // Save some messages, then save a summary, then save more messages
        for _ in 1...3 {
            try db.saveMessage(role: "user", content: "old message")
        }
        let periodStart = Date().addingTimeInterval(-10)
        let periodEnd = Date()
        try db.saveSummary(periodStart: periodStart, periodEnd: periodEnd, summary: "summary text")

        // Small delay to ensure new messages have later timestamps
        try db.saveMessage(role: "user", content: "new message 1")
        try db.saveMessage(role: "user", content: "new message 2")

        let count = try db.countUnsummarized()
        XCTAssertEqual(count, 2)
    }

    func test_deleteMessage_removesOnlyTargetRowByID() throws {
        let first = try db.saveMessage(role: "user", content: "duplicate")
        _ = try db.saveMessage(role: "user", content: "duplicate")

        try db.deleteMessage(id: try XCTUnwrap(first.id))

        let messages = try db.getRecentMessages(limit: 10)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].content, "duplicate")
    }

    func test_getRecentDisplayMessages_compactsVerboseAssistantTranscripts() throws {
        try db.saveMessage(
            role: "assistant",
            content: """
            TOOL: correct_nutrition {"calories":400}
            Updated to 400 kcal.

            [DB] WARNING: write on main thread
            """,
            actionType: "correct_nutrition"
        )
        try db.saveMessage(role: "user", content: "Yesterday looked off.")

        let messages = try db.getRecentDisplayMessages(limit: 10)

        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].text, "Updated nutrition entries.")
        XCTAssertFalse(messages[0].isPreview)
        XCTAssertFalse(messages[0].canLoadFullContent)
        XCTAssertEqual(messages[1].text, "Yesterday looked off.")
    }

    func test_getRecentDisplayMessages_truncatesLongPlainAssistantMessages() throws {
        let longText = String(repeating: "A", count: 500)
        try db.saveMessage(role: "assistant", content: longText)

        let message = try XCTUnwrap(db.getRecentDisplayMessages(limit: 1).first)

        XCTAssertLessThanOrEqual(message.text.count, 280)
        XCTAssertTrue(message.text.hasSuffix("…"))
        XCTAssertTrue(message.isPreview)
        XCTAssertTrue(message.canLoadFullContent)
    }

    func test_getConversationMessages_returnsFullStoredContentForPreviewableRows() throws {
        let longText = String(repeating: "A", count: 500)
        let saved = try db.saveMessage(role: "assistant", content: longText)

        let preview = try XCTUnwrap(db.getRecentDisplayMessages(limit: 1).first)
        XCTAssertTrue(preview.isPreview)

        let full = try XCTUnwrap(db.getConversationMessages(ids: [try XCTUnwrap(saved.id)]).first)
        XCTAssertEqual(full.content, longText)
    }

    func test_getRecentModelMessages_compactsVerboseAssistantTranscripts() throws {
        try db.saveMessage(
            role: "assistant",
            content: """
            TOOL: query_data {"type":"food_items"}
            Reviewed yesterday's meals and found the missing entry.
            """,
            actionType: "query_data"
        )

        let message = try XCTUnwrap(db.getRecentModelMessages(limit: 1).first)
        XCTAssertEqual(message.content, "Reviewed historical nutrition data.")
    }

    func test_getRecentModelMessages_compactsAssistantToolRepliesEvenWithoutTranscriptMarkers() throws {
        try db.saveMessage(
            role: "assistant",
            content: """
            Turkey pasta (2 items) — 620 kcal
              1 cup zucchini: 20 kcal

            Today: 2100 kcal | P180 C190 F70
            """,
            actionType: "log_food"
        )

        let message = try XCTUnwrap(db.getRecentModelMessages(limit: 1).first)
        XCTAssertEqual(message.content, "Logged food items.")
    }

    func test_getUnsummarizedModelMessages_compactsVerboseAssistantTranscripts() throws {
        try db.saveMessage(
            role: "assistant",
            content: """
            TOOL: query_data {"type":"food_items"}
            Reviewed historical nutrition data.
            """,
            actionType: "query_data"
        )

        let message = try XCTUnwrap(db.getUnsummarizedModelMessages(limit: 1).first)
        XCTAssertEqual(message.content, "Reviewed historical nutrition data.")
    }

    // MARK: - Composite queries

    func test_queryFoodItems_includesCompositeChildren() throws {
        let parentNutrition: NutritionDict = ["protein_g": 20, "carbs_g": 30, "fat_g": 10]
        let tortillaNutrition: NutritionDict = ["protein_g": 8, "carbs_g": 45, "fat_g": 8]
        let steakNutrition: NutritionDict = ["protein_g": 35, "carbs_g": 0, "fat_g": 12]

        let parent = try db.saveLog(
            foodName: "Gas Station Super Burrito",
            quantityStr: "7 items",
            mealTime: "dinner",
            nutrition: parentNutrition,
            source: NutritionSource.composite.rawValue,
            date: "2026-03-14"
        )
        try db.saveLog(
            foodName: "flour tortilla, large",
            quantityStr: "1 serving",
            mealTime: "dinner",
            nutrition: tortillaNutrition,
            source: NutritionSource.usda.rawValue,
            date: "2026-03-14",
            parentId: parent.id
        )
        try db.saveLog(
            foodName: "steak (carne asada)",
            quantityStr: "6 oz",
            mealTime: "dinner",
            nutrition: steakNutrition,
            source: NutritionSource.usda.rawValue,
            date: "2026-03-14",
            parentId: parent.id
        )

        let output = QueryExecutor.run(params: ["type": "food_items", "date": "2026-03-14"], db: db)
        XCTAssertTrue(output.contains("7 items Gas Station Super Burrito"))
        XCTAssertTrue(output.contains("- 1 serving Flour Tortilla, Large"))
        XCTAssertTrue(output.contains("- 6 oz Steak (Carne Asada)"))
    }

    func test_updateParentMacros_rollsUpCorrectedChildren() throws {
        let parentNutrition: NutritionDict = ["protein_g": 10, "carbs_g": 10, "fat_g": 10]
        let childNutrition: NutritionDict = ["protein_g": 10, "carbs_g": 20, "fat_g": 5]

        let parent = try db.saveLog(
            foodName: "Burrito",
            quantityStr: "2 items",
            mealTime: "dinner",
            nutrition: parentNutrition,
            source: NutritionSource.composite.rawValue,
            date: "2026-03-14"
        )
        let child = try db.saveLog(
            foodName: "Rice",
            quantityStr: "0.5 cup",
            mealTime: "dinner",
            nutrition: childNutrition,
            source: NutritionSource.usda.rawValue,
            date: "2026-03-14",
            parentId: parent.id
        )

        try db.setLogMacros(ids: [child.id!], protein: 12, carbs: 25, fat: 6, alcohol: nil)
        try db.updateParentMacros(parentId: parent.id!)

        let updatedParent = try db.getLogs(ids: [parent.id!]).first!
        XCTAssertEqual(updatedParent.proteinG!, 12, accuracy: 0.01)
        XCTAssertEqual(updatedParent.carbsG!, 25, accuracy: 0.01)
        XCTAssertEqual(updatedParent.fatG!, 6, accuracy: 0.01)
    }

    // MARK: - WorkoutLog

    func test_saveWorkout_roundTrip() throws {
        try db.saveWorkout(description: "5k run", durationMin: 28, caloriesBurned: 300)
        let workouts = try db.getRecentWorkouts(days: 1)
        XCTAssertEqual(workouts.count, 1)
        XCTAssertEqual(workouts[0].description, "5k run")
        XCTAssertEqual(workouts[0].durationMin, 28)
        XCTAssertEqual(workouts[0].caloriesBurned, 300)
    }

    func test_saveWorkout_optionalFieldsAreNil() throws {
        try db.saveWorkout(description: "yoga")
        let workouts = try db.getRecentWorkouts(days: 1)
        XCTAssertNil(workouts[0].durationMin)
        XCTAssertNil(workouts[0].caloriesBurned)
    }

    func test_getRecentWorkouts_dateRangeFilter() throws {
        try db.saveWorkout(description: "recent workout")
        try db.saveWorkout(description: "old workout", date: "2020-01-01")

        let workouts = try db.getRecentWorkouts(days: 7)
        XCTAssertEqual(workouts.count, 1)
        XCTAssertEqual(workouts[0].description, "recent workout")
    }
}
