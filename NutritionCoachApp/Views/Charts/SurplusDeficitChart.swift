import SwiftUI
import Charts

struct SurplusDeficitChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    let targets: [Int: (Int, Int, Int, Int)]

    private func calorieTarget(for date: Date) -> Double {
        let weekday = (Calendar.current.component(.weekday, from: date) + 5) % 7
        return Double(targets[weekday]?.0 ?? 2500)
    }

    private var data: [(date: Date, delta: Double)] {
        let fmt = DateHelpers.ymd
        return dailyTotals.compactMap { t in
            guard let date = fmt.date(from: t.date) else { return nil }
            return (date: date, delta: t.calories - calorieTarget(for: date))
        }
    }

    private var yDomain: ClosedRange<Double> {
        let vals = data.map(\.delta)
        guard let lo = vals.min(), let hi = vals.max() else { return -500...500 }
        let pad = max(max(abs(lo), abs(hi)) * 0.2, 50)
        return (min(lo, 0) - pad)...(max(hi, 0) + pad)
    }

    var body: some View {
        if data.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    RuleMark(y: .value("Zero", 0))
                        .foregroundStyle(Color.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))

                    ForEach(data, id: \.date) { point in
                        BarMark(
                            x: .value("Date", point.date, unit: .day),
                            yStart: .value("Start", min(point.delta, 0)),
                            yEnd: .value("End", max(point.delta, 0))
                        )
                        .foregroundStyle(point.delta > 0 ? Color.red.opacity(0.7) : Color.green.opacity(0.7))
                        .cornerRadius(3)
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

                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.green.opacity(0.7)).frame(width: 12, height: 7)
                        Text("Deficit").font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.red.opacity(0.7)).frame(width: 12, height: 7)
                        Text("Surplus").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
