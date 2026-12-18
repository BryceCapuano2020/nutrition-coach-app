import SwiftUI
import Charts

struct WeightTrendChart: View {
    let data: [(date: Date, value: Double)]

    private var rollingAvg: [(date: Date, value: Double)] {
        let sorted = data.sorted { $0.date < $1.date }
        return sorted.enumerated().map { i, point in
            let start = max(0, i - 6)
            let window = sorted[start...i]
            let avg = window.map(\.value).reduce(0, +) / Double(window.count)
            return (date: point.date, value: avg)
        }
    }

    private var yDomain: ClosedRange<Double> {
        let vals = data.map(\.value)
        guard let lo = vals.min(), let hi = vals.max() else { return 0...1 }
        let pad = max((hi - lo) * 0.3, 5)
        return max(lo - pad, 0)...(hi + pad)
    }

    var body: some View {
        if data.isEmpty {
            Text("No weight data yet — log your weight in Profile")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    ForEach(data, id: \.date) { point in
                        PointMark(
                            x: .value("Date", point.date),
                            y: .value("Weight", point.value)
                        )
                        .foregroundStyle(Color.indigo.opacity(0.4))
                        .symbolSize(25)
                    }
                    ForEach(rollingAvg, id: \.date) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Avg", point.value)
                        )
                        .foregroundStyle(Color.indigo)
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                .frame(height: 180)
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
                                Text(String(format: "%.1f", v))
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }

                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.indigo.opacity(0.4)).frame(width: 7, height: 7)
                        Text("Daily").font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        Capsule().fill(Color.indigo).frame(width: 14, height: 3)
                        Text("7-day avg").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
