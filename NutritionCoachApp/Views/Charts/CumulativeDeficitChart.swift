import SwiftUI
import Charts

struct CumulativeDeficitChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    let targets: [Int: (Int, Int, Int, Int)]

    private func calorieTarget(for date: Date) -> Double {
        let weekday = (Calendar.current.component(.weekday, from: date) + 5) % 7
        return Double(targets[weekday]?.0 ?? 2500)
    }

    private var cumulativeData: [(date: Date, cumulative: Double)] {
        let fmt = DateHelpers.ymd
        let sorted = dailyTotals.compactMap { t -> (date: Date, calories: Double)? in
            guard let date = fmt.date(from: t.date) else { return nil }
            return (date: date, calories: t.calories)
        }.sorted { $0.date < $1.date }

        var running = 0.0
        return sorted.map { point in
            running += point.calories - calorieTarget(for: point.date)
            return (date: point.date, cumulative: running)
        }
    }

    private var yDomain: ClosedRange<Double> {
        let vals = cumulativeData.map(\.cumulative)
        guard let lo = vals.min(), let hi = vals.max() else { return -500...500 }
        let pad = max(max(abs(lo), abs(hi)) * 0.15, 50)
        return (min(lo, 0) - pad)...(max(hi, 0) + pad)
    }

    var body: some View {
        if cumulativeData.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    RuleMark(y: .value("Zero", 0))
                        .foregroundStyle(Color.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))

                    ForEach(cumulativeData, id: \.date) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Net kcal", point.cumulative)
                        )
                        .foregroundStyle(point.cumulative <= 0 ? Color.green : Color.red)
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2))

                        AreaMark(
                            x: .value("Date", point.date),
                            yStart: .value("Zero", 0),
                            yEnd: .value("Net kcal", point.cumulative)
                        )
                        .foregroundStyle(
                            (point.cumulative <= 0 ? Color.green : Color.red).opacity(0.08)
                        )
                        .interpolationMethod(.catmullRom)
                    }
                }
                .frame(height: 160)
                .chartYScale(domain: yDomain)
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
                                let prefix = v > 0 ? "+" : ""
                                Text("\(prefix)\(String(format: "%.0f", v))")
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }

                Text("Running total of calories vs. goal. Negative = net deficit.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
