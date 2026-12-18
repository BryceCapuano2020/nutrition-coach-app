import SwiftUI
import Charts

struct AdherenceScoreChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    let targets: [Int: (Int, Int, Int, Int)]

    private func score(for total: AppDatabase.DailyTotal, date: Date) -> Double {
        let weekday = (Calendar.current.component(.weekday, from: date) + 5) % 7
        let (kcal, protein, _, _) = targets[weekday] ?? (2500, 175, 250, 80)
        let calScore     = max(0.0, 1.0 - abs(total.calories  - Double(kcal))     / Double(kcal))
        let proteinScore = max(0.0, 1.0 - abs(total.proteinG  - Double(protein))  / Double(protein))
        return (calScore * 0.5 + proteinScore * 0.5) * 100
    }

    private var data: [(date: Date, score: Double)] {
        let fmt = DateHelpers.ymd
        return dailyTotals.compactMap { t in
            guard let date = fmt.date(from: t.date) else { return nil }
            return (date: date, score: score(for: t, date: date))
        }
    }

    var body: some View {
        if data.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    RuleMark(y: .value("Good", 80))
                        .foregroundStyle(Color.green.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .annotation(position: .top, alignment: .trailing) {
                            Text("80%").font(.caption2).foregroundStyle(.green.opacity(0.7))
                        }

                    ForEach(data, id: \.date) { point in
                        AreaMark(
                            x: .value("Date", point.date),
                            yStart: .value("Zero", 0),
                            yEnd: .value("Score", point.score)
                        )
                        .foregroundStyle(Color.teal.opacity(0.1))
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Score", point.score)
                        )
                        .foregroundStyle(Color.teal)
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2))

                        PointMark(
                            x: .value("Date", point.date),
                            y: .value("Score", point.score)
                        )
                        .foregroundStyle(point.score >= 80 ? Color.teal : Color.teal.opacity(0.35))
                        .symbolSize(point.score >= 80 ? 40 : 18)
                    }
                }
                .frame(height: 160)
                .chartYScale(domain: 0...100)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .weekOfYear)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.3))
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            .font(.caption2).foregroundStyle(Color.secondary)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.4))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(String(format: "%.0f%%", v))
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }

                Text("Calorie + protein goal adherence, averaged equally")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
