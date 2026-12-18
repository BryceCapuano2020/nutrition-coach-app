import Foundation

enum DescribeService {
    /// Full pipeline: parse free text → resolve nutrition → return
    static func describe(_ text: String) async throws -> ResolvedMealBatch {
        print("[DESCRIBE] describe() called: \"\(text)\"")
        let parsed = try await LLMService.parseFoodDescription(text)
        return try await resolveFromParsed(parsed, errorTag: "parsing")
    }

    /// Image + optional text → resolve nutrition
    static func describe(text: String, imageData: Data) async throws -> ResolvedMealBatch {
        print("[DESCRIBE] describe(image) called: text=\"\(text)\"")
        let parsed = try await LLMService.parseFoodWithImage(text: text, imageData: imageData)
        return try await resolveFromParsed(parsed, errorTag: "image parsing")
    }

    private static func resolveFromParsed(_ parsed: [[String: Any]], errorTag: String) async throws -> ResolvedMealBatch {
        let tuples: [(name: String, qty: Double, unit: String, description: String?)] = parsed.compactMap { item in
            guard let name = item["name"] as? String,
                  let unit = item["unit"] as? String else { return nil }
            let qty = (item["quantity"] as? Double) ?? Double(item["quantity"] as? Int ?? 1)
            let description = item["description"] as? String
            return (name: name, qty: qty, unit: unit, description: description)
        }
        guard !tuples.isEmpty else {
            print("[DESCRIBE] ERROR: no valid items after \(errorTag)")
            throw LLMServiceError.malformedResponse
        }
        print("[DESCRIBE] resolving nutrition for \(tuples.count) item(s): \(tuples.map { "\($0.qty) \($0.unit) \($0.name)" }.joined(separator: ", "))")
        let batch = await resolveNutrition(items: tuples)
        var metrics = batch.metrics
        metrics.parseItemCount = tuples.count
        for r in batch.items {
            let kcal = Int(r.nutrition["calories"] ?? 0)
            let p = Int(r.nutrition["protein_g"] ?? 0)
            let c = Int(r.nutrition["carbs_g"] ?? 0)
            let f = Int(r.nutrition["fat_g"] ?? 0)
            print("[DESCRIBE] result: \(r.quantity) \(r.unit) \(r.name) → \(kcal) kcal P\(p) C\(c) F\(f) [\(r.source)]")
        }
        return ResolvedMealBatch(items: batch.items, metrics: metrics)
    }

    /// Resolve nutrition for pre-structured items (shared between Describe and ChatViewModel).
    static func resolveNutrition(items: [(name: String, qty: Double, unit: String, description: String?)]) async -> ResolvedMealBatch {
        let current = BackendRequestTracing.current?.withItemCount(items.count)
        if let current {
            return await BackendRequestTracing.$current.withValue(current) {
                await resolveNutritionWithTracing(items: items)
            }
        }
        return await resolveNutritionWithTracing(items: items)
    }

    private static func resolveNutritionWithTracing(items: [(name: String, qty: Double, unit: String, description: String?)]) async -> ResolvedMealBatch {
        var metrics = FoodFlowMetrics()
        var resolvedByIndex: [Int: (nutrition: NutritionDict, source: String)] = [:]
        var missIndices: [Int] = []

        // Check cache for each item (synchronous, no task group needed)
        for (i, item) in items.enumerated() {
            if let cached = NutritionService.getNutritionCachedOnly(food: item.name, qty: item.qty, unit: item.unit) {
                print("[DESCRIBE:resolve] cache hit[\(i)]: \(item.name) kcal=\(Int(cached.nutrition["calories"] ?? 0))")
                resolvedByIndex[i] = (cached.nutrition, cached.source.rawValue)
            } else {
                missIndices.append(i)
            }
        }

        // One unified LLM call for all cache misses
        if !missIndices.isEmpty {
            let missItems = missIndices.map { i in (name: items[i].name, qty: items[i].qty, unit: items[i].unit, description: items[i].description) }
            print("[DESCRIBE:resolve] \(missIndices.count) cache miss(es), calling estimateNutritionUnified: \(missItems.map(\.name).joined(separator: ", "))")
            do {
                let estimated = try await LLMService.estimateNutritionUnified(items: missItems)
                for (offset, i) in missIndices.enumerated() {
                    let nutr = estimated[offset]
                    print("[DESCRIBE:resolve] unified[\(i)]: \(items[i].name) kcal=\(Int(nutr["calories"] ?? 0))")
                    resolvedByIndex[i] = (nutr, NutritionSource.llmEstimate.rawValue)
                }
            } catch {
                print("[DESCRIBE:resolve] estimateNutritionUnified FAILED: \(error)")
                for i in missIndices {
                    resolvedByIndex[i] = (NutritionService.zeroNutrition(), NutritionSource.error.rawValue)
                }
            }
        }

        // Assemble in original order
        let resolvedItems: [ResolvedMealItem] = items.indices.map { i in
            let item = items[i]
            let (nutr, source) = resolvedByIndex[i] ?? (NutritionService.zeroNutrition(), NutritionSource.error.rawValue)
            metrics.recordResolvedSource(source)
            return ResolvedMealItem(name: item.name, quantity: item.qty, unit: item.unit, nutrition: nutr, source: source)
        }

        return ResolvedMealBatch(items: resolvedItems, metrics: metrics)
    }
}
