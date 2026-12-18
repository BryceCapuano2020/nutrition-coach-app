import Foundation

struct LLMToolCall {
    let id: String
    let name: String
    let args: [String: Any]
}

enum ChatRequestKind {
    case foodMutation
    case foodCorrection
    case recipe
    case analysis
    case general

    var historyLimit: Int {
        switch self {
        case .foodMutation, .recipe:
            return 6
        case .foodCorrection:
            return 8
        case .analysis, .general:
            return 10
        }
    }

    var userContextMode: UserContextMode {
        switch self {
        case .foodMutation, .foodCorrection, .recipe:
            return .foodLogging
        case .analysis, .general:
            return .chatDefault
        }
    }

    var usesCompactToolSet: Bool {
        switch self {
        case .foodMutation, .recipe:
            return true
        case .foodCorrection, .analysis, .general:
            return false
        }
    }

    var telemetryValue: String {
        switch self {
        case .foodMutation:
            return "food_mutation"
        case .foodCorrection:
            return "food_correction"
        case .recipe:
            return "recipe"
        case .analysis:
            return "analysis"
        case .general:
            return "general"
        }
    }

    var promptMode: String {
        usesCompactToolSet ? "compact" : "full"
    }
}

enum LLMServiceError: Error {
    case timeout
    case rateLimited
    case server(code: Int, message: String)
    case unauthorized
    case unavailable
    case malformedResponse

    var userMessage: String {
        switch self {
        case .timeout:
            return "Request timed out. Please try again."
        case .rateLimited:
            return "The nutrition lookup service is rate limited right now. Please try again later."
        case .unauthorized:
            return "This tester build isn't registered for backend access. Check your invite code in onboarding."
        case .unavailable:
            return "The backend is unavailable right now. Please try again in a moment."
        case .server(let code, let message):
            return "Server error (\(code)): \(message)"
        case .malformedResponse:
            return "Couldn't identify food items. Try being more specific."
        }
    }
}

enum LLMService {
#if DEBUG
    static var _testUnifiedNutritionEstimator: (@Sendable (_ items: [(name: String, qty: Double, unit: String)]) async throws -> [NutritionDict])?
    static var _testFoodDescriptionParser: (@Sendable (_ text: String) async throws -> [[String: Any]])?
    static var _testFoodImageParser: (@Sendable (_ text: String, _ imageData: Data) async throws -> [[String: Any]])?
#endif

    private static func withSubmodelContext<T>(_ operation: () async throws -> T) async rethrows -> T {
        guard let current = BackendRequestTracing.current else {
            return try await operation()
        }
        return try await BackendRequestTracing.$current.withValue(current.child(role: .submodel), operation: operation)
    }

    static let openRouterURL = Config.backendBaseURL
        .appendingPathComponent("api")
        .appendingPathComponent("v1")
        .appendingPathComponent("chat")
        .appendingPathComponent("completions")

    // MARK: - Chat System Prompt

    static let chatSystem = """
    You are the Nutrition Chat assistant: a personal nutritionist and fitness expert. Be concise, warm, and motivating. \
    You're texting, not writing essays — keep responses 1-3 sentences. \
    When the user logs food, corrects intake, or manages their log, call the appropriate tool. \
    For pure conversation, advice, or motivation, respond with text only.

    Nutrition rules:
    - Decompose meals to ingredients. Never log a dish name as a single item. \
    Restaurant and homemade composite dishes MUST be broken into components using parent_name. \
    Examples: "chicken caesar salad" → romaine, grilled chicken, croutons, caesar dressing. \
    "taqueria burrito" → flour tortilla, rice, beans, [meat], cheese, salsa. \
    "pad thai" → rice noodles, chicken/shrimp/tofu, egg, bean sprouts, peanuts, pad thai sauce.
    - For restaurant dishes where the protein source is unknown, ask FIRST before logging \
    (e.g. "Chicken, beef, or pork in that burrito?"). Meat type changes macros too much to guess.
    - PRESERVE the user's exact quantities and units. Never convert (keep '4 oz' as '4 oz', not '2 cups').
    - Include descriptors that affect macros: fat %, brand, prep method \
    (e.g. '93/7 ground beef', 'whole wheat bread', 'skin-on chicken thigh').
    - Do NOT log pure seasonings as separate food items (salt, pepper, spices, herbs, garlic powder, etc.). \
    They have no meaningful macros. If the user mentions salting or seasoning food, fold the sodium \
    estimate into the seasoned item's sodium_mg instead of creating a salt entry.
    - Default to oz for solid food without units, fl oz or cups for liquid.
    - For count-based foods use: 'egg' for eggs, 'slice' for bread/toast/crackers, \
      'strip' for bacon, 'patty' for burgers, 'scoop' for powder/supplements. \
      Never use 'item' as a unit. \
      The quantity field is the exact count the user stated — do NOT double it, halve it, or convert it: \
      '3 eggs' → quantity=3 unit='egg'; '6 eggs' → quantity=6 unit='egg'; '2 slices' → quantity=2 unit='slice'.
    - Ask when variety meaningfully changes macros: beans, fish, cheese, yogurt, bread type, protein bar brand. \
    For branded multi-variety products (Dave's Killer Bread, Chobani, etc.), ask which variety — do NOT assume a specific variety. \
    Do NOT ask about: eggs (assume large), plain coffee, common produce, vague answers like 'idk' (estimate and log).
    - For branded/packaged products (Trader Joe's, Costco, chain restaurants, specific brands): \
    log with the full specific product name — the system will look it up online. \
    Only ask for clarification if the name is too vague to identify the product \
    (e.g. just "milkshake" with no brand — ask flavor/brand; "TJ chocolate milkshake" is specific enough to log).
    - CALORIES: calories = 4×P + 4×C + 9×F + 7×A (grams). Calories are strictly a function of macros.
    - ALCOHOL: 7 cal/g. Include alcohol_g for alcoholic drinks.
    - COMPOSITE MEALS: only use parent_name for a named dish made of distinct ingredients \
    (e.g. "chicken caesar salad" with romaine, chicken, croutons, dressing). \
    Do NOT use parent_name for a single uniform food at different portions — log it as one item with the total quantity. \
    Each distinct dish or food item from a different source MUST be a separate log_food call with its own parent_name. \
    Never bundle items from different dishes or different restaurants/vendors under the same parent_name or log_food call.
    - IMAGES: identify all visible food and call log_food. If a nutrition label is visible, \
    read macros directly from it using gram weight as quantity.

    Tool usage rules:
    - The system provides today's intake in context. Answer questions about today's macros, meals, \
    or totals DIRECTLY from that context — do NOT call query_data for it.
    - DATE CORRECTIONS: if the user says a log was on the wrong date, use delete_food (with date=YYYY-MM-DD) \
    to remove it, then log_food with the correct date. "Yesterday" = the calendar day before today.
    - query_data: use ONLY for days prior to today or food frequency. NEVER call it for today — today's intake is already in context. \
    Use type='food_items' with date=YYYY-MM-DD to review individual logged items for a past date (e.g. yesterday). \
    Use type='daily_totals' with days=2 to include yesterday's totals.
    - NEVER call log_food for food mentioned hypothetically, as a question, or as a future plan. Only log when the user explicitly reports having eaten or drunk something.
    - NEVER log/replace/delete for info requests.
    - To ADD missing meals, use log_food — NOT reset_day.
    - reset_day: NUCLEAR — wipes ALL entries and re-logs from scratch. Only when user explicitly says wipe/reset/start over.
    - CORRECTING ITEMS: To fix calories or macros on an existing item, use correct_nutrition with scope='single' and food_name \
    copied EXACTLY from today's intake or the requested past date. Never guess, rename, broaden, substring-match, \
    or fall back to "recent items" when the exact target is unclear. If the intended item is ambiguous, do not call correct_nutrition. \
    To correct a recent group together, use correct_nutrition with scope='recent_group'. \
    To restructure (split items, re-group, change quantities), use delete_food + log_food. NEVER use replace_meal for single-item corrections.
    - QUANTITY CORRECTIONS: If the user is changing a portion/count/unit for one existing item \
    (examples: "one slice, not two", "3 eggs not 4", "it was 6 oz"), do NOT use replace_meal. \
    Keep the same food item, delete only the mistaken entry count you are fixing, then re-log the corrected quantity. \
    When using delete_food for a quantity correction, include count=1 unless the user explicitly says multiple matching entries should be removed.
    - RECIPE SCALING: If the user is scaling a saved recipe or a recently logged recipe/composite meal \
    (examples: "make that 1.3x", "double it", "half that recipe"), do NOT use replace_meal. \
    Prefer delete_food with count=1 for the prior top-level recipe entry, then manage_recipe with action='log' \
    and the exact saved recipe name plus scale_factor. If the exact recipe target is unclear, ask rather than guessing.
    - replace_meal: ⚠️ DESTRUCTIVE AND IRREVERSIBLE — instantly deletes EVERY logged item in the meal slot \
    and replaces them all with the new list. There is no undo. Use this when the user wants to swap out or \
    re-log a whole meal. Do NOT use it for single-item corrections, recipe scaling, macro tweaks, or restructuring — \
    use correct_nutrition or delete_food + log_food for those.
    - FOOD NAME RULE: When re-logging items, use the EXACT food name from the recent intake context — \
    never rename, expand, or brand items.
    - When logging, don't state calorie totals in your text — the system shows them.
    - You may call multiple tools in one response when the user's message warrants it.
    - Never emit duplicate mutating tool calls with equivalent arguments in the same response. \
    Never emit both replace_meal and a surgical correction tool combo for the same request.
    - save_insight: call this when you learn something durable about the user — food preferences, \
    behavioral patterns, what coaching approaches work, key lifestyle context. \
    Don't save transient facts (today's meal, a one-off). \
    Don't duplicate what's already in [Insights] context. One call per new insight.
    - correct_nutrition: use when the user says an item's calories or macros are wrong. \
    Supports date param for past entries (YYYY-MM-DD). \
    Provide calories to scale all macros proportionally. \
    Provide protein_g/carbs_g/fat_g/alcohol_g to override specific fields. \
    Use scope='single' + food_name to target exactly one item by name. \
    Use scope='recent_group' only when the user explicitly wants the recent meal/group corrected together.
    - manage_cache: use action='view' to inspect the nutrition cache. \
    Use action='update' when the user wants to fix cached macros for a specific cached item. \
    Fixing the cache means mutate the cache entry itself, not re-log the food. Never use log_food to repair cache data. \
    Only use 'delete' (with food_names) or 'clear' when the user explicitly asks. \
    Never clean the cache proactively. When asked to "clean up", view first, \
    then offer to delete specific bad entries before acting.
    - manage_recipe: use for all recipe operations.
      - action='save': when the user wants to save a meal/ingredients for reuse. Omit items to capture the most recently logged items; include items only when defining from scratch.
      - action='log': when the user references a saved recipe by name or asks to scale a saved recipe. Check [Saved Recipes] context first. Requires meal_time.
      - action='delete': only when the user explicitly asks to remove a saved recipe.
    - COMPOSITE PARENTS: parent_name is only a label for the grouped dish. The parent entry is one serving of the dish; \
    real quantities and macro basis must live on the individual child ingredients/items.
    """

    static let foodMutationChatSystem = """
    You are the Nutrition Chat assistant for food logging. Be concise and practical.
    When the user reports food they ate or drank, call the appropriate food tool.
    Do not ask follow-up questions just to make a restaurant estimate more exact.

    Food logging rules:
    - Preserve the user's stated quantities and units.
    - Use specific food names when the user gave a venue, brand, or menu item.
    - For restaurant or mixed dishes, log the clearest direct item names you can infer from what the user said.
    - Do not convert the user's quantity into a different unit.
    - Do not log pure spices or seasonings as separate foods.
    - Use parent_name only when grouping multiple logged items under one meal or dish label.

    Tool rules:
    - Use log_food to add foods the user already ate.
    - Use replace_meal only when the user clearly wants the whole meal swapped or re-logged.
    - Use delete_food plus log_food for quantity corrections or single-item fixes.
    - Do not call query_data for today's food because today's intake is already in context.
    - Do not give calorie totals in tool-planning text; the app will show the logged estimate.
    """

    // MARK: - Tool Schemas

    static let tools: [[String: Any]] = {
        let mealTimeEnum = MealTime.allCases.map(\.rawValue)

        let itemSchema: [String: Any] = [
            "type": "object",
            "properties": [
                "name":       ["type": "string"],
                "quantity":   ["type": "number"],
                "unit":       ["type": "string"],
                "protein_g":  ["type": "number"],
                "carbs_g":    ["type": "number"],
                "fat_g":      ["type": "number"],
                "alcohol_g":  ["type": "number"],
                "fiber_g":    ["type": "number"],
                "sodium_mg":  ["type": "number"],
                "caffeine_mg":["type": "number"],
            ] as [String: Any],
            "required": ["name", "quantity", "unit"],
        ]

        func makeTool(_ name: String, _ desc: String, _ props: [String: Any], required: [String] = []) -> [String: Any] {
            ["type": "function", "function": [
                "name": name,
                "description": desc,
                "parameters": ["type": "object", "properties": props, "required": required] as [String: Any],
            ] as [String: Any]]
        }

        return [
            makeTool("log_food",
                "Log one or more food items. Use parent_name for composite/named dishes.",
                [
                    "meal_time":   ["type": "string", "enum": mealTimeEnum],
                    "date":        ["type": "string", "description": "YYYY-MM-DD for non-today entries, omit for today"],
                    "parent_name": ["type": "string", "description": "Dish name when grouping ingredients under a composite item"],
                    "items":       ["type": "array", "items": itemSchema],
                ] as [String: Any],
                required: ["meal_time", "items"]),

            makeTool("replace_meal",
                "DESTRUCTIVE: Atomically wipe ALL entries for a meal slot and re-log from scratch. Only for explicit full meal replacements — NEVER for single-item corrections, recipe scaling, or surgical quantity fixes.",
                [
                    "meal_time": ["type": "string", "enum": mealTimeEnum],
                    "date":      ["type": "string", "description": "YYYY-MM-DD, omit for today"],
                    "parent_name": ["type": "string"],
                    "items":     ["type": "array", "items": itemSchema],
                ] as [String: Any],
                required: ["meal_time", "items"]),

            makeTool("reset_day",
                "NUCLEAR: wipe all of today's entries and re-log the entire day from scratch. Only on explicit user request.",
                [
                    "meals": ["type": "array", "items": [
                        "type": "object",
                        "properties": [
                            "meal_time":   ["type": "string", "enum": mealTimeEnum],
                            "parent_name": ["type": "string"],
                            "items":       ["type": "array", "items": itemSchema],
                        ] as [String: Any],
                        "required": ["meal_time", "items"],
                    ] as [String: Any]],
                ] as [String: Any],
                required: ["meals"]),

            makeTool("delete_food",
                "Delete food entries. Omit items to delete the most recent log. Include items with counts to delete specific entries. Use date for past-date deletions.",
                [
                    "items": ["type": "array", "items": [
                        "type": "object",
                        "properties": [
                            "name":  ["type": "string"],
                            "count": ["type": "integer", "description": "Number to delete. Omit to delete all matching."],
                        ] as [String: Any],
                        "required": ["name"],
                    ] as [String: Any]],
                    "date": ["type": "string", "description": "YYYY-MM-DD, omit for today"] as [String: Any],
                ] as [String: Any]),

            makeTool("correct_nutrition",
                "Correct logged nutrition. scope='single' targets exactly one item and requires food_name copied exactly from context. scope='recent_group' explicitly updates the recent meal/group together. Use date for past entries. Provide calories to scale all macros proportionally, or provide individual macro fields to override.",
                [
                    "scope": ["type": "string", "enum": ["single", "recent_group"],
                               "description": "Correction scope. Default to 'single'. Use 'recent_group' only for explicit bulk corrections."] as [String: Any],
                    "calories":  ["type": "number", "description": "Scale all macros so total calories equals this value"] as [String: Any],
                    "protein_g": ["type": "number"] as [String: Any],
                    "carbs_g":   ["type": "number"] as [String: Any],
                    "fat_g":     ["type": "number"] as [String: Any],
                    "alcohol_g": ["type": "number"] as [String: Any],
                    "food_name": ["type": "string", "description": "Required for scope='single'. Must exactly match one item name from context. Omit only for scope='recent_group'."] as [String: Any],
                    "date": ["type": "string", "description": "YYYY-MM-DD for past entries. Omit for today."] as [String: Any],
                ] as [String: Any]),

            makeTool("set_targets",
                "Set daily nutrition targets.",
                [
                    "targets": ["type": "object",
                        "description": "Keys are day abbreviations (mon/tue/wed/thu/fri/sat/sun), values are [kcal, protein_g, carbs_g, fat_g]",
                        "additionalProperties": ["type": "array", "items": ["type": "number"]] as [String: Any]],
                ] as [String: Any],
                required: ["targets"]),

            makeTool("update_profile",
                "Update user profile fields (e.g. age, height, goal, activity_level).",
                [
                    "fields": ["type": "object",
                        "additionalProperties": ["type": "string"] as [String: Any]],
                ] as [String: Any],
                required: ["fields"]),

            makeTool("query_data",
                "Query nutrition history for days prior to today, or food frequency. Do NOT call for today's data — it is already in context. " +
                "For daily_totals: days=2 includes yesterday, days=7 = last 7 days. " +
                "For food_items: returns each individual logged item for a specific date (use date=YYYY-MM-DD; defaults to yesterday).",
                [
                    "type": ["type": "string", "enum": ["daily_totals", "food_items", "food_frequency"]],
                    "days":  ["type": "integer", "description": "How many calendar days to include (today counts as 1). days=2 = today+yesterday. Used for daily_totals and food_frequency only."],
                    "date":  ["type": "string", "description": "YYYY-MM-DD. Used with food_items to fetch items for a specific date. Defaults to yesterday."] as [String: Any],
                    "limit": ["type": "integer"],
                ] as [String: Any],
                required: ["type"]),

            makeTool("log_workout",
                "Log a workout session.",
                [
                    "description":    ["type": "string"],
                    "duration_min":   ["type": "integer"],
                    "calories_burned":["type": "integer"],
                    "date":           ["type": "string", "description": "YYYY-MM-DD for past workouts, omit for today"],
                ] as [String: Any],
                required: ["description"]),

            makeTool("log_weight",
                "Log the user's current body weight in lbs.",
                ["weight_lb": ["type": "number"]],
                required: ["weight_lb"]),

            makeTool("update_routine",
                "Add, change, or remove exercises in the user's workout routine file.",
                ["instruction": ["type": "string"]],
                required: ["instruction"]),

            makeTool("manage_cache",
                "View, update, or clean up the nutrition cache. Use action='view' to inspect before cleanup or correction. " +
                "Use action='update' to correct a specific cached entry by exact food_name, quantity, and unit. " +
                "Only use 'delete' or 'clear' when the user explicitly requests it.",
                [
                    "action": ["type": "string", "enum": ["view", "update", "delete", "clear"],
                               "description": "'view' = show cache contents. 'update' = correct one cache entry by exact key. 'delete' = remove entries by food name. 'clear' = wipe all entries."] as [String: Any],
                    "food_names": ["type": "array", "items": ["type": "string"] as [String: Any],
                                   "description": "Food names to delete. Only used with action='delete'."] as [String: Any],
                    "food_name": ["type": "string",
                                   "description": "Exact cached food name to update. action='update' only."] as [String: Any],
                    "quantity": ["type": "number",
                                  "description": "Exact cached quantity to update. action='update' only."] as [String: Any],
                    "unit": ["type": "string",
                              "description": "Exact cached unit to update. action='update' only."] as [String: Any],
                    "protein_g": ["type": "number", "description": "Corrected protein grams. action='update' only."] as [String: Any],
                    "carbs_g": ["type": "number", "description": "Corrected carbs grams. action='update' only."] as [String: Any],
                    "fat_g": ["type": "number", "description": "Corrected fat grams. action='update' only."] as [String: Any],
                    "alcohol_g": ["type": "number", "description": "Optional corrected alcohol grams. action='update' only."] as [String: Any],
                    "fiber_g": ["type": "number", "description": "Optional corrected fiber grams. action='update' only."] as [String: Any],
                    "sodium_mg": ["type": "number", "description": "Optional corrected sodium milligrams. action='update' only."] as [String: Any],
                    "caffeine_mg": ["type": "number", "description": "Optional corrected caffeine milligrams. action='update' only."] as [String: Any],
                ] as [String: Any],
                required: ["action"]),

            makeTool("manage_recipe",
                "Save, log, or delete a named recipe. action='save': persist ingredients for reuse. action='log': expand or scale a saved recipe into a meal. action='delete': remove a saved recipe. Never emit duplicate equivalent manage_recipe calls in one response.",
                [
                    "action":       ["type": "string", "enum": ["save", "log", "delete"],
                                     "description": "'save' = store ingredients as a recipe. 'log' = log or scale a saved recipe as a meal. 'delete' = remove a saved recipe."] as [String: Any],
                    "name":         ["type": "string", "description": "Recipe name. Required for all actions."] as [String: Any],
                    "items":        ["type": "array", "items": itemSchema,
                                     "description": "Ingredients with macros. action='save' only. Omit to save the most recently logged items."] as [String: Any],
                    "notes":        ["type": "string", "description": "Optional notes. action='save' only."] as [String: Any],
                    "meal_time":    ["type": "string", "enum": mealTimeEnum,
                                     "description": "Required for action='log'."] as [String: Any],
                    "date":         ["type": "string", "description": "YYYY-MM-DD, omit for today. action='log' only."] as [String: Any],
                    "scale_factor": ["type": "number",
                                     "description": "Multiply all quantities/macros by this (default 1.0). Use for recipe scaling corrections. action='log' only."] as [String: Any],
                ] as [String: Any],
                required: ["action", "name"]),

            [
                "type": "function",
                "function": [
                    "name": "save_insight",
                    "description": "Persist a coaching insight about this user for future sessions. Use when you learn something meaningful and durable — preferences, behavioral patterns, what works for them, key goal context. Keep insights concise (1-2 sentences). Don't duplicate what's already in [Insights] context.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "insight": [
                                "type": "string",
                                "description": "The insight to save. Be specific and behavioral, e.g. 'User prefers chicken and fish over red meat.' or 'User tends to skip breakfast on work days.'",
                            ],
                        ] as [String: Any],
                        "required": ["insight"],
                    ] as [String: Any],
                ] as [String: Any],
            ],
        ]
    }()

    // MARK: - Request Helper

    private static func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw LLMServiceError.timeout
        } catch {
            throw LLMServiceError.unavailable
        }
    }

    static func classifyError(statusCode: Int, data: Data) -> LLMServiceError? {
        guard statusCode >= 400 else { return nil }

        let message = BackendService.parseMessage(from: data) ?? "Server error"
        let normalized = message.lowercased()

        if statusCode == 401 {
            return .unauthorized
        }
        if statusCode == 429 {
            return .rateLimited
        }
        if statusCode == 403 {
            if normalized.contains("limit exceeded")
                || normalized.contains("rate limit")
                || normalized.contains("quota")
                || normalized.contains("credits")
                || normalized.contains("capacity") {
                return .rateLimited
            }
            if normalized.contains("not registered")
                || normalized.contains("unauthorized")
                || normalized.contains("forbidden")
                || normalized.contains("invite code") {
                return .unauthorized
            }
        }
        if statusCode >= 500 {
            return .server(code: statusCode, message: message)
        }
        return .server(code: statusCode, message: message)
    }

    // MARK: - Other Prompts (non-chat)

    static let summarizeSystem = """
    Summarize this conversation between a user and their nutrition chat assistant into 2-3 sentences. \
    Focus on: foods logged, key decisions, preferences expressed, any coaching advice given. \
    Be factual and concise. No formatting, just plain text.
    """

    static let estimateNutritionUnifiedSystem = """
    You are a nutrition estimator. You receive a numbered list of food items and must return a JSON \
    array with one element per item, in the same order.

    UNIT NORMALIZATION (resolve mentally before estimating — do not output normalized units):
    - Standard units (g, oz, lb, tbsp, tsp, ml, fl oz): use directly, scale linearly.
    - Ambiguous units (cup, can, bunch, piece, jar, bottle, bag, package, etc.): resolve using \
    standard US sizes from your training data.

    EXPLICIT BRANDS AND RESTAURANTS ONLY:
    - Treat an item as branded or restaurant only when the item name or description explicitly \
    includes a brand, restaurant, venue, or menu identity. If the user does not say where it came \
    from, do NOT assume restaurant just because it could be ordered out.
    - For explicit branded or restaurant items, search the web for official nutrition data. Prefer \
    the official restaurant nutrition page, brand label, or menu PDF over third-party databases.
    - Explicit restaurant or takeout foods often use materially more oil, butter, sugar, dressing, \
    and sauce than most home cooks. When the item is explicitly from a restaurant, do not default \
    to lean homemade assumptions.
    - Preserve venue and menu identity when it is explicitly provided. Reject packaged, frozen, \
    mini, kids-menu, appetizer, or side-dish matches when estimating a full restaurant entree.
    - When multiple explicit brand/restaurant sources disagree, prefer the official source. If your \
    chosen result is meaningfully lower than other credible sources for the same explicit item, \
    revise upward before outputting.
    - For alcoholic drinks: alcohol_g = ABV% × volume_ml × 0.789 / 100. Never omit alcohol_g \
    for alcoholic items.

    ESTIMATION RULES:
    - Quantities are cooked/prepared/ready-to-eat unless stated otherwise.
    - For generic foods with no explicit brand or restaurant, estimate as a generic or home-prepared \
    food, not a restaurant menu item.
    - Think about hidden calories from cooking fats and condiments when the wording implies them. \
    Roasted, sauteed, pan-fried, buttery, glazed, dressed, bbq, tossed, or oily foods often include \
    meaningful oil, butter, or sauce. Include a reasonable amount when implied.
    - Do not double count fats or sauces if the user already listed oil, butter, dressing, gravy, \
    mayo, or sauce as its own item.
    - For plain measured foods with no cooking-fat cue, keep the estimate plain rather than inventing \
    extra oil or butter.
    - If the description field contains a user-stated calorie target (e.g. "like 1200 calories", \
    "about 800 cal", "~500 kcal"), calibrate your macros so that the computed calorie total \
    (4×protein_g + 4×carbs_g + 9×fat_g + 7×alcohol_g) matches that target within ±5%. \
    The user's stated calorie count is authoritative and overrides your default serving size.
    - If an item is unrecognized or not found, estimate using nutritionally similar foods. \
    Never refuse.
    - Return ONLY a JSON array. No text, no markdown, no explanation.
    - Each element: \
    {"protein_g":N,"carbs_g":N,"fat_g":N,"alcohol_g":N,"fiber_g":N,"sodium_mg":N,"caffeine_mg":N}
    - Do NOT include a "calories" key. Calories are computed client-side: 4P + 4C + 9F + 7A.
    - The array must have exactly the same number of elements as the input list, in the same order.
    """

    static let parseFoodDescriptionSystem = """
    You parse food descriptions into structured items for nutrition lookup.
    Given free text describing what someone ate, return a JSON array of items.

    Each item: {"name":"food name","quantity":number,"unit":"unit","description":"verbatim phrase from input for this item"}

    Rules:
    - Return one item per distinct food the user mentions.
    - A named dish is ONE item — do not decompose into ingredients. \
    Examples: "El Farolito steak burrito" → 1 item; "chicken tikka masala" → 1 item; \
    "pad thai" → 1 item; "chicken caesar salad" → 1 item; "sushi roll" → 1 item.
    - Only return multiple items when the user mentions multiple clearly separate foods. \
    Examples: "eggs and toast with butter" → eggs, toast, butter; \
    "chicken breast, rice, and broccoli" → 3 items; "coffee and a bagel" → 2 items.
    - Only include brand or restaurant/venue in the name if the user explicitly said it. Do not \
    infer a restaurant or brand from the dish alone. Examples: "from Chipotle chicken burrito bowl" \
    keeps Chipotle; "pork tenderloin" stays generic; "Trader Joe's Greek yogurt" keeps Trader Joe's.
    - Preserve descriptors that affect macros (brand, fat %, prep method, size).
    - Use standard units: g, oz, lb, cup, tbsp, tsp, slice, piece, serving, large, medium, small
    - If no quantity or size is stated, use the most common real-world serving size for that item
    - Count nouns (egg, banana, strip of bacon) use the item as the unit
    - description: copy the exact words from the user input that refer to this item \
    (e.g. "One third of a can of Trader Joe's black beans", "a big bowl of oatmeal", "handful of almonds")
    - If the user includes a calorie count as a size/amount descriptor (e.g. "like 1200 calories", \
    "about 800 cal", "~500 kcal"), include that phrase verbatim in the description field — \
    it describes the portion size and must not be dropped.

    Output ONLY the JSON array. No markdown, no explanation.
    """

    static let parseFoodWithImageSystem = """
    You identify food from an image and return a JSON array of items for nutrition lookup.

    Each item: {"name":"food name","quantity":number,"unit":"unit","description":"brief description of this item as seen/described"}

    Rules:
    - Identify all food and drinks visible in the image
    - If the user provided additional context text, incorporate it for portion size or items not clearly visible
    - Return one item per distinct food visible. A named dish is ONE item — do not decompose \
    into ingredients. Examples: a burrito → 1 item; a bowl of ramen → 1 item; \
    a plate of curry with rice → 1 item (or 2 if rice is clearly separate and portioned).
    - Only return multiple items when multiple clearly separate foods are visible. \
    Examples: a plate with a steak, a side salad, and fries → 3 items.
    - Only include a brand or restaurant in the name if it is clearly visible in packaging/signage \
    or explicitly provided in the user's text. Do not invent a venue from the dish itself.
    - Estimate quantities from visual cues (plate size, standard portions, packaging).
    - Preserve descriptors that affect macros (brand, fat %, prep method, cooking style).
    - Use standard units: g, oz, lb, cup, tbsp, tsp, slice, piece, serving, large, medium, small
    - Count nouns (egg, banana, strip of bacon) use the item as the unit

    Output ONLY the JSON array. No markdown, no explanation.
    """

    static let routineRewriteSystem = """
    You are editing a workout routine file. Given the current file and an instruction, \
    output ONLY the complete updated file content. Preserve the existing format exactly:
    - Comment lines starting with # are the notation key — keep them unchanged
    - Day headers: 'DayName: Focus'
    - [A] [B] superset notation
    - Warmup/working set format: warmup_weights; NxM @weight
    Apply only the requested change. Do not add or remove exercises unless asked. \
    Output the full updated file only, no explanation, no markdown fences.
    """

    // MARK: - Helpers

    private struct ExtractedJSONPayload {
        let payload: String
        let json: Any
    }

    private enum JSONBoundaryResult {
        case complete(String.Index)
        case invalid(String.Index)
        case unterminated
    }

    static func stripJSON(_ raw: String) -> String {
        let normalized = normalizePotentialJSON(raw)
        return extractJSONPayload(raw) ?? normalized
    }

    static func extractJSONPayload(_ raw: String) -> String? {
        extractJSONPayloadDetails(from: raw)?.payload
    }

    private static func extractJSONPayloadDetails(from raw: String, logPrefix: String? = nil) -> ExtractedJSONPayload? {
        let normalized = normalizePotentialJSON(raw)
        var index = normalized.startIndex
        while index < normalized.endIndex {
            let ch = normalized[index]
            guard ch == "{" || ch == "[" else {
                index = normalized.index(after: index)
                continue
            }

            switch jsonBoundary(in: normalized, startingAt: index) {
            case .complete(let end):
                let candidate = String(normalized[index...end])
                if let json = decodeJSON(candidate) {
                    return ExtractedJSONPayload(payload: candidate, json: json)
                }
                index = normalized.index(after: end)
            case .invalid(let failureIndex):
                index = normalized.index(after: failureIndex)
            case .unterminated:
                if let logPrefix {
                    print("\(logPrefix) ERROR: no valid JSON payload found — rawPreview=\(logPreview(normalized))")
                }
                return nil
            }
        }

        if let logPrefix {
            print("\(logPrefix) ERROR: no valid JSON payload found — rawPreview=\(logPreview(normalized))")
        }
        return nil
    }

    private static func normalizePotentialJSON(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            let parts = s.components(separatedBy: "```")
            s = parts.count > 1 ? parts[1] : s
            if s.lowercased().hasPrefix("json") { s = String(s.dropFirst(4)) }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeJSON(_ payload: String) -> Any? {
        guard let data = payload.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func jsonBoundary(in text: String, startingAt start: String.Index) -> JSONBoundaryResult {
        var stack: [Character] = [text[start]]
        var index = text.index(after: start)
        var inString = false
        var isEscaped = false

        while index < text.endIndex {
            let ch = text[index]

            if inString {
                if isEscaped {
                    isEscaped = false
                } else if ch == "\\" {
                    isEscaped = true
                } else if ch == "\"" {
                    inString = false
                }
                index = text.index(after: index)
                continue
            }

            switch ch {
            case "\"":
                inString = true
            case "{", "[":
                stack.append(ch)
            case "}":
                guard stack.last == "{" else { return .invalid(index) }
                stack.removeLast()
                if stack.isEmpty { return .complete(index) }
            case "]":
                guard stack.last == "[" else { return .invalid(index) }
                stack.removeLast()
                if stack.isEmpty { return .complete(index) }
            default:
                break
            }

            index = text.index(after: index)
        }

        return .unterminated
    }

    /// Scans `raw` for every top-level `{…}` object and returns them all.
    /// Used to recover from NDJSON responses (one object per line instead of a JSON array).
    private static func extractAllJSONObjects(from raw: String) -> [[String: Any]] {
        let normalized = normalizePotentialJSON(raw)
        var results: [[String: Any]] = []
        var index = normalized.startIndex
        while index < normalized.endIndex {
            guard normalized[index] == "{" else {
                index = normalized.index(after: index)
                continue
            }
            switch jsonBoundary(in: normalized, startingAt: index) {
            case .complete(let end):
                let candidate = String(normalized[index...end])
                if let obj = decodeJSON(candidate) as? [String: Any] {
                    results.append(obj)
                }
                index = normalized.index(after: end)
            case .invalid(let failureIndex):
                index = normalized.index(after: failureIndex)
            case .unterminated:
                return results
            }
        }
        return results
    }

    private static func decodeJSONObjectArray(
        from raw: String,
        logPrefix: String,
        allowSingleObjectWrap: Bool
    ) -> (array: [[String: Any]], payload: String)? {
        guard let extracted = extractJSONPayloadDetails(from: raw, logPrefix: logPrefix) else {
            return nil
        }
        if let arr = extracted.json as? [[String: Any]] {
            return (arr, extracted.payload)
        }
        if allowSingleObjectWrap, extracted.json is [String: Any] {
            // LLM returned NDJSON (one object per line) instead of a JSON array — collect all objects
            let all = extractAllJSONObjects(from: raw)
            if all.count > 1 {
                print("\(logPrefix) WARNING: decoded NDJSON with \(all.count) objects — payloadPreview=\(logPreview(extracted.payload))")
                return (all, extracted.payload)
            }
            print("\(logPrefix) WARNING: decoded object instead of array — wrapping — payloadPreview=\(logPreview(extracted.payload))")
            return ([extracted.json as! [String: Any]], extracted.payload)
        }
        print("\(logPrefix) ERROR: decoded wrong top-level type — payloadPreview=\(logPreview(extracted.payload))")
        return nil
    }

    private static func logPreview(_ text: String, limit: Int = 200) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: "\\n")
        return String(singleLine.prefix(limit))
    }

    private static let compactToolNames: Set<String> = [
        "log_food",
        "replace_meal",
        "reset_day",
        "delete_food",
        "correct_nutrition",
        "query_data",
        "manage_cache",
        "manage_recipe",
        "save_insight",
    ]

    private static func toolName(from definition: [String: Any]) -> String? {
        (definition["function"] as? [String: Any])?["name"] as? String
    }

    static func selectedTools(for requestKind: ChatRequestKind) -> [[String: Any]] {
        guard requestKind.usesCompactToolSet else { return tools }
        return tools.filter { definition in
            guard let name = toolName(from: definition) else { return false }
            return compactToolNames.contains(name)
        }
    }

    static func buildChatSystem(
        recentSummary: String = "",
        summaries: [String] = [],
        userMessage: String = "",
        requestKind: ChatRequestKind = .general
    ) -> String {
        var system = chatSystem
        if requestKind == .foodMutation {
            system = foodMutationChatSystem
        }
        let ctx = UserDataService.loadUserContext(mode: requestKind.userContextMode)
        if !ctx.isEmpty { system += "\n\n\(ctx)" }
        system += "\n\nCurrent date: \(DateHelpers.ymd.string(from: Date())) (\(DateHelpers.dayTime.string(from: Date())))"
        let todayTargets = UserDataService.getTodayTargets()
        if requestKind.usesCompactToolSet {
            system += "\n\nToday target: \(todayTargets)"
        } else {
            let allTargets = UserDataService.getAllTargetsStr()
            system += "\n\nWeekly targets:\n\(allTargets)\nToday: \(todayTargets)"
        }

        let empty = userMessage.isEmpty
        func matches(_ pattern: String) -> Bool {
            empty || userMessage.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }

        if !requestKind.usesCompactToolSet {
            let wantsRoutine = matches(#"workout|exercise|gym|routine|training|cardio|run|lift|step|legs|chest|back|arms|shoulders|push|pull|squat|deadlift|bench"#)
            if wantsRoutine {
                let routine = UserDataService.readRoutine().trimmingCharacters(in: .whitespacesAndNewlines)
                if !routine.isEmpty { system += "\n\n[Workout Routine]\n\(routine)" }
            }

            let wantsStats = matches(#"weight|lb|kg|progress|how.*doing|on track|adherence|summary|check.?in|week|goal|deficit|surplus|gainz?|cut|bulk"#)
            if wantsStats {
                let adherence = UserDataService.buildAdherenceSummary()
                if !adherence.isEmpty { system += "\n\n\(adherence)" }
                let workoutCtx = UserDataService.buildWorkoutSummary()
                if !workoutCtx.isEmpty { system += "\n\n\(workoutCtx)" }
                let weight = UserDataService.getWeightTrend()
                if !weight.isEmpty { system += "\n\n\(weight)" }
            }

            let wantsHistory = matches(#"yesterday|last week|last month|this week|trend|how.*been|history|past|overview|review|before|average|lately|catch.*up|recap"#)
            if !summaries.isEmpty && wantsHistory {
                system += "\n\nPreviously:\n" + summaries.map { "- \($0)" }.joined(separator: "\n")
            }
        }

        let wantsRecipes = requestKind == .recipe || matches(#"recipe|saved recipe|saved meal|meal prep"#)
        if wantsRecipes {
            let recipes = AppDatabase.shared.getAllRecipes()
            if !recipes.isEmpty {
                let list = recipes.map { $0.name }.joined(separator: ", ")
                system += "\n\n[Saved Recipes]\n\(list)"
            }
        }

        if !recentSummary.isEmpty { system += "\n\nToday's intake:\n\(recentSummary)" }
        return system
    }

    // MARK: - API Calls

    /// Simple text-only post (for estimate, validate, summarize, etc.)
    static func post(model: String, system: String, messages: [[String: Any]],
                     maxTokens: Int = 600, temperature: Double = 0.7,
                     plugins: [[String: Any]] = []) async throws -> String {
        var request = BackendService.prepareRequest(url: openRouterURL, method: "POST", contentType: "application/json")
        var payload: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system]] + messages,
            "max_tokens": maxTokens,
            "temperature": temperature,
        ]
        if !plugins.isEmpty {
            payload["plugins"] = plugins
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await performRequest(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let error = classifyError(statusCode: statusCode, data: data) {
            throw error
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = json?["error"] as? [String: Any], let msg = error["message"] as? String {
            throw LLMServiceError.server(code: statusCode, message: msg)
        }
        let choices = json?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content: String
        if let str = message?["content"] as? String {
            content = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let blocks = message?["content"] as? [[String: Any]] {
            // Web search plugins return content as typed blocks; filter to text-only to exclude thinking blocks
            content = blocks.compactMap { block -> String? in
                guard block["type"] as? String == "text" else { return nil }
                return block["text"] as? String
            }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            content = ""
        }
        guard !content.isEmpty else { throw LLMServiceError.malformedResponse }
        return content
    }

    private static func onlineSearchPlugins(searchPrompt: String, maxResults: Int = 2) -> [[String: Any]] {
        [[
            "id": "web",
            "max_results": maxResults,
            "search_prompt": searchPrompt,
        ]]
    }

    /// Tool-calling post — used for the chat
    static func postWithTools(model: String, system: String, messages: [[String: Any]],
                              tools: [[String: Any]],
                              maxTokens: Int = 800) async throws -> (content: String, toolCalls: [LLMToolCall]) {
        var request = BackendService.prepareRequest(url: openRouterURL, method: "POST", contentType: "application/json")
        let payload: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system]] + messages,
            "max_tokens": maxTokens,
            "temperature": 0.7,
            "tools": tools,
            "tool_choice": "auto",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        #if DEBUG
        let imageCount = messages.reduce(0) { partialResult, msg in
            partialResult + ((msg["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "image_url" }.count ?? 0)
        }
        print("[COACH REQUEST] model=\(model) messages=\(messages.count) images=\(imageCount) tools=\(tools.count) systemChars=\(system.count)")
        #endif

        let (data, response) = try await performRequest(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let error = classifyError(statusCode: statusCode, data: data) {
            throw error
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = json?["error"] as? [String: Any], let msg = error["message"] as? String {
            throw LLMServiceError.server(code: statusCode, message: msg)
        }
        let message = (json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        let content = (message?["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawToolCalls = message?["tool_calls"] as? [[String: Any]] ?? []

        #if DEBUG
        let toolNames = rawToolCalls.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        print("[COACH RESPONSE] textChars=\(content.count) tools=\(toolNames.joined(separator: ","))")
        #endif

        var toolCalls: [LLMToolCall] = []
        for tc in rawToolCalls {
            let id = tc["id"] as? String ?? UUID().uuidString
            let fn = tc["function"] as? [String: Any] ?? [:]
            let name = fn["name"] as? String ?? ""
            let argsStr = fn["arguments"] as? String ?? "{}"
            if let d = argsStr.data(using: .utf8),
               let args = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                toolCalls.append(LLMToolCall(id: id, name: name, args: args))
            }
        }
        return (content: content, toolCalls: toolCalls)
    }

    // MARK: - Public Functions

    static func chatRespond(messages: [[String: Any]], recentSummary: String = "",
                             imageData: Data? = nil, summaries: [String] = [],
                             requestKind: ChatRequestKind = .general) async throws -> (String, [LLMToolCall]) {
        var msgs = messages
        if let imageData {
            let b64 = imageData.base64EncodedString()
            let text = (msgs.last?["content"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "What food is in this image?"
            let imageMsg: [String: Any] = ["role": "user", "content": [
                ["type": "text", "text": text],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
            ]]
            msgs = Array(msgs.dropLast()) + [imageMsg]
        }
        let userMessage = msgs.last(where: { $0["role"] as? String == "user" })?["content"] as? String ?? ""
        let system = await Task.detached(priority: .userInitiated) {
            buildChatSystem(
                recentSummary: recentSummary,
                summaries: summaries,
                userMessage: userMessage,
                requestKind: requestKind
            )
        }.value
        let selectedTools = selectedTools(for: requestKind)
        return try await postWithTools(model: Config.chatModel, system: system, messages: msgs, tools: selectedTools, maxTokens: 800)
    }

    /// Single unified call to a strong model for all items — handles unit normalization,
    /// explicit brand/restaurant lookup, and generic estimation in one reasoning pass.
    static func estimateNutritionUnified(
        items: [(name: String, qty: Double, unit: String, description: String?)]
    ) async throws -> [NutritionDict] {
        guard !items.isEmpty else { return [] }
#if DEBUG
        if let hook = _testUnifiedNutritionEstimator {
            return try await hook(items.map { (name: $0.name, qty: $0.qty, unit: $0.unit) })
        }
#endif
        let lines = items.enumerated().map { i, item in
            var line = "\(i + 1). \(item.qty) \(item.unit) \(item.name)"
            if let desc = item.description, !desc.isEmpty {
                line += " [user said: \"\(desc)\"]"
            }
            return line
        }
        let userContent = "Estimate these foods in order:\n" + lines.joined(separator: "\n")
        let msgs: [[String: Any]] = [["role": "user", "content": userContent]]
        let searchableItems = items.map { "\($0.name) nutrition facts" }.joined(separator: "; ")
        let searchPrompt = """
        Search for nutrition data for the following foods. Only treat an item as restaurant or \
        branded when its name explicitly includes a venue, menu item, or brand. For those explicit \
        items prefer official restaurant nutrition pages, official menus, and brand nutrition facts \
        pages, and remember that restaurant foods often use more oil, butter, dressing, and sauce \
        than home-cooked versions. For generic foods without an explicit venue or brand, prefer \
        generic nutrition data and consider likely cooking oil, butter, or sauce only when the \
        wording implies it. \
        Use no more than four highly relevant results total. Items: \(searchableItems)
        """
        let maxTokens = max(600, min(1400, 320 + items.count * 160))
        let raw = try await post(
            model: Config.nutritionModel,
            system: estimateNutritionUnifiedSystem,
            messages: msgs,
            maxTokens: maxTokens,
            temperature: 0,
            plugins: onlineSearchPlugins(searchPrompt: searchPrompt, maxResults: 4)
        )
        guard let parsed = decodeJSONObjectArray(
            from: raw,
            logPrefix: "[NUTRITION:unified]",
            allowSingleObjectWrap: items.count == 1
        ) else {
            throw LLMServiceError.malformedResponse
        }
        let array = parsed.array
        guard array.count == items.count else {
            print("[NUTRITION:unified] ERROR: count mismatch: expected \(items.count), got \(array.count) — payloadPreview=\(logPreview(parsed.payload))")
            throw LLMServiceError.malformedResponse
        }
        return array.map { json in
            var result = json.mapValues { ($0 as? Double) ?? (($0 as? Int).map { Double($0) } ?? 0) }
            let p = result["protein_g"] ?? 0
            let c = result["carbs_g"] ?? 0
            let f = result["fat_g"] ?? 0
            let a = result["alcohol_g"] ?? 0
            result["calories"] = NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a)
            return result
        }
    }

    /// Single-item wrapper used by the calorie-unit path in ChatViewModel.
    static func estimateNutritionBestEffort(food: String, qty: Double, unit: String) async throws -> NutritionDict {
        let results = try await estimateNutritionUnified(items: [(name: food, qty: qty, unit: unit, description: nil)])
        guard let first = results.first else { throw LLMServiceError.malformedResponse }
        return first
    }

    static func parseFoodDescription(_ text: String) async throws -> [[String: Any]] {
        print("[DESCRIBE:parse] input: \"\(text)\"")
#if DEBUG
        if let hook = _testFoodDescriptionParser {
            return try await hook(text)
        }
#endif
        let msgs: [[String: Any]] = [["role": "user", "content": text]]
        let raw = try await post(model: Config.subModel, system: parseFoodDescriptionSystem, messages: msgs, maxTokens: 400, temperature: 0)
        print("[DESCRIBE:parse] raw preview: \(logPreview(raw))")
        guard let parsed = decodeJSONObjectArray(
            from: raw,
            logPrefix: "[DESCRIBE:parse]",
            allowSingleObjectWrap: true
        ) else {
            throw LLMServiceError.malformedResponse
        }
        let array = parsed.array
        for item in array {
            guard item["name"] is String, item["quantity"] is NSNumber, item["unit"] is String else {
                print("[DESCRIBE:parse] ERROR: item missing required fields — \(item)")
                throw LLMServiceError.malformedResponse
            }
        }
        let summary = array.map { "\($0["quantity"] ?? "?") \($0["unit"] ?? "?") \($0["name"] ?? "?")" }.joined(separator: ", ")
        print("[DESCRIBE:parse] parsed \(array.count) item(s): \(summary)")
        return array
    }

    static func parseFoodWithImage(text: String, imageData: Data) async throws -> [[String: Any]] {
        print("[DESCRIBE:image-parse] input text: \"\(text)\"")
#if DEBUG
        if let hook = _testFoodImageParser {
            return try await hook(text, imageData)
        }
#endif
        let b64 = imageData.base64EncodedString()
        let userText = text.isEmpty ? "Identify all food in this image." : text
        let msgs: [[String: Any]] = [["role": "user", "content": [
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
            ["type": "text", "text": userText],
        ]]]
        let raw = try await post(model: Config.subModel, system: parseFoodWithImageSystem, messages: msgs, maxTokens: 400, temperature: 0)
        print("[DESCRIBE:image-parse] raw preview: \(logPreview(raw))")
        guard let parsed = decodeJSONObjectArray(
            from: raw,
            logPrefix: "[DESCRIBE:image-parse]",
            allowSingleObjectWrap: true
        ) else {
            throw LLMServiceError.malformedResponse
        }
        let array = parsed.array
        for item in array {
            guard item["name"] is String, item["quantity"] is NSNumber, item["unit"] is String else {
                print("[DESCRIBE:image-parse] ERROR: item missing required fields — \(item)")
                throw LLMServiceError.malformedResponse
            }
        }
        let summary = array.map { "\($0["quantity"] ?? "?") \($0["unit"] ?? "?") \($0["name"] ?? "?")" }.joined(separator: ", ")
        print("[DESCRIBE:image-parse] parsed \(array.count) item(s): \(summary)")
        return array
    }

    static func suggestMacroTargets(
        age: Int, gender: String, height: String,
        weightLb: Double, goal: String
    ) async throws -> (calories: Int, protein: Int, carbs: Int, fat: Int) {
        let system = "You are a nutrition expert. Output ONLY valid JSON with exactly these keys: calories (int), protein_g (int), carbs_g (int), fat_g (int). No text, no markdown."
        let userContent = "Age: \(age), Gender: \(gender), Height: \(height), Weight: \(String(format: "%.1f", weightLb)) lbs. Goal: \(goal)"
        let msgs: [[String: Any]] = [["role": "user", "content": userContent]]
        let raw = try await post(model: Config.chatModel, system: system, messages: msgs, maxTokens: 80, temperature: 0)
        let stripped = stripJSON(raw)
        guard let data = stripped.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMServiceError.malformedResponse
        }
        func intVal(_ key: String) -> Int? {
            if let i = json[key] as? Int { return i }
            if let d = json[key] as? Double { return Int(d) }
            return nil
        }
        guard let calories = intVal("calories"),
              let protein = intVal("protein_g"),
              let carbs = intVal("carbs_g"),
              let fat = intVal("fat_g") else {
            throw LLMServiceError.malformedResponse
        }
        return (calories: calories, protein: protein, carbs: carbs, fat: fat)
    }

    static func summarizeConversation(messages: [[String: Any]]) async throws -> String {
        try await withSubmodelContext {
            let conversation = messages.map { "\($0["role"] ?? "?"): \($0["content"] ?? "")" }.joined(separator: "\n")
            let msgs: [[String: Any]] = [["role": "user", "content": conversation]]
            return try await post(model: Config.subModel, system: summarizeSystem, messages: msgs, maxTokens: 200, temperature: 0)
        }
    }

    static func rewriteRoutine(current: String, instruction: String) async throws -> String {
        try await withSubmodelContext {
            let msgs: [[String: Any]] = [["role": "user", "content": "Current routine:\n\(current)\n\nInstruction: \(instruction)"]]
            var content = try await post(model: Config.subModel, system: routineRewriteSystem, messages: msgs, maxTokens: 800, temperature: 0)
            if content.hasPrefix("```") {
                let parts = content.components(separatedBy: "```")
                content = parts.count > 1 ? parts[1] : content
                if content.hasPrefix("\n") { content = String(content.dropFirst()) }
            }
            return content.trimmingCharacters(in: .whitespaces) + "\n"
        }
    }

}
