import SwiftUI

struct MealTimingHeatmap: View {
    let foodLogs: [FoodLog]

    private let slots    = ["Breakfast", "Lunch", "Dinner", "Snacks"]
    private let slotKeys = ["breakfast", "lunch",  "dinner", "snacks"]
    private let colors: [Color] = [.orange, .green, .blue, .purple]

    private var recentDates: [String] {
        (0..<14).compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: Date())
        }
        .map { DateHelpers.ymd.string(from: $0) }
        .reversed()
    }

    private var logSet: Set<String> {
        Set(foodLogs.compactMap { log in
            guard let meal = log.mealTime else { return nil }
            return "\(log.date)_\(meal.lowercased())"
        })
    }

    var body: some View {
        if foodLogs.isEmpty {
            Text("No meal data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                // Header
                HStack(spacing: 4) {
                    Text("").frame(width: 34)
                    ForEach(Array(slots.enumerated()), id: \.offset) { i, slot in
                        Text(String(slot.prefix(3)))
                            .font(.caption2).fontWeight(.medium)
                            .foregroundStyle(colors[i])
                            .frame(maxWidth: .infinity)
                    }
                }

                // Rows
                ForEach(recentDates, id: \.self) { date in
                    HStack(spacing: 4) {
                        Text(shortDate(date))
                            .font(.caption2).foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)

                        ForEach(Array(slotKeys.enumerated()), id: \.offset) { i, key in
                            let logged = logSet.contains("\(date)_\(key)")
                            RoundedRectangle(cornerRadius: 4)
                                .fill(logged ? colors[i].opacity(0.75) : Color.secondary.opacity(0.1))
                                .frame(maxWidth: .infinity, minHeight: 22)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func shortDate(_ ymd: String) -> String {
        guard let date = DateHelpers.ymd.date(from: ymd) else { return "" }
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: date)
    }
}
