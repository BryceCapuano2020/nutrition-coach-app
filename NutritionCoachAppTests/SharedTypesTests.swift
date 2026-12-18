import XCTest
@testable import NutritionCoachApp

final class SharedTypesTests: XCTestCase {
    actor EventStore {
        private var events: [(ClientEventType, [String: String])] = []

        func append(_ event: (ClientEventType, [String: String])) {
            events.append(event)
        }

        func snapshot() -> [(ClientEventType, [String: String])] {
            events
        }
    }

    override func tearDown() {
        BackendService._testClientEventSink = nil
        super.tearDown()
    }

    // MARK: - NutritionSource

    func test_nutritionSource_rawValueRoundTrip() {
        XCTAssertEqual(NutritionSource(rawValue: "usda"), .usda)
        XCTAssertEqual(NutritionSource(rawValue: "openfoodfacts"), .openFoodFacts)
        XCTAssertEqual(NutritionSource(rawValue: "llm_estimate"), .llmEstimate)
        XCTAssertEqual(NutritionSource(rawValue: "cache"), .cache)
        XCTAssertEqual(NutritionSource(rawValue: "label"), .label)
        XCTAssertEqual(NutritionSource(rawValue: "composite"), .composite)
        XCTAssertEqual(NutritionSource(rawValue: "error"), .error)
    }

    func test_nutritionSource_unknownString_returnsNil() {
        XCTAssertNil(NutritionSource(rawValue: "off"))   // old buggy value
        XCTAssertNil(NutritionSource(rawValue: "unknown"))
    }

    // MARK: - MealTime

    func test_mealTime_orderedContainsAllCases() {
        XCTAssertEqual(Set(MealTime.ordered), Set(MealTime.allCases))
    }

    func test_mealTime_orderedSequence() {
        XCTAssertEqual(MealTime.ordered, [.breakfast, .lunch, .snacks, .dinner])
    }

    func test_mealTime_rawValues() {
        XCTAssertEqual(MealTime.breakfast.rawValue, "breakfast")
        XCTAssertEqual(MealTime.lunch.rawValue, "lunch")
        XCTAssertEqual(MealTime.snacks.rawValue, "snacks")
        XCTAssertEqual(MealTime.dinner.rawValue, "dinner")
    }

    // MARK: - Food flow telemetry

    @MainActor
    func test_describeFlowSession_reportsSingleHandoffWithDescribeTracing() async {
        let store = EventStore()
        BackendService._testClientEventSink = { type, metadata in
            await store.append((type, metadata))
        }

        let session = DescribeFlowSession(entryMode: .text)
        var metrics = FoodFlowMetrics()
        metrics.parseItemCount = 1
        metrics.recordResolvedSource(NutritionSource.llmEstimate.rawValue)
        metrics.handoffItemCount = 1
        session.updateMetrics(metrics)

        let task = session.reportTerminalIfNeeded(outcome: .handoffSingle, requestOutcome: .success)
        await task?.value
        let captured = await store.snapshot()

        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured.first?.0, .foodPipelineSummary)
        XCTAssertEqual(captured.first?.1["flow_origin"], "describe")
        XCTAssertEqual(captured.first?.1["entry_mode"], "text")
        XCTAssertEqual(captured.first?.1["terminal_outcome"], "handoff_single")
        XCTAssertEqual(captured.first?.1["request_role"], "describe")
        XCTAssertEqual(captured.first?.1["request_kind"], "food_describe")
        XCTAssertEqual(captured.first?.1["prompt_mode"], "describe_text")
        XCTAssertEqual(captured.first?.1["parse_item_count"], "1")
        XCTAssertEqual(captured.first?.1["resolved_item_count"], "1")
        XCTAssertEqual(captured.first?.1["handoff_item_count"], "1")
        XCTAssertNotNil(captured.first?.1["turn_id"])
    }

    @MainActor
    func test_describeFlowSession_cancelReviewReportsOnce() async {
        let store = EventStore()
        BackendService._testClientEventSink = { type, metadata in
            await store.append((type, metadata))
        }

        let session = DescribeFlowSession(entryMode: .image)
        var metrics = FoodFlowMetrics()
        metrics.parseItemCount = 2
        metrics.recordResolvedSource(NutritionSource.cache.rawValue)
        metrics.recordResolvedSource(NutritionSource.llmEstimate.rawValue)
        session.updateMetrics(metrics)

        let first = session.reportTerminalIfNeeded(outcome: .cancelReview, requestOutcome: .cancelled)
        let second = session.reportTerminalIfNeeded(outcome: .cancelReview, requestOutcome: .cancelled)
        await first?.value
        await second?.value
        let captured = await store.snapshot()

        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured.first?.1["entry_mode"], "image")
        XCTAssertEqual(captured.first?.1["prompt_mode"], "describe_image")
        XCTAssertEqual(captured.first?.1["terminal_outcome"], "cancel_review")
        XCTAssertEqual(captured.first?.1["request_outcome"], "cancelled")
    }

    // MARK: - NutritionConstants.computeCalories

    func test_computeCalories_basicMacros() {
        // 4*30 + 4*50 + 9*20 = 120 + 200 + 180 = 500
        XCTAssertEqual(NutritionConstants.computeCalories(proteinG: 30, carbsG: 50, fatG: 20), 500)
    }

    func test_computeCalories_withAlcohol() {
        // 4*0 + 4*0 + 9*0 + 7*14 = 98
        XCTAssertEqual(NutritionConstants.computeCalories(proteinG: 0, carbsG: 0, fatG: 0, alcoholG: 14), 98)
    }

    func test_computeCalories_allZero() {
        XCTAssertEqual(NutritionConstants.computeCalories(proteinG: 0, carbsG: 0, fatG: 0), 0)
    }

    func test_computeCalories_alcoholDefaultsToZero() {
        let withZeroAlcohol = NutritionConstants.computeCalories(proteinG: 10, carbsG: 10, fatG: 10, alcoholG: 0)
        let withoutAlcohol = NutritionConstants.computeCalories(proteinG: 10, carbsG: 10, fatG: 10)
        XCTAssertEqual(withZeroAlcohol, withoutAlcohol)
    }

    // MARK: - NutritionConstants.unitGrams

    func test_unitGrams_coreUnitsPresent() {
        XCTAssertEqual(NutritionConstants.unitGrams["g"], 1.0)
        XCTAssertEqual(NutritionConstants.unitGrams["oz"], 28.35)
        XCTAssertEqual(NutritionConstants.unitGrams["tbsp"], 15.0)
        XCTAssertEqual(NutritionConstants.unitGrams["tsp"], 5.0)
    }

    // MARK: - DateHelpers.weekdayIndex

    func test_weekdayIndex_mondayIsZero() {
        var comps = DateComponents(); comps.weekday = 2 // Monday
        let monday = Calendar.current.nextDate(after: Date(), matching: comps, matchingPolicy: .nextTime)!
        XCTAssertEqual(DateHelpers.weekdayIndex(from: monday), 0)
    }

    func test_weekdayIndex_sundayIsSix() {
        var comps = DateComponents(); comps.weekday = 1 // Sunday
        let sunday = Calendar.current.nextDate(after: Date(), matching: comps, matchingPolicy: .nextTime)!
        XCTAssertEqual(DateHelpers.weekdayIndex(from: sunday), 6)
    }

    func test_weekdayIndex_saturdayIsFive() {
        var comps = DateComponents(); comps.weekday = 7 // Saturday
        let saturday = Calendar.current.nextDate(after: Date(), matching: comps, matchingPolicy: .nextTime)!
        XCTAssertEqual(DateHelpers.weekdayIndex(from: saturday), 5)
    }

    func test_weekdayIndex_dateString() {
        // 2024-01-01 was a Monday
        XCTAssertEqual(DateHelpers.weekdayIndex(from: "2024-01-01"), 0)
        // 2024-01-07 was a Sunday
        XCTAssertEqual(DateHelpers.weekdayIndex(from: "2024-01-07"), 6)
    }

    func test_weekdayIndex_alwaysInRange() {
        let result = DateHelpers.weekdayIndex(from: Date())
        XCTAssertGreaterThanOrEqual(result, 0)
        XCTAssertLessThanOrEqual(result, 6)
    }
}
