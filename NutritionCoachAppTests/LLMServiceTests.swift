import XCTest
@testable import NutritionCoachApp

final class LLMServiceTests: XCTestCase {

    // MARK: - stripJSON

    func test_stripJSON_cleanJSON_passesThrough() {
        let input = #"{"action":"log","meal_time":"breakfast"}"#
        XCTAssertEqual(LLMService.stripJSON(input), input)
    }

    func test_stripJSON_stripsJsonFence() {
        let input = "```json\n{\"action\":\"log\"}\n```"
        let result = LLMService.stripJSON(input)
        XCTAssertTrue(result.hasPrefix("{"), "Expected JSON object, got: \(result)")
        XCTAssertTrue(result.hasSuffix("}"))
    }

    func test_stripJSON_stripsBareFence() {
        let input = "```\n{\"action\":\"delete\"}\n```"
        let result = LLMService.stripJSON(input)
        XCTAssertTrue(result.contains("\"action\""))
    }

    func test_stripJSON_extractsObjectFromSurroundingNoise() {
        let input = #"Here is the result: {"action":"correct","calories":400} That's it."#
        let result = LLMService.stripJSON(input)
        XCTAssertTrue(result.hasPrefix("{"))
        XCTAssertTrue(result.hasSuffix("}"))
        XCTAssertTrue(result.contains("\"calories\":400"))
    }

    func test_stripJSON_extractsArray() {
        let input = #"[{"ok":true},{"ok":false,"calories":300}]"#
        let result = LLMService.stripJSON(input)
        XCTAssertTrue(result.hasPrefix("["))
        XCTAssertTrue(result.hasSuffix("]"))
    }

    func test_stripJSON_arrayWithNoise() {
        let input = "Result: [{\"ok\":true}] Done."
        let result = LLMService.stripJSON(input)
        XCTAssertEqual(result, #"[{"ok":true}]"#)
    }

    func test_stripJSON_prettyPrintedArrayRegression_preservesOuterBrackets() {
        let input = """
        [
          {"name":"egg","quantity":4,"unit":"large"},
          {"name":"sourdough bread","quantity":1,"unit":"slice"},
          {"name":"salsa","quantity":1,"unit":"serving"}
        ]
        """

        let result = LLMService.stripJSON(input)

        XCTAssertTrue(result.hasPrefix("["))
        XCTAssertTrue(result.hasSuffix("]"))
        XCTAssertEqual((try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [[String: Any]])?.count, 3)
    }

    func test_stripJSON_fencedPrettyPrintedArray_returnsFullArray() {
        let input = """
        ```json
        [
          {"name":"egg","quantity":4,"unit":"large"}
        ]
        ```
        """

        let result = LLMService.stripJSON(input)

        XCTAssertEqual(result, """
        [
          {"name":"egg","quantity":4,"unit":"large"}
        ]
        """)
    }

    func test_extractJSONPayload_skipsInvalidBalancedCandidate() {
        let input = #"Result: [not json] {"ok":true}"#

        let result = LLMService.extractJSONPayload(input)

        XCTAssertEqual(result, #"{"ok":true}"#)
    }

    func test_stripJSON_handlesQuotedBracketsAndBraces() {
        let input = #"prefix {"text":"Use [brackets] and {braces} safely","ok":true} suffix"#
        let result = LLMService.stripJSON(input)

        XCTAssertEqual(result, #"{"text":"Use [brackets] and {braces} safely","ok":true}"#)
    }

    func test_extractJSONPayload_truncatedArrayReturnsNil() {
        let input = """
        [
          {"name":"egg","quantity":4,"unit":"large"}
        """

        XCTAssertNil(LLMService.extractJSONPayload(input))
    }

    // MARK: - buildChatSystem

    func test_buildChatSystem_includesRecentSummary() {
        let summary = "Breakfast: 2 eggs — 140 kcal"
        let system = LLMService.buildChatSystem(recentSummary: summary)
        XCTAssertTrue(system.contains(summary))
    }

    func test_buildChatSystem_includesSummaries() {
        let summaries = ["User logged chicken and rice", "User skipped dinner"]
        let system = LLMService.buildChatSystem(summaries: summaries)
        XCTAssertTrue(system.contains("chicken and rice"))
        XCTAssertTrue(system.contains("skipped dinner"))
    }

    func test_buildChatSystem_emptyInputs_noExtraSections() {
        let system = LLMService.buildChatSystem(recentSummary: "", summaries: [])
        XCTAssertFalse(system.contains("Today's intake:"))
        XCTAssertFalse(system.contains("Previously:"))
    }

    func test_estimateNutritionUnifiedSystem_coversKeyCapabilities() {
        let s = LLMService.estimateNutritionUnifiedSystem
        XCTAssertTrue(s.contains("UNIT NORMALIZATION"))
        XCTAssertTrue(s.contains("Ambiguous units (cup, can, bunch, piece, jar, bottle, bag, package, etc.)"))
        XCTAssertTrue(s.contains("Return ONLY a JSON array"))
        XCTAssertTrue(s.contains("alcohol_g"))          // alcohol macro
        XCTAssertTrue(s.contains("Never refuse"))       // no refusals
        XCTAssertTrue(s.contains("protein_g"))          // output schema
        XCTAssertTrue(s.contains("do NOT assume restaurant"))
        XCTAssertTrue(s.contains("hidden calories from cooking fats"))
        XCTAssertTrue(s.contains("more oil, butter, sugar, dressing"))
        XCTAssertTrue(s.contains("Do NOT include a \"calories\" key"))
    }

    func test_parseFoodDescriptionSystem_requiresExplicitVenueOrBrand() {
        XCTAssertTrue(LLMService.parseFoodDescriptionSystem.contains("Only include brand or restaurant/venue in the name if the user explicitly said it"))
        XCTAssertTrue(LLMService.parseFoodDescriptionSystem.contains("\"pork tenderloin\" stays generic"))
        XCTAssertTrue(LLMService.parseFoodDescriptionSystem.contains("Trader Joe's Greek yogurt"))
    }

    func test_parseFoodWithImageSystem_doesNotInventVenue() {
        XCTAssertTrue(LLMService.parseFoodWithImageSystem.contains("Do not invent a venue from the dish itself"))
        XCTAssertTrue(LLMService.parseFoodWithImageSystem.contains("packaging/signage"))
    }

    func test_buildChatSystem_foodMutationUsesSmallerLoggingPrompt() {
        let summary = "  lunch:\n    - \"Turkey Pasta\": 1 bowl Turkey Pasta"
        let mutationSystem = LLMService.buildChatSystem(
            recentSummary: summary,
            userMessage: "I had turkey pasta for lunch",
            requestKind: .foodMutation
        )
        let generalSystem = LLMService.buildChatSystem(
            recentSummary: summary,
            userMessage: "I had turkey pasta for lunch",
            requestKind: .general
        )

        XCTAssertTrue(mutationSystem.contains("for food logging"))
        XCTAssertFalse(mutationSystem.contains("save_insight"))
        XCTAssertLessThan(mutationSystem.count, generalSystem.count)
    }

    func test_buildChatSystem_recentSummarySection_header() {
        let summary = "Lunch: chicken salad — 450 kcal"
        let system = LLMService.buildChatSystem(recentSummary: summary)
        XCTAssertTrue(system.contains("Today's intake:"))
    }

    func test_buildChatSystem_foodMutationUsesCompactContext() {
        let summary = "  lunch:\n    - \"Turkey Pasta\": 1 bowl Turkey Pasta"
        let system = LLMService.buildChatSystem(
            recentSummary: summary,
            summaries: ["Older summary that should be omitted"],
            userMessage: "I had turkey pasta for lunch",
            requestKind: .foodMutation
        )

        XCTAssertTrue(system.contains("Today target:"))
        XCTAssertFalse(system.contains("Weekly targets:"))
        XCTAssertFalse(system.contains("Previously:"))
    }

    func test_chatSystem_includesExactCorrectionGuidance() {
        XCTAssertTrue(LLMService.chatSystem.contains("scope='single'"))
        XCTAssertTrue(LLMService.chatSystem.contains("copied EXACTLY"))
        XCTAssertTrue(LLMService.chatSystem.contains("Never guess"))
        XCTAssertTrue(LLMService.chatSystem.contains("RECIPE SCALING"))
        XCTAssertTrue(LLMService.chatSystem.contains("Never emit duplicate mutating tool calls"))
    }

    // MARK: - LLMToolCall

    func test_llmToolCall_storesProperties() {
        let tc = LLMToolCall(id: "call_abc", name: "log_food", args: ["meal_time": "breakfast"])
        XCTAssertEqual(tc.id, "call_abc")
        XCTAssertEqual(tc.name, "log_food")
        XCTAssertEqual(tc.args["meal_time"] as? String, "breakfast")
    }

    // MARK: - tools schema

    func test_tools_containsExpectedFunctions() {
        let names = LLMService.tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        let expected = ["log_food", "replace_meal", "reset_day", "delete_food", "correct_nutrition",
                        "set_targets", "update_profile", "query_data",
                        "log_workout", "log_weight", "update_routine", "save_insight", "manage_cache", "manage_recipe"]
        for name in expected {
            XCTAssertTrue(names.contains(name), "Missing tool: \(name)")
        }
    }

    func test_tools_logFood_hasRequiredFields() {
        let logFood = LLMService.tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "log_food" }
        XCTAssertNotNil(logFood)
        let params = (logFood?["function"] as? [String: Any])?["parameters"] as? [String: Any]
        let required = params?["required"] as? [String] ?? []
        XCTAssertTrue(required.contains("meal_time"))
        XCTAssertTrue(required.contains("items"))
    }

    func test_tools_manageCache_exposesUpdateActionAndFields() {
        let tool = LLMService.tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "manage_cache" }
        let params = (tool?["function"] as? [String: Any])?["parameters"] as? [String: Any]
        let properties = params?["properties"] as? [String: Any]
        let action = properties?["action"] as? [String: Any]
        XCTAssertTrue((action?["enum"] as? [String] ?? []).contains("update"))
        XCTAssertNotNil(properties?["food_name"])
        XCTAssertNotNil(properties?["quantity"])
        XCTAssertNotNil(properties?["unit"])
        XCTAssertNotNil(properties?["protein_g"])
        XCTAssertNotNil(properties?["carbs_g"])
        XCTAssertNotNil(properties?["fat_g"])
    }

    func test_tools_correctNutrition_exposesScopeField() {
        let tool = LLMService.tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "correct_nutrition" }
        let params = (tool?["function"] as? [String: Any])?["parameters"] as? [String: Any]
        let properties = params?["properties"] as? [String: Any]
        let scope = properties?["scope"] as? [String: Any]
        XCTAssertEqual(scope?["type"] as? String, "string")
        XCTAssertEqual(scope?["enum"] as? [String], ["single", "recent_group"])
    }

    func test_selectedTools_foodMutationOmitsNonFoodTools() {
        let names = LLMService.selectedTools(for: .foodMutation).compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }

        XCTAssertTrue(names.contains("log_food"))
        XCTAssertTrue(names.contains("replace_meal"))
        XCTAssertFalse(names.contains("log_workout"))
        XCTAssertFalse(names.contains("update_routine"))
    }

    func test_selectedTools_foodCorrectionUsesFullToolSet() {
        let names = LLMService.selectedTools(for: .foodCorrection).compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }

        XCTAssertTrue(names.contains("correct_nutrition"))
        XCTAssertTrue(names.contains("delete_food"))
        XCTAssertTrue(names.contains("log_workout"))
        XCTAssertTrue(names.contains("update_routine"))
    }

    func test_tools_allHaveTypeFunction() {
        for tool in LLMService.tools {
            XCTAssertEqual(tool["type"] as? String, "function")
        }
    }

    // MARK: - error classification

    func test_classifyError_mapsDailyKeyLimit403ToRateLimited() {
        let data = #"{"message":"Key limit exceeded (daily limit). Manage it using https://openrouter.ai/settings/keys"}"#
            .data(using: .utf8)!

        let error = LLMService.classifyError(statusCode: 403, data: data)

        guard case .rateLimited? = error else {
            return XCTFail("Expected rateLimited, got \(String(describing: error))")
        }
    }

    func test_classifyError_keepsRegistration403Unauthorized() {
        let data = #"{"message":"This build is not registered for beta backend access."}"#
            .data(using: .utf8)!

        let error = LLMService.classifyError(statusCode: 403, data: data)

        guard case .unauthorized? = error else {
            return XCTFail("Expected unauthorized, got \(String(describing: error))")
        }
    }

    func test_userMessage_rateLimitedMentionsRateLimit() {
        XCTAssertTrue(LLMServiceError.rateLimited.userMessage.localizedCaseInsensitiveContains("rate limit"))
    }
}
