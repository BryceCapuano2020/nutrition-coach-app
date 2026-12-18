import Foundation

struct NutritionLookupResult: Sendable {
    let nutrition: NutritionDict
    let source: NutritionSource
}

enum NutritionService {
    static func zeroNutrition() -> NutritionDict {
        [
            "calories": 0,
            "protein_g": 0,
            "carbs_g": 0,
            "fat_g": 0,
            "fiber_g": 0,
            "sodium_mg": 0,
            "caffeine_mg": 0,
        ]
    }

    private static func describeLookupError(_ error: Error) -> String {
        if let llmError = error as? LLMServiceError {
            switch llmError {
            case .timeout:
                return "timeout"
            case .rateLimited:
                return "rate_limited"
            case .unauthorized:
                return "unauthorized"
            case .unavailable:
                return "unavailable"
            case .malformedResponse:
                return "malformed_response"
            case .server(let code, let message):
                return "server_\(code) \(message)"
            }
        }
        return String(describing: error)
    }

    /// Three-tier cache lookup: exact qty → proportional scale (same unit) → cross-unit gram scale.
    /// Returns nil on full cache miss. Used by both public lookup functions.
    private static func performCacheLookup(food: String, qty: Double, unit: String, db: AppDatabase) -> NutritionLookupResult? {
        if let (cached, _) = try? db.getNutritionCache(foodName: food, quantity: qty, unit: unit) {
            return NutritionLookupResult(nutrition: cached, source: .cache)
        }

        if let (base, baseQty, _) = try? db.getNutritionCacheAnyQty(foodName: food, unit: unit), baseQty > 0 {
            let scale = qty / baseQty
            return NutritionLookupResult(nutrition: base.mapValues { $0 * scale }, source: .cache)
        }

        let reqUnit = unit.lowercased()
        if let reqGramsPerUnit = NutritionConstants.unitGrams[reqUnit],
           let (base, baseQty, baseUnit, _) = try? db.getNutritionCacheAnyUnit(foodName: food),
           let baseGramsPerUnit = NutritionConstants.unitGrams[baseUnit],
           baseQty > 0 {
            let reqGrams = qty * reqGramsPerUnit
            let baseGrams = baseQty * baseGramsPerUnit
            let scale = reqGrams / baseGrams
            return NutritionLookupResult(nutrition: base.mapValues { $0 * scale }, source: .cache)
        }

        return nil
    }

    /// Cache-only lookup — returns nil on miss, no LLM call. Used by DescribeService to batch misses.
    static func getNutritionCachedOnly(food: String, qty: Double, unit: String) -> NutritionLookupResult? {
        performCacheLookup(food: food, qty: qty, unit: unit, db: AppDatabase.shared)
    }

    /// Cache → LLM estimation
    static func getNutrition(food: String, qty: Double, unit: String) async -> NutritionLookupResult {
        if let cached = performCacheLookup(food: food, qty: qty, unit: unit, db: AppDatabase.shared) {
            return cached
        }

        do {
            let estimated = try await LLMService.estimateNutritionBestEffort(food: food, qty: qty, unit: unit)
            return NutritionLookupResult(nutrition: estimated, source: .llmEstimate)
        } catch {
            print("[NUTRITION] online lookup FAILED for \(qty) \(unit) \(food): \(describeLookupError(error))")
            return NutritionLookupResult(nutrition: zeroNutrition(), source: .error)
        }
    }
}
