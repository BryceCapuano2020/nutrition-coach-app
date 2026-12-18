import SwiftUI

struct StatsStrip: View {
    let data: [(date: Date, value: Double)]
    let unit: String
    var goal: Double? = nil

    private var avg: Double? {
        guard !data.isEmpty else { return nil }
        return data.map(\.value).reduce(0, +) / Double(data.count)
    }

    private var best: Double? { data.map(\.value).max() }

    private var goalDays: (Int, Int)? {
        guard let g = goal, !data.isEmpty else { return nil }
        let met = data.filter { $0.value >= g }.count
        return (met, data.count)
    }

    // Consecutive days hitting goal counting backward from most recent
    private var streak: Int? {
        guard let g = goal else { return nil }
        let sorted = data.sorted { $0.date > $1.date }
        var count = 0
        for point in sorted {
            if point.value >= g { count += 1 } else { break }
        }
        return count > 0 ? count : nil
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let a = avg {
                    StatPill(label: "Avg", value: String(format: "%.0f %@", a, unit))
                }
                if let b = best {
                    StatPill(label: "Best", value: String(format: "%.0f %@", b, unit))
                }
                if let (met, total) = goalDays {
                    StatPill(label: "Goal days", value: "\(met) / \(total)")
                }
                if let s = streak {
                    StatPill(label: "Streak", value: "\(s)d", accent: true)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

private struct StatPill: View {
    let label: String
    let value: String
    var accent: Bool = false

    var body: some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(accent ? Color.orange : Color.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}
