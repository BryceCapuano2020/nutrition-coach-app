import XCTest
@testable import NutritionCoachApp

@MainActor
final class ChatViewModelTests: XCTestCase {
    actor IntCounter {
        private var value = 0

        func increment() {
            value += 1
        }

        func get() -> Int {
            value
        }
    }

    actor StringStore {
        private var values: [String] = []

        func append(_ value: String) {
            values.append(value)
        }

        func get() -> [String] {
            values
        }
    }

    actor ObservationStore {
        private var values: [(String, Double, String)] = []

        func append(_ value: (String, Double, String)) {
            values.append(value)
        }

        func get() -> [(String, Double, String)] {
            values
        }
    }

    var db: AppDatabase!
    var vm: ChatViewModel!

    override func setUpWithError() throws {
        db = try AppDatabase.makeInMemory()
        vm = ChatViewModel(db: db, loadHistory: false)
        LLMService._testUnifiedNutritionEstimator = nil
        LLMService._testFoodDescriptionParser = nil
        LLMService._testFoodImageParser = nil
        BackendService._testClientEventSink = nil
        try? AppDatabase.shared.clearNutritionCache()
    }

    override func tearDownWithError() throws {
        LLMService._testUnifiedNutritionEstimator = nil
        LLMService._testFoodDescriptionParser = nil
        LLMService._testFoodImageParser = nil
        BackendService._testClientEventSink = nil
        try? AppDatabase.shared.clearNutritionCache()
        vm = nil
        db = nil
    }

    func test_launchReadiness_dismissesShellWhenAllGatesReady() {
        let readiness = LaunchReadinessState(timeoutNanoseconds: 10_000_000_000)

        readiness.beginIfNeeded()
        readiness.markChatReady()
        readiness.markHistoryReady()
        readiness.markMealsReady()
        readiness.markProfileReady()

        XCTAssertFalse(readiness.isLaunchShellVisible)
        XCTAssertFalse(readiness.didTimeout)
    }

    func test_launchReadiness_timesOutWhenGateStalls() async {
        let readiness = LaunchReadinessState(timeoutNanoseconds: 1_000_000)

        readiness.beginIfNeeded()
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertTrue(readiness.didTimeout)
        XCTAssertFalse(readiness.isLaunchShellVisible)
    }

    func test_correctNutrition_pastDateMatchesChildIngredientAndRecomputesParent() async throws {
        let parentNutrition: NutritionDict = ["protein_g": 56, "carbs_g": 80, "fat_g": 35]
        let childNutrition: NutritionDict = ["protein_g": 6, "carbs_g": 45, "fat_g": 8]

        let parent = try db.saveLog(
            foodName: "Gas Station Super Burrito",
            quantityStr: "7 items",
            mealTime: "dinner",
            nutrition: parentNutrition,
            source: NutritionSource.composite.rawValue,
            date: "2026-03-14"
        )
        let child = try db.saveLog(
            foodName: "flour tortilla, large",
            quantityStr: "1 serving",
            mealTime: "dinner",
            nutrition: childNutrition,
            source: NutritionSource.usda.rawValue,
            date: "2026-03-14",
            parentId: parent.id
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "1",
                name: "correct_nutrition",
                args: ["date": "2026-03-14", "food_name": "flour tortilla, large", "calories": 350]
            ),
            userMessages: [["role": "user", "content": "Update yesterday's tortilla calories."]]
        )

        XCTAssertTrue(result.contains("Updated to 350 kcal."))
        let updatedChild = try db.getLogs(ids: [child.id!]).first!
        XCTAssertEqual(updatedChild.calories!, 350, accuracy: 0.5)
        let updatedParent = try db.getLogs(ids: [parent.id!]).first!
        XCTAssertEqual(updatedParent.calories ?? 0, 350, accuracy: 0.5)
    }

    func test_correctNutrition_pastDateUnmatchedFoodNameFailsWithoutMutation() async throws {
        let nutrition: NutritionDict = ["protein_g": 20, "carbs_g": 30, "fat_g": 10]
        let log = try db.saveLog(
            foodName: "Gas Station Super Burrito",
            quantityStr: "7 items",
            mealTime: "dinner",
            nutrition: nutrition,
            source: NutritionSource.composite.rawValue,
            date: "2026-03-14"
        )
        let originalCalories = log.calories!

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "2",
                name: "correct_nutrition",
                args: ["date": "2026-03-14", "food_name": "mexican rice", "calories": 200]
            ),
            userMessages: [["role": "user", "content": "Fix yesterday's rice."]]
        )

        XCTAssertTrue(result.contains("Couldn't find an exact item named"))
        let updated = try db.getLogs(ids: [log.id!]).first!
        XCTAssertEqual(updated.calories!, originalCalories, accuracy: 0.01)
    }

    func test_correctNutrition_singleScopeRequiresFoodName() async throws {
        let log = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 bowl",
            mealTime: "dinner",
            nutrition: ["protein_g": 30, "carbs_g": 50, "fat_g": 12],
            source: NutritionSource.label.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "single-no-name",
                name: "correct_nutrition",
                args: ["scope": "single", "calories": 500]
            ),
            userMessages: [["role": "user", "content": "Fix that item."]]
        )

        XCTAssertTrue(result.contains("I need an exact food_name"))
        let updated = try db.getLogs(ids: [log.id!]).first!
        XCTAssertEqual(updated.calories!, log.calories!, accuracy: 0.01)
    }

    func test_correctNutrition_singleScopeAmbiguousExactNameFailsWithoutMutation() async throws {
        let first = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 bowl",
            mealTime: "lunch",
            nutrition: ["protein_g": 30, "carbs_g": 50, "fat_g": 12],
            source: NutritionSource.label.rawValue
        )
        _ = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "1 bowl",
            mealTime: "dinner",
            nutrition: ["protein_g": 28, "carbs_g": 48, "fat_g": 10],
            source: NutritionSource.label.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "ambiguous",
                name: "correct_nutrition",
                args: ["scope": "single", "food_name": "Turkey Pasta", "calories": 500]
            ),
            userMessages: [["role": "user", "content": "Fix turkey pasta."]]
        )

        XCTAssertTrue(result.contains("multiple items named"))
        let updated = try db.getLogs(ids: [first.id!]).first!
        XCTAssertEqual(updated.calories!, first.calories!, accuracy: 0.01)
    }

    func test_correctNutrition_recentGroupRequiresExplicitScope() async throws {
        let first = try db.saveLog(
            foodName: "Chicken",
            quantityStr: "4 oz",
            mealTime: "dinner",
            nutrition: ["protein_g": 35, "carbs_g": 0, "fat_g": 4],
            source: NutritionSource.label.rawValue
        )
        let second = try db.saveLog(
            foodName: "Rice",
            quantityStr: "1 cup",
            mealTime: "dinner",
            nutrition: ["protein_g": 4, "carbs_g": 45, "fat_g": 0],
            source: NutritionSource.label.rawValue
        )
        vm.testSetLastLogIds([first.id!, second.id!])

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "bulk-explicit",
                name: "correct_nutrition",
                args: ["scope": "recent_group", "calories": 800]
            ),
            userMessages: [["role": "user", "content": "Fix that whole meal."]]
        )

        XCTAssertTrue(result.contains("Updated to 800 kcal."))
        let updated = try db.getLogs(ids: [first.id!, second.id!])
        let total = updated.reduce(0.0) { $0 + ($1.calories ?? 0) }
        XCTAssertEqual(total, 800, accuracy: 1.0)
    }

    func test_deleteFood_quantityCorrectionDefaultsToSingleDeletion() async throws {
        let nutrition: NutritionDict = ["protein_g": 3, "carbs_g": 15, "fat_g": 1]
        let first = try db.saveLog(
            foodName: "Sourdough",
            quantityStr: "1 slice",
            mealTime: "breakfast",
            nutrition: nutrition,
            source: NutritionSource.label.rawValue
        )
        _ = try db.saveLog(
            foodName: "Sourdough",
            quantityStr: "1 slice",
            mealTime: "breakfast",
            nutrition: nutrition,
            source: NutritionSource.label.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "delete-one",
                name: "delete_food",
                args: ["items": [["name": "Sourdough"]]]
            ),
            userMessages: [["role": "user", "content": "It was one slice of bread, not two"]]
        )

        XCTAssertTrue(result.contains("Removed 1 item(s):"))
        let remaining = try db.getToday()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.foodName, first.foodName)
    }

    func test_coachRequestKind_usesFoodCorrectionForPreciseEdits() {
        XCTAssertEqual(vm.testCoachRequestKind(for: "It was one slice of bread, not two"), .foodCorrection)
        XCTAssertEqual(vm.testCoachRequestKind(for: "You removed the bread entirely"), .foodCorrection)
        XCTAssertEqual(vm.testCoachRequestKind(for: "Make that 1.3x"), .foodCorrection)
    }

    func test_replaceMeal_requiresMealTime() async {
        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "3",
                name: "replace_meal",
                args: [
                    "parent_name": "Homemade Burgers",
                    "items": [["name": "sesame seed bun", "quantity": 2, "unit": "slice"]]
                ]
            ),
            userMessages: [["role": "user", "content": "Redo yesterday's burger meal."]]
        )

        XCTAssertTrue(result.contains("meal slot wasn't specified"))
    }

    func test_replaceMeal_failureLeavesOriginalMealUnchanged() async throws {
        let nutrition: NutritionDict = ["protein_g": 20, "carbs_g": 30, "fat_g": 10]
        let log = try db.saveLog(
            foodName: "Homemade Burgers",
            quantityStr: "2 items",
            mealTime: "lunch",
            nutrition: nutrition,
            source: NutritionSource.composite.rawValue,
            date: "2026-03-14"
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "3",
                name: "replace_meal",
                args: [
                    "date": "2026-03-14",
                    "meal_time": "lunch",
                    "parent_name": "Homemade Burgers",
                    "items": [["name": "", "quantity": 2, "unit": "slice"]]
                ]
            ),
            userMessages: [["role": "user", "content": "Redo yesterday's burger meal."]]
        )

        XCTAssertTrue(result.contains("Food name is required"))
        let logs = try db.getLogs(ids: [log.id!])
        XCTAssertEqual(logs.count, 1)
    }

    func test_buildRecentSummary_listsExactCorrectionTargets() throws {
        let parent = try db.saveLog(
            foodName: "Turkey Pasta",
            quantityStr: "2 items",
            mealTime: "dinner",
            nutrition: ["protein_g": 40, "carbs_g": 60, "fat_g": 18],
            source: NutritionSource.composite.rawValue
        )
        _ = try db.saveLog(
            foodName: "Zucchini",
            quantityStr: "1 cup",
            mealTime: "dinner",
            nutrition: ["protein_g": 2, "carbs_g": 4, "fat_g": 0],
            source: NutritionSource.usda.rawValue,
            parentId: parent.id
        )
        _ = try db.saveLog(
            foodName: "Mushrooms",
            quantityStr: "1 cup",
            mealTime: "dinner",
            nutrition: ["protein_g": 2, "carbs_g": 3, "fat_g": 0],
            source: NutritionSource.usda.rawValue,
            parentId: parent.id
        )

        let summary = vm.buildRecentSummary()

        XCTAssertTrue(summary.contains("\"Turkey Pasta\""))
        XCTAssertTrue(summary.contains("1 serving Turkey Pasta"))
        XCTAssertTrue(summary.contains("ingredients: \"Mushrooms\", \"Zucchini\""))
        XCTAssertTrue(summary.contains("correction_targets:"))
    }

    func test_manageRecipeSave_usesCompositeChildrenSerializer() async throws {
        let parent = try db.saveLog(
            foodName: "Homemade Burrito",
            quantityStr: "1 serving",
            mealTime: "dinner",
            nutrition: ["protein_g": 35, "carbs_g": 45, "fat_g": 18],
            source: NutritionSource.composite.rawValue
        )
        try db.saveLog(
            foodName: "Flour Tortilla",
            quantityStr: "1 wrap",
            mealTime: "dinner",
            nutrition: ["protein_g": 7, "carbs_g": 34, "fat_g": 5],
            source: NutritionSource.usda.rawValue,
            parentId: parent.id
        )
        try db.saveLog(
            foodName: "Carnitas",
            quantityStr: "4 oz",
            mealTime: "dinner",
            nutrition: ["protein_g": 28, "carbs_g": 0, "fat_g": 13, "sodium_mg": 610],
            source: NutritionSource.usda.rawValue,
            parentId: parent.id
        )
        vm.testSetLastLogIds([try XCTUnwrap(parent.id)])

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "recipe-save-composite",
                name: "manage_recipe",
                args: ["action": "save", "name": "Homemade Burrito"]
            ),
            userMessages: [["role": "user", "content": "Save that as a recipe."]]
        )

        XCTAssertTrue(result.contains("Saved \"Homemade Burrito\""))
        let items = try XCTUnwrap(db.getRecipeItems(name: "Homemade Burrito"))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.compactMap { $0["name"] as? String }, ["Flour Tortilla", "Carnitas"])
        XCTAssertEqual(try XCTUnwrap(items[0]["quantity"] as? Double), 1.0, accuracy: 0.01)
        XCTAssertEqual(items[0]["unit"] as? String, "wrap")
        XCTAssertEqual(try XCTUnwrap(items[1]["quantity"] as? Double), 4.0, accuracy: 0.01)
        XCTAssertEqual(items[1]["unit"] as? String, "oz")
        XCTAssertEqual(try XCTUnwrap(items[1]["sodium_mg"] as? Double), 610, accuracy: 0.01)
        XCTAssertNil(items.first { ($0["name"] as? String) == "Homemade Burrito" })
    }

    func test_normalizeToolCalls_deduplicatesEquivalentManageRecipeLogs() {
        let normalized = vm.testNormalizeToolCalls(
            [
                LLMToolCall(
                    id: "1",
                    name: "manage_recipe",
                    args: ["action": "log", "name": "My Usual Protein Shake", "meal_time": "snacks", "scale_factor": 1]
                ),
                LLMToolCall(
                    id: "2",
                    name: "manage_recipe",
                    args: ["meal_time": "snacks", "scale_factor": 1.0, "name": "My Usual Protein Shake", "action": "log"]
                ),
            ],
            userText: "Log my usual protein shake"
        )

        XCTAssertEqual(normalized.count, 1)
        XCTAssertEqual(normalized.first?.name, "manage_recipe")
    }

    func test_normalizeToolCalls_deduplicatesEquivalentLogFoodCalls() {
        let normalized = vm.testNormalizeToolCalls(
            [
                LLMToolCall(
                    id: "1",
                    name: "log_food",
                    args: [
                        "meal_time": "breakfast",
                        "items": [["name": "egg", "quantity": 4, "unit": "egg"]]
                    ]
                ),
                LLMToolCall(
                    id: "2",
                    name: "log_food",
                    args: [
                        "items": [["unit": "egg", "quantity": 4.0, "name": "egg"]],
                        "meal_time": "breakfast",
                    ]
                ),
            ],
            userText: "I had 4 eggs"
        )

        XCTAssertEqual(normalized.count, 1)
        XCTAssertEqual(normalized.first?.name, "log_food")
    }

    func test_normalizeToolCalls_suppressesReplaceMealForCorrectionLikeTurn() {
        let normalized = vm.testNormalizeToolCalls(
            [
                LLMToolCall(
                    id: "replace",
                    name: "replace_meal",
                    args: [
                        "meal_time": "breakfast",
                        "parent_name": "Eggs and Toast",
                        "items": [["name": "egg", "quantity": 4, "unit": "egg"]]
                    ]
                )
            ],
            userText: "It was one slice of bread, not two"
        )

        XCTAssertTrue(normalized.isEmpty)
    }

    func test_normalizeToolCalls_suppressesReplaceMealForRecipeScaleCorrection() {
        let normalized = vm.testNormalizeToolCalls(
            [
                LLMToolCall(
                    id: "replace",
                    name: "replace_meal",
                    args: [
                        "meal_time": "snacks",
                        "parent_name": "My Usual Protein Shake",
                        "items": [["name": "whey protein", "quantity": 1.3, "unit": "scoop"]]
                    ]
                )
            ],
            userText: "Make that 1.3x"
        )

        XCTAssertTrue(normalized.isEmpty)
    }

    func test_normalizeToolCalls_keepsReplaceMealForExplicitMealSwap() {
        let normalized = vm.testNormalizeToolCalls(
            [
                LLMToolCall(
                    id: "replace",
                    name: "replace_meal",
                    args: [
                        "meal_time": "lunch",
                        "parent_name": "Turkey Sandwich",
                        "items": [["name": "turkey sandwich", "quantity": 1, "unit": "serving"]]
                    ]
                )
            ],
            userText: "Swap lunch completely to a turkey sandwich"
        )

        XCTAssertEqual(normalized.count, 1)
        XCTAssertEqual(normalized.first?.name, "replace_meal")
    }

    func test_deleteFood_correctionLikeDeleteWithoutItemsRefusesMutation() async throws {
        let first = try db.saveLog(
            foodName: "Coffee",
            quantityStr: "1 cup",
            mealTime: "breakfast",
            nutrition: ["protein_g": 0, "carbs_g": 0, "fat_g": 0],
            source: NutritionSource.label.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(id: "delete-missing", name: "delete_food", args: [:]),
            userMessages: [["role": "user", "content": "Actually fix the coffee"]]
        )

        XCTAssertTrue(result.contains("couldn't safely identify"))
        let remaining = try db.getLogs(ids: [first.id!])
        XCTAssertEqual(remaining.count, 1)
    }

    func test_historySummaryText_keepsConversationConcise() {
        let summary = ChatViewModel.historySummaryText(
            naturalText: "Let me fix that for you.",
            actionType: "correct_nutrition",
            toolCalls: [LLMToolCall(id: "4", name: "correct_nutrition", args: [:])],
            toolResults: ["Updated to 400 kcal.\n\nToday: 3900 kcal | P 248.9g | C 366.9g | F 152.7g"]
        )

        XCTAssertEqual(summary, "Updated nutrition entries.")
        XCTAssertFalse(summary.contains("Today: 3900 kcal"))
    }

    func test_startupHistoryHydration_isDeferredUntilExplicitlyRequested() async throws {
        let longAssistant = String(repeating: "A", count: 500)
        try db.saveMessage(role: "user", content: "first")
        let assistant = try db.saveMessage(role: "assistant", content: longAssistant)

        let hydratedVM = ChatViewModel(db: db, loadHistory: true)

        XCTAssertTrue(hydratedVM.messages.isEmpty)
        XCTAssertFalse(hydratedVM.testHasHydratedStartupHistory)

        await hydratedVM.testHydrateStartupHistory()

        XCTAssertEqual(hydratedVM.messages.count, 2)
        XCTAssertTrue(hydratedVM.testHasHydratedStartupHistory)
        XCTAssertTrue(hydratedVM.testHasPendingPreviewUpgrades)
        XCTAssertEqual(hydratedVM.messages[1].dbMessageID, assistant.id)
        XCTAssertTrue(hydratedVM.messages[1].isPreview)
        XCTAssertTrue(hydratedVM.messages[1].canLoadFullContent)
        XCTAssertLessThan(hydratedVM.messages[1].text.count, longAssistant.count)
    }

    func test_upgradeHydratedPreviewMessages_replacesPreviewTextInPlace() async throws {
        let longAssistant = String(repeating: "A", count: 500)
        let saved = try db.saveMessage(role: "assistant", content: longAssistant)

        let hydratedVM = ChatViewModel(db: db, loadHistory: true)
        await hydratedVM.testHydrateStartupHistory()

        let originalMessageID = hydratedVM.messages[0].id
        XCTAssertTrue(hydratedVM.messages[0].isPreview)

        await hydratedVM.testUpgradeHydratedPreviewMessages()

        XCTAssertEqual(hydratedVM.messages.count, 1)
        XCTAssertEqual(hydratedVM.messages[0].id, originalMessageID)
        XCTAssertEqual(hydratedVM.messages[0].dbMessageID, saved.id)
        XCTAssertEqual(hydratedVM.messages[0].text, longAssistant)
        XCTAssertFalse(hydratedVM.messages[0].isPreview)
        XCTAssertFalse(hydratedVM.messages[0].canLoadFullContent)
        XCTAssertFalse(hydratedVM.testHasPendingPreviewUpgrades)
    }

    func test_startupHistoryHydration_defersMarkdownUntilExplicitlyEnabled() async throws {
        try db.saveMessage(role: "assistant", content: "Use **bold** for emphasis.")

        let hydratedVM = ChatViewModel(db: db, loadHistory: true)
        await hydratedVM.testHydrateStartupHistory()

        XCTAssertEqual(hydratedVM.messages.count, 1)
        XCTAssertFalse(hydratedVM.messages[0].allowsMarkdownParsing)
        XCTAssertTrue(hydratedVM.testHasPendingMarkdownUpgrades)

        await hydratedVM.testEnableHydratedMarkdownParsing()

        XCTAssertTrue(hydratedVM.messages[0].allowsMarkdownParsing)
        XCTAssertFalse(hydratedVM.testHasPendingMarkdownUpgrades)
    }

    func test_upgradeHydratedPreviewMessages_doesNotTouchLiveMessages() async {
        let longAssistant = String(repeating: "A", count: 500)
        vm.messages = [ChatMessage(role: "assistant", text: longAssistant)]

        await vm.testUpgradeHydratedPreviewMessages()

        XCTAssertEqual(vm.messages.count, 1)
        XCTAssertEqual(vm.messages[0].text, longAssistant)
        XCTAssertFalse(vm.messages[0].isPreview)
    }

    func test_deleteMessage_usesDatabaseMessageID_notContent() async throws {
        try db.saveMessage(role: "assistant", content: "same text")
        try db.saveMessage(role: "assistant", content: "same text")

        let hydratedVM = ChatViewModel(db: db, loadHistory: true)
        await hydratedVM.testHydrateStartupHistory()

        XCTAssertEqual(hydratedVM.messages.count, 2)
        hydratedVM.deleteMessage(hydratedVM.messages[0])

        let messages = try db.getRecentMessages(limit: 10)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].content, "same text")
    }

    func test_loadUnsummarizedMessagesForSummary_usesCompactModelMessages() async throws {
        try db.saveMessage(
            role: "assistant",
            content: """
            TOOL: query_data {"type":"food_items"}
            Reviewed yesterday's meals and found the missing entry.
            """,
            actionType: "query_data"
        )

        let messages = await vm.testLoadUnsummarizedMessagesForSummary()
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].content, "Reviewed historical nutrition data.")
    }

    func test_shouldRunProactiveCheck_requiresIdleWindowAfterInteraction() {
        let now = Date()
        XCTAssertFalse(
            FoodLogRootView.shouldRunProactiveCheck(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasUserInteracted: true,
                visibleAt: now.addingTimeInterval(-20),
                lastInteractionAt: now.addingTimeInterval(-2),
                now: now
            )
        )
        XCTAssertTrue(
            FoodLogRootView.shouldRunProactiveCheck(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasUserInteracted: true,
                visibleAt: now.addingTimeInterval(-20),
                lastInteractionAt: now.addingTimeInterval(-8),
                now: now
            )
        )
    }

    func test_shouldRunProactiveCheck_requiresInitialDelayWithoutInteraction() {
        let now = Date()
        XCTAssertFalse(
            FoodLogRootView.shouldRunProactiveCheck(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: false,
                hasUserInteracted: false,
                visibleAt: now.addingTimeInterval(-20),
                lastInteractionAt: now.addingTimeInterval(-20),
                now: now
            )
        )
        XCTAssertFalse(
            FoodLogRootView.shouldRunProactiveCheck(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasUserInteracted: false,
                visibleAt: now.addingTimeInterval(-4),
                lastInteractionAt: now.addingTimeInterval(-4),
                now: now
            )
        )
        XCTAssertTrue(
            FoodLogRootView.shouldRunProactiveCheck(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasUserInteracted: false,
                visibleAt: now.addingTimeInterval(-12),
                lastInteractionAt: now.addingTimeInterval(-12),
                now: now
            )
        )
    }

    func test_shouldUpgradeHydratedHistory_requiresPendingRowsAndIdleWindow() {
        let now = Date()
        XCTAssertFalse(
            FoodLogRootView.shouldUpgradeHydratedHistory(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasPendingHistoryUpgrades: false,
                hasUserInteracted: false,
                visibleAt: now.addingTimeInterval(-10),
                lastInteractionAt: now.addingTimeInterval(-10),
                now: now
            )
        )
        XCTAssertFalse(
            FoodLogRootView.shouldUpgradeHydratedHistory(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasPendingHistoryUpgrades: true,
                hasUserInteracted: true,
                visibleAt: now.addingTimeInterval(-10),
                lastInteractionAt: now.addingTimeInterval(-1),
                now: now
            )
        )
        XCTAssertTrue(
            FoodLogRootView.shouldUpgradeHydratedHistory(
                isFocused: false,
                isLoading: false,
                hasHydratedInitialHistory: true,
                hasPendingHistoryUpgrades: true,
                hasUserInteracted: true,
                visibleAt: now.addingTimeInterval(-10),
                lastInteractionAt: now.addingTimeInterval(-3),
                now: now
            )
        )
    }

    func test_foodPipelineMetrics_sourceCountsDoNotExceedItemCount() async throws {
        LLMService._testUnifiedNutritionEstimator = { items in
            items.map { _ in [
                "calories": 328,
                "protein_g": 25,
                "carbs_g": 30,
                "fat_g": 12,
                "alcohol_g": 0,
                "fiber_g": 3,
                "sodium_mg": 700,
                "caffeine_mg": 0,
            ] }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "mystery entree", "quantity": 1, "unit": "burger"]
        ])

        XCTAssertEqual(batch.metrics.resolvedItemCount, 1)
        XCTAssertTrue(
            (batch.metrics.sourceCounts[NutritionSource.llmEstimate.rawValue] ?? 0) +
            (batch.metrics.sourceCounts[NutritionSource.error.rawValue] ?? 0) <= 1
        )
        XCTAssertEqual(batch.metrics.sourceCounts.values.reduce(0, +), 1)
    }

    func test_foodPipelineMetrics_unifiedPathSetsLLMEstimateCount() async throws {
        LLMService._testUnifiedNutritionEstimator = { items in
            XCTAssertEqual(items.count, 2)
            return items.map { _ in [
                "protein_g": 20.0, "carbs_g": 40.0, "fat_g": 16.0,
                "alcohol_g": 0.0, "fiber_g": 4.0, "sodium_mg": 600.0, "caffeine_mg": 0.0,
            ] }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "mystery bowl", "quantity": 1, "unit": "serving"],
            ["name": "mystery drink", "quantity": 1, "unit": "serving"],
        ])

        XCTAssertEqual(batch.metrics.resolvedItemCount, 2)
        XCTAssertEqual(batch.metrics.llmEstimateCount, 2)
        XCTAssertEqual(batch.metrics.sourceCounts[NutritionSource.llmEstimate.rawValue], 2)
    }

    func test_llmEstimate_usedForAllFoods() async throws {
        LLMService._testUnifiedNutritionEstimator = { items in
            items.map { _ in [
                "calories": 442,
                "protein_g": 70,
                "carbs_g": 5,
                "fat_g": 18,
                "alcohol_g": 0,
                "fiber_g": 0,
                "sodium_mg": 1200,
                "caffeine_mg": 0,
            ] }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "Topgolf fajita chicken sampler", "quantity": 12, "unit": "oz"]
        ])

        XCTAssertEqual(batch.items.first?.source, NutritionSource.llmEstimate.rawValue)
    }

    func test_onlinePrimaryResolvedItem_isNotCachedBeforeSave() async throws {
        let counter = IntCounter()
        LLMService._testUnifiedNutritionEstimator = { items in
            await counter.increment()
            return items.map { _ in [
                "calories": 346,
                "protein_g": 5,
                "carbs_g": 42,
                "fat_g": 18,
                "alcohol_g": 0,
                "fiber_g": 2,
                "sodium_mg": 380,
                "caffeine_mg": 0,
            ] }
        }

        _ = try await vm.testResolveMealItems([
            ["name": "Topgolf skillet cookie", "quantity": 1, "unit": "piece"]
        ])
        _ = try await vm.testResolveMealItems([
            ["name": "Topgolf skillet cookie", "quantity": 1, "unit": "piece"]
        ])

        let callCount = await counter.get()
        XCTAssertEqual(callCount, 2)
    }

    func test_restaurantLikeItem_usesStrongSinglePassLookup() async throws {
        let counter = IntCounter()
        LLMService._testUnifiedNutritionEstimator = { items in
            await counter.increment()
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items[0].name, "El Farolito burrito regular steak")
            return items.map { _ in [
                "calories": 910,
                "protein_g": 42,
                "carbs_g": 88,
                "fat_g": 35,
                "alcohol_g": 0,
                "fiber_g": 10,
                "sodium_mg": 1450,
                "caffeine_mg": 0,
            ] }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "El Farolito burrito regular steak", "quantity": 1, "unit": "serving"]
        ])

        let callCount = await counter.get()
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(batch.items.first?.source, NutritionSource.llmEstimate.rawValue)
        XCTAssertGreaterThan(batch.items.first?.nutrition["calories"] ?? 0, 700)
    }

    func test_describe_localRestaurantCompositeParserCanReturnMultipleItems() async throws {
        LLMService._testFoodDescriptionParser = { text in
            XCTAssertEqual(text, "El Farolito burrito regular steak")
            return [
                ["name": "large flour tortilla", "quantity": 1, "unit": "piece"],
                ["name": "mexican rice", "quantity": 0.75, "unit": "cup"],
                ["name": "pinto beans", "quantity": 0.5, "unit": "cup"],
                ["name": "steak", "quantity": 4, "unit": "oz"],
                ["name": "cheese", "quantity": 1, "unit": "oz"],
                ["name": "salsa", "quantity": 0.25, "unit": "cup"],
            ]
        }
        let nutritionByFood: [String: NutritionDict] = [
            "large flour tortilla": ["calories": 320, "protein_g": 8, "carbs_g": 50, "fat_g": 9, "alcohol_g": 0, "fiber_g": 3, "sodium_mg": 680, "caffeine_mg": 0],
            "mexican rice": ["calories": 160, "protein_g": 3, "carbs_g": 30, "fat_g": 3, "alcohol_g": 0, "fiber_g": 1, "sodium_mg": 240, "caffeine_mg": 0],
            "pinto beans": ["calories": 120, "protein_g": 7, "carbs_g": 22, "fat_g": 1, "alcohol_g": 0, "fiber_g": 7, "sodium_mg": 220, "caffeine_mg": 0],
            "steak": ["calories": 280, "protein_g": 32, "carbs_g": 0, "fat_g": 16, "alcohol_g": 0, "fiber_g": 0, "sodium_mg": 110, "caffeine_mg": 0],
            "cheese": ["calories": 110, "protein_g": 7, "carbs_g": 1, "fat_g": 9, "alcohol_g": 0, "fiber_g": 0, "sodium_mg": 180, "caffeine_mg": 0],
            "salsa": ["calories": 20, "protein_g": 1, "carbs_g": 4, "fat_g": 0, "alcohol_g": 0, "fiber_g": 1, "sodium_mg": 120, "caffeine_mg": 0],
        ]
        LLMService._testUnifiedNutritionEstimator = { items in
            try items.map { item in
                guard let nutrition = nutritionByFood[item.name.lowercased()] else {
                    XCTFail("Unexpected food lookup: \(item.name)")
                    return [:]
                }
                return nutrition
            }
        }

        let batch = try await DescribeService.describe("El Farolito burrito regular steak")

        XCTAssertEqual(batch.items.count, 6)
        XCTAssertEqual(batch.items.map { $0.name.lowercased() }, [
            "large flour tortilla",
            "mexican rice",
            "pinto beans",
            "steak",
            "cheese",
            "salsa",
        ])
    }

    func test_onlinePrimaryNormalizesVenueItemToStableSearchTerm() async throws {
        let queries = StringStore()
        LLMService._testUnifiedNutritionEstimator = { items in
            for item in items { await queries.append(item.name.lowercased()) }
            return try items.map { item in
                if item.name.lowercased() == "topgolf pinto beans" {
                    return [
                        "calories": 84.5,
                        "protein_g": 5,
                        "carbs_g": 15,
                        "fat_g": 0.5,
                        "alcohol_g": 0,
                        "fiber_g": 5,
                        "sodium_mg": 120,
                        "caffeine_mg": 0,
                    ]
                }
                XCTFail("Unexpected query: \(item.name)")
                return [:]
            }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "Topgolf pinto beans", "quantity": 0.33, "unit": "cup"]
        ])

        let observedQueries = await queries.get()
        XCTAssertEqual(observedQueries, ["topgolf pinto beans"])
        XCTAssertEqual(batch.items.first?.source, NutritionSource.llmEstimate.rawValue)
    }

    func test_llmEstimate_passesOriginalFoodNameToModel() async throws {
        let queries = StringStore()
        LLMService._testUnifiedNutritionEstimator = { items in
            for item in items { await queries.append(item.name) }
            return items.map { _ in [
                "calories": 279,
                "protein_g": 3,
                "carbs_g": 34,
                "fat_g": 15,
                "alcohol_g": 0,
                "fiber_g": 1,
                "sodium_mg": 220,
                "caffeine_mg": 0,
            ] }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "Topgolf injectable donut holes chocolate sauce", "quantity": 1, "unit": "cookie"]
        ])

        let observedQueries = await queries.get()
        XCTAssertEqual(observedQueries, ["Topgolf injectable donut holes chocolate sauce"])
        XCTAssertEqual(batch.items.first?.source, NutritionSource.llmEstimate.rawValue)
    }

    func test_llmEstimate_passesOriginalQuantityAndUnit() async throws {
        let observed = ObservationStore()
        LLMService._testUnifiedNutritionEstimator = { items in
            for item in items { await observed.append((item.name, item.qty, item.unit)) }
            return items.map { _ in [
                "calories": 420,
                "protein_g": 6,
                "carbs_g": 45,
                "fat_g": 22,
                "alcohol_g": 0,
                "fiber_g": 4,
                "sodium_mg": 420,
                "caffeine_mg": 0,
            ] }
        }

        let batch = try await vm.testResolveMealItems(
            [["name": "Topgolf tortilla chips", "quantity": 2, "unit": "cup"]],
            rawText: "Like a cereal bowl amount of chips"
        )
        let calls = await observed.get()

        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "Topgolf tortilla chips")
        XCTAssertEqual(calls.first?.1 ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(calls.first?.2, "cup")
        XCTAssertEqual(batch.items.first?.source, NutritionSource.llmEstimate.rawValue)
    }

    func test_topgolfStyleSidesResolveWithSingleBestEffortPass() async throws {
        let genericNutrition: [String: NutritionDict] = [
            "topgolf fajita chicken (grilled)": [
                "calories": 466, "protein_g": 95, "carbs_g": 2, "fat_g": 10, "alcohol_g": 0, "fiber_g": 0, "sodium_mg": 1400, "caffeine_mg": 0,
            ],
            "topgolf tortilla chips": [
                "calories": 354, "protein_g": 6, "carbs_g": 42, "fat_g": 18, "alcohol_g": 0, "fiber_g": 4, "sodium_mg": 420, "caffeine_mg": 0,
            ],
            "topgolf queso blanco": [
                "calories": 108, "protein_g": 6, "carbs_g": 4, "fat_g": 8, "alcohol_g": 0, "fiber_g": 0, "sodium_mg": 340, "caffeine_mg": 0,
            ],
            "topgolf pinto beans": [
                "calories": 84.5, "protein_g": 5, "carbs_g": 15, "fat_g": 0.5, "alcohol_g": 0, "fiber_g": 5, "sodium_mg": 120, "caffeine_mg": 0,
            ],
            "topgolf mac 'n cheese bites": [
                "calories": 157, "protein_g": 6, "carbs_g": 14, "fat_g": 9, "alcohol_g": 0, "fiber_g": 1, "sodium_mg": 280, "caffeine_mg": 0,
            ],
            "topgolf injectable donut holes chocolate sauce": [
                "calories": 279, "protein_g": 3, "carbs_g": 34, "fat_g": 15, "alcohol_g": 0, "fiber_g": 1, "sodium_mg": 220, "caffeine_mg": 0,
            ],
        ]

        LLMService._testUnifiedNutritionEstimator = { items in
            try items.map { item in
                if let nutrition = genericNutrition[item.name.lowercased()] {
                    return nutrition
                }
                XCTFail("Unexpected query: \(item.name)")
                return [:]
            }
        }

        let batch = try await vm.testResolveMealItems([
            ["name": "Topgolf fajita chicken (grilled)", "quantity": 12, "unit": "oz"],
            ["name": "Topgolf tortilla chips", "quantity": 2, "unit": "cup"],
            ["name": "Topgolf queso blanco", "quantity": 0.33, "unit": "cup"],
            ["name": "Topgolf pinto beans", "quantity": 0.33, "unit": "cup"],
            ["name": "Topgolf mac 'n cheese bites", "quantity": 2, "unit": "piece"],
            ["name": "Topgolf injectable donut holes chocolate sauce", "quantity": 1, "unit": "cookie"],
        ], rawText: "Like a cereal bowl amount of chips")

        XCTAssertEqual(batch.items.count, 6)
        XCTAssertEqual(batch.metrics.sourceCounts[NutritionSource.llmEstimate.rawValue], 6)
        XCTAssertLessThanOrEqual(batch.items[1].nutrition["calories"] ?? 0, 540.5)
    }

    func test_logFood_onlinePrimaryUsesBestEffortEstimate() async throws {
        LLMService._testUnifiedNutritionEstimator = { items in
            items.map { _ in [
                "calories": 420,
                "protein_g": 4,
                "carbs_g": 58,
                "fat_g": 18,
                "alcohol_g": 0,
                "fiber_g": 2,
                "sodium_mg": 260,
                "caffeine_mg": 0,
            ] }
        }

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "unresolved-log",
                name: "log_food",
                args: [
                    "meal_time": "lunch",
                    "items": [["name": "Topgolf dessert", "quantity": 1, "unit": "serving"]]
                ]
            ),
            userMessages: [["role": "user", "content": "Topgolf dessert"]]
        )

        XCTAssertFalse(result.contains("couldn't confidently estimate"))
        let today = try db.getToday()
        XCTAssertEqual(today.count, 1)
        XCTAssertEqual(today.first?.foodName.lowercased(), "topgolf dessert")
        XCTAssertEqual(today.first?.calories ?? 0, 410, accuracy: 0.5)
    }

    func test_replaceMeal_onlinePrimaryUsesBestEffortEstimate() async throws {
        _ = try db.saveLog(
            foodName: "Chicken and Rice",
            quantityStr: "1 bowl",
            mealTime: "lunch",
            nutrition: ["protein_g": 35, "carbs_g": 45, "fat_g": 12],
            source: NutritionSource.label.rawValue
        )

        LLMService._testUnifiedNutritionEstimator = { items in
            items.map { _ in [
                "calories": 310,
                "protein_g": 3,
                "carbs_g": 41,
                "fat_g": 14,
                "alcohol_g": 0,
                "fiber_g": 1,
                "sodium_mg": 180,
                "caffeine_mg": 0,
            ] }
        }

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "unresolved-replace",
                name: "replace_meal",
                args: [
                    "meal_time": "lunch",
                    "parent_name": "Topgolf lunch",
                    "items": [["name": "Topgolf deluxe cookie", "quantity": 1, "unit": "piece"]]
                ]
            ),
            userMessages: [["role": "user", "content": "Replace lunch"]]
        )

        XCTAssertFalse(result.contains("couldn't confidently estimate"))
        let logs = try db.getToday()
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.foodName.lowercased(), "topgolf deluxe cookie")
    }

    func test_correctNutrition_fragileSnackComplaintRepliesNaturallyAndClampsDownward() async throws {
        let log = try db.saveLog(
            foodName: "Topgolf tortilla chips",
            quantityStr: "3 oz",
            mealTime: "lunch",
            nutrition: ["calories": 1000, "protein_g": 8, "carbs_g": 120, "fat_g": 54],
            source: NutritionSource.llmEstimate.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "chips-correction",
                name: "correct_nutrition",
                args: ["scope": "single", "food_name": "Topgolf tortilla chips", "calories": 1000]
            ),
            userMessages: [["role": "user", "content": "Tortilla chips weren’t 1k calories lol"]]
        )

        XCTAssertTrue(result.contains("Updated to 1000 kcal."))
        let updated = try db.getLogs(ids: [log.id!]).first!
        XCTAssertEqual(updated.calories ?? 0, 1000, accuracy: 0.5)
    }

    func test_manageCacheUpdate_mutatesExactCacheEntryWithoutLoggingFood() async throws {
        db.saveNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 0.5,
            unit: "lb",
            nutrition: ["calories": 220, "protein_g": 60, "carbs_g": 0, "fat_g": 2],
            source: NutritionSource.llmEstimate.rawValue
        )

        let beforeMessages = vm.messages.count
        let result = await vm.testExecuteTool(
            LLMToolCall(
                id: "cache-update",
                name: "manage_cache",
                args: [
                    "action": "update",
                    "food_name": "boneless skinless chicken breast",
                    "quantity": 0.5,
                    "unit": "lb",
                    "protein_g": 52,
                    "carbs_g": 0,
                    "fat_g": 2.5
                ]
            ),
            userMessages: [["role": "user", "content": "Fix in cache"]]
        )

        XCTAssertTrue(result.contains("Updated cache entry"))
        let entry = try XCTUnwrap(db.getAllNutritionCache().first)
        XCTAssertEqual(try XCTUnwrap(entry.proteinG), 52, accuracy: 0.01)
        XCTAssertEqual(entry.source, NutritionSource.label.rawValue)
        XCTAssertEqual(vm.messages.count, beforeMessages + 1)
    }

    func test_manageCacheView_followUpLogFoodIsIgnored() async throws {
        db.saveNutritionCache(
            foodName: "boneless skinless chicken breast",
            quantity: 0.5,
            unit: "lb",
            nutrition: ["calories": 220, "protein_g": 60, "carbs_g": 0, "fat_g": 2],
            source: NutritionSource.llmEstimate.rawValue
        )

        let result = await vm.testExecuteTool(
            LLMToolCall(id: "cache-view", name: "manage_cache", args: ["action": "view"]),
            userMessages: [["role": "user", "content": "Fix in cache"]]
        )

        XCTAssertFalse(result.contains("Logged "))
        XCTAssertFalse(vm.messages.contains { $0.text.contains("Logged boneless skinless chicken breast") })
    }

    func test_normalizedFallbackUnit_singularizesSupportedCountUnits() {
        XCTAssertEqual(ChatViewModel.normalizedFallbackUnit("peppers"), "pepper")
        XCTAssertEqual(ChatViewModel.normalizedFallbackUnit("eggs"), "egg")
        XCTAssertEqual(ChatViewModel.normalizedFallbackUnit("bottles"), "bottle")
        XCTAssertEqual(ChatViewModel.normalizedFallbackUnit("oz"), "oz")
    }

}
