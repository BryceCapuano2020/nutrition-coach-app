import XCTest
@testable import NutritionCoachApp

final class FoodLoggerTests: XCTestCase {

    var db: AppDatabase!

    override func setUpWithError() throws {
        db = try AppDatabase.makeInMemory()
    }

    // MARK: - inferMealTime

    func test_mealTimeForHour() {
        XCTAssertEqual(FoodLogger.mealTimeForHour(8), "breakfast")
        XCTAssertEqual(FoodLogger.mealTimeForHour(12), "lunch")
        XCTAssertEqual(FoodLogger.mealTimeForHour(15), "snacks")
        XCTAssertEqual(FoodLogger.mealTimeForHour(19), "dinner")
    }

    // MARK: - macroWarnings

    func test_macroWarnings_noLogs_returnsEmpty() throws {
        let result = FoodLogger.macroWarnings(logs: [], targets: (2500, 175, 250, 80))
        XCTAssertEqual(result, "")
    }

    func test_macroWarnings_caloriesOverTarget_returnsWarning() throws {
        // protein=200g, carbs=200g, fat=100g → 4*200+4*200+9*100 = 2500 kcal, target = 2000
        // 2500 > 2000 * 1.05 = 2100 → over-calorie warning
        let n: NutritionDict = ["protein_g": 200, "carbs_g": 200, "fat_g": 100]
        let log = try db.saveLog(foodName: "big meal", quantityStr: "1 serving", nutrition: n, source: "usda")
        let result = FoodLogger.macroWarnings(logs: [log], targets: (2000, 175, 250, 80))
        XCTAssertTrue(result.contains("Over calorie target"), "Expected over-calorie warning, got: \(result)")
    }

    func test_macroWarnings_nilTargets_returnsEmpty() throws {
        let n: NutritionDict = ["protein_g": 200, "carbs_g": 200, "fat_g": 100]
        let log = try db.saveLog(foodName: "big meal", quantityStr: "1 serving", nutrition: n, source: "usda")
        XCTAssertEqual(FoodLogger.macroWarnings(logs: [log], targets: nil), "")
    }

    // MARK: - fmtTotals

    func test_fmtTotals_emptyLogs_returnsBlank() {
        XCTAssertEqual(FoodLogger.fmtTotals([]), "")
    }

    func test_fmtTotals_singleItem() throws {
        // protein=30g, carbs=50g, fat=20g → 4*30+4*50+9*20 = 500 kcal
        let n: NutritionDict = ["protein_g": 30, "carbs_g": 50, "fat_g": 20]
        let log = try db.saveLog(foodName: "chicken and rice", quantityStr: "1 serving", nutrition: n, source: "usda")
        let result = FoodLogger.fmtTotals([log])
        XCTAssertTrue(result.contains("500"), "Expected 500 kcal in: \(result)")
        XCTAssertTrue(result.contains("30.0"), "Expected 30g protein in: \(result)")
        XCTAssertTrue(result.contains("50.0"), "Expected 50g carbs in: \(result)")
        XCTAssertTrue(result.contains("20.0"), "Expected 20g fat in: \(result)")
    }

    func test_fmtTotals_includesAlcohol() throws {
        let n: NutritionDict = ["protein_g": 0, "carbs_g": 0, "fat_g": 0, "alcohol_g": 14]
        let log = try db.saveLog(foodName: "beer", quantityStr: "1 can", nutrition: n, source: "usda")
        let result = FoodLogger.fmtTotals([log])
        XCTAssertTrue(result.contains("| A"), "Expected alcohol section in: \(result)")
    }

    // MARK: - mealVisualSummary

    func test_mealVisualSummary_rollsUpTotalsAndNormalizesDayShare() {
        let logs = [
            makeLog(
                calories: 360,
                protein: 30,
                carbs: 20,
                fat: 10,
                alcohol: 10
            ),
            makeLog(
                calories: 260,
                protein: 10,
                carbs: 10,
                fat: 20
            ),
        ]

        let summary = FoodLogger.mealVisualSummary(
            items: logs,
            dayCalories: 1240
        )

        XCTAssertEqual(summary.totalCalories, 620)
        XCTAssertEqual(summary.proteinG, 40)
        XCTAssertEqual(summary.carbsG, 30)
        XCTAssertEqual(summary.fatG, 30)
        XCTAssertEqual(summary.alcoholG, 10)
        XCTAssertEqual(summary.dayShare, 0.5, accuracy: 0.0001)
        XCTAssertEqual(summary.daySharePercent, 50)
        XCTAssertEqual(summary.macroSegments.map(\.kind), [.protein, .carbs, .fat, .alcohol])
        XCTAssertEqual(summary.macroSegments[0].energyFraction, 160.0 / 620.0, accuracy: 0.0001)
        XCTAssertEqual(summary.macroSegments[1].energyFraction, 120.0 / 620.0, accuracy: 0.0001)
        XCTAssertEqual(summary.macroSegments[2].energyFraction, 270.0 / 620.0, accuracy: 0.0001)
        XCTAssertEqual(summary.macroSegments[3].energyFraction, 70.0 / 620.0, accuracy: 0.0001)
    }

    func test_mealVisualSummary_roundsMacroTotals() {
        let summary = FoodLogger.mealVisualSummary(
            items: [
                makeLog(
                    calories: 301.2,
                    protein: 24.6,
                    carbs: 18.7,
                    fat: 9.3
                ),
                makeLog(
                    calories: 98.8,
                    protein: 5.3,
                    carbs: 11.2,
                    fat: 4.7
                )
            ],
            dayCalories: 800
        )

        XCTAssertEqual(summary.totalCalories, 400)
        XCTAssertEqual(summary.proteinG, 30)
        XCTAssertEqual(summary.carbsG, 30)
        XCTAssertEqual(summary.fatG, 14)
    }

    func test_mealVisualSummary_omitsAlcoholSegmentWhenAlcoholIsZero() {
        let summary = FoodLogger.mealVisualSummary(
            items: [
                makeLog(
                    calories: 320,
                    protein: 25,
                    carbs: 30,
                    fat: 11
                )
            ],
            dayCalories: 640
        )

        XCTAssertEqual(summary.alcoholG, 0)
        XCTAssertEqual(summary.macroSegments.map(\.kind), [.protein, .carbs, .fat])
    }

    private func makeLog(
        calories: Double,
        protein: Double,
        carbs: Double,
        fat: Double,
        alcohol: Double = 0
    ) -> FoodLog {
        FoodLog(
            id: nil,
            date: "2026-03-23",
            mealTime: "breakfast",
            rawText: nil,
            foodName: "Test Meal",
            quantityStr: "1 serving",
            calories: calories,
            proteinG: protein,
            carbsG: carbs,
            fatG: fat,
            alcoholG: alcohol,
            fiberG: nil,
            sodiumMg: nil,
            caffeineMg: nil,
            source: NutritionSource.usda.rawValue,
            parentId: nil,
            isFavorite: false,
            createdAt: Date()
        )
    }
}
