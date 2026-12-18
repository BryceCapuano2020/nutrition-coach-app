import SwiftUI
import Charts

struct GoalAdherenceBars: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    let targets: [Int: (Int, Int, Int, Int)]

    private func calorieTarget(for date: Date) -> Double {
        let weekday = (Calendar.current.component(.weekday, from: date) + 5) % 7
        return Double(targets[weekday]?.0 ?? 2500)
    }

    private var data: [(date: Date, calories: Double, over: Bool)] {
        let fmt = DateHelpers.ymd
        return dailyTotals.compactMap { t in
            guard let date = fmt.date(from: t.date) else { return nil }
            return (date: date, calories: t.calories, over: t.calories > calorieTarget(for: date))
        }
    }

    private var avgTarget: Double {
        let vals = targets.values.map { Double($0.0) }
        guard !vals.isEmpty else { return 2500 }
        return vals.reduce(0, +) / Double(vals.count)
    }

    var body: some View {
        if data.isEmpty {
            emptyState
        } else {
            Chart {
                ForEach(data, id: \.date) { point in
                    BarMark(
                        x: .value("Date", point.date, unit: .day),
                        y: .value("Calories", point.calories)
                    )
                    .foregroundStyle(point.over ? Color.red.opacity(0.7) : Color.green.opacity(0.7))
                    .cornerRadius(3)
                }
                RuleMark(y: .value("Goal", avgTarget))
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .annotation(position: .top, alignment: .trailing) {
                        Text("Goal").font(.caption2).foregroundStyle(.orange)
                    }
            }
            .frame(height: 160)
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                        .foregroundStyle(Color.secondary.opacity(0.3))
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .font(.caption2).foregroundStyle(Color.secondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                        .foregroundStyle(Color.secondary.opacity(0.4))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(String(format: "%.0f", v))
                                .font(.caption2).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        Text("No data yet")
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 120)
    }
}
