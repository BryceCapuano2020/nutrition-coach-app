import Foundation

enum OpenFoodFactsService {
    static func lookupBarcode(_ code: String) async -> (name: String, servingG: Double, nutrition: NutritionDict)? {
        guard let url = URL(string: "https://world.openfoodfacts.org/api/v0/product/\(code).json") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? Int == 1,
              let product = json["product"] as? [String: Any],
              let nutriments = product["nutriments"] as? [String: Any] else { return nil }
        let kcal: Double
        if let v = nutriments["energy-kcal_100g"] as? Double { kcal = v }
        else if let v = nutriments["energy-kcal_100g"] as? Int { kcal = Double(v) }
        else if let kj = nutriments["energy_100g"] as? Double { kcal = kj / 4.184 }
        else if let kj = nutriments["energy_100g"] as? Int { kcal = Double(kj) / 4.184 }
        else { return nil }
        let name = product["product_name"] as? String ?? "Unknown product"
        let servingG = (product["serving_size"] as? String).flatMap { parseServingGrams($0) } ?? 100.0
        let factor = servingG / 100.0
        return (
            name: name,
            servingG: servingG,
            nutrition: [
                "calories": kcal * factor,
                "protein_g": (nutriments["proteins_100g"] as? Double ?? 0) * factor,
                "carbs_g": (nutriments["carbohydrates_100g"] as? Double ?? 0) * factor,
                "fat_g": (nutriments["fat_100g"] as? Double ?? 0) * factor,
                "fiber_g": (nutriments["fiber_100g"] as? Double ?? 0) * factor,
                "sodium_mg": (nutriments["sodium_100g"] as? Double ?? 0) * factor * 1000,
                "caffeine_mg": (nutriments["caffeine_100g"] as? Double ?? 0) * factor,
            ]
        )
    }

    private static func parseServingGrams(_ str: String) -> Double? {
        let pattern = #"(\d+\.?\d*)\s*g\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)),
              let range = Range(match.range(at: 1), in: str) else { return nil }
        return Double(str[range])
    }
}
