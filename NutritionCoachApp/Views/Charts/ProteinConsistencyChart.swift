import SwiftUI
import Charts

struct ProteinConsistencyChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    let targetG: Double

    private var data: [(date: Date, protein: Double)] {
        let fmt = DateHelpers.ymd
        return dailyTotals.compactMap { t in
            guard let date = fmt.date(from: t.date) else { return nil }
            return (date: date, protein: t.proteinG)
        }
    }

    private var yDomain: ClosedRange<Double> {
        let vals = data.map(\.protein) + [targetG]
        let lo = vals.min() ?? 0
        let hi = vals.max() ?? targetG * 1.5
        let pad = max((hi - lo) * 0.2, targetG * 0.15)
        return max(lo - pad, 0)...(hi + pad)
    }

    var body: some View {
        if data.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            Chart {
                RuleMark(y: .value("Target", targetG))
                    .foregroundStyle(Color.blue.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .annotation(position: .top, alignment: .trailing) {
                        Text("Goal").font(.caption2).foregroundStyle(.blue)
                    }

                ForEach(data, id: \.date) { point in
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Protein", point.protein)
                    )
                    .foregroundStyle(Color.blue.opacity(0.2))
                    .interpolationMethod(.catmullRom)
                }

                ForEach(data, id: \.date) { point in
                    PointMark(
                        x: .value("Date", point.date),
                        y: .value("Protein", point.protein)
                    )
                    .foregroundStyle(point.protein >= targetG ? Color.blue : Color.blue.opacity(0.3))
                    .symbolSize(point.protein >= targetG ? 50 : 25)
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
                            Text(String(format: "%.0fg", v))
                                .font(.caption2).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
        }
    }
}
