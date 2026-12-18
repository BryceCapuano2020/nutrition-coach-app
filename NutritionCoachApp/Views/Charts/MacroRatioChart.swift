import SwiftUI
import Charts

struct MacroRatioChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]

    private struct MacroPoint: Identifiable {
        let id = UUID()
        let date: Date
        let macro: String
        let kcal: Double
    }

    private var chartData: [MacroPoint] {
        let fmt = DateHelpers.ymd
        return dailyTotals.compactMap { t -> [MacroPoint]? in
            guard let date = fmt.date(from: t.date) else { return nil }
            let totalKcal = t.proteinG * 4 + t.carbsG * 4 + t.fatG * 9
            guard totalKcal > 0 else { return nil }
            return [
                MacroPoint(date: date, macro: "Fat",     kcal: t.fatG * 9),
                MacroPoint(date: date, macro: "Carbs",   kcal: t.carbsG * 4),
                MacroPoint(date: date, macro: "Protein", kcal: t.proteinG * 4),
            ]
        }.flatMap { $0 }
    }

    private func color(for macro: String) -> Color {
        switch macro {
        case "Protein": return .blue
        case "Carbs":   return .green
        default:        return .yellow
        }
    }

    var body: some View {
        if chartData.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart(chartData) { point in
                    AreaMark(
                        x: .value("Date", point.date),
                        y: .value("kcal", point.kcal),
                        stacking: .normalized
                    )
                    .foregroundStyle(by: .value("Macro", point.macro))
                    .interpolationMethod(.catmullRom)
                }
                .chartForegroundStyleScale([
                    "Protein": Color.blue.opacity(0.8),
                    "Carbs":   Color.green.opacity(0.8),
                    "Fat":     Color.yellow.opacity(0.8),
                ])
                .chartLegend(position: .bottom, alignment: .leading)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0.0, 0.25, 0.5, 0.75, 1.0]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.3))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(String(format: "%.0f%%", v * 100))
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .weekOfYear)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.3))
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            .font(.caption2).foregroundStyle(Color.secondary)
                    }
                }
                .frame(height: 160)
            }
        }
    }
}
