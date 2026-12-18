import Foundation

enum NutritionConstants {
    static let unitGrams: [String: Double] = [
        "g": 1.0, "gram": 1.0, "grams": 1.0,
        "kg": 1000.0,
        "oz": 28.35, "ounce": 28.35, "ounces": 28.35,
        "lb": 453.6, "pound": 453.6, "pounds": 453.6,
        "ml": 1.0, "milliliter": 1.0, "milliliters": 1.0,
        "fl oz": 29.57, "fluid oz": 29.57,
        "tbsp": 15.0, "tablespoon": 15.0, "tablespoons": 15.0,
        "tsp": 5.0, "teaspoon": 5.0, "teaspoons": 5.0,
    ]

    static func computeCalories(proteinG p: Double, carbsG c: Double, fatG f: Double, alcoholG a: Double = 0) -> Double {
        4 * p + 4 * c + 9 * f + 7 * a
    }
}
