import SwiftUI
import Charts

struct WorkoutVolumeChart: View {
    let workouts: [WorkoutLog]

    private struct Point: Identifiable {
        let id: Int64
        let date: Date
        let minutes: Double
    }

    private var data: [Point] {
        workouts.compactMap { w in
            guard let date = DateHelpers.ymd.date(from: w.date) else { return nil }
            return Point(id: w.id ?? 0, date: date, minutes: Double(w.durationMin ?? 0))
        }
    }

    var body: some View {
        if data.isEmpty {
            Text("No workouts logged yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            Chart(data) { point in
                BarMark(
                    x: .value("Date", point.date, unit: .day),
                    y: .value("Minutes", point.minutes)
                )
                .foregroundStyle(Color.purple.opacity(0.7))
                .cornerRadius(3)
            }
            .frame(height: 140)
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
                            Text(String(format: "%.0f min", v))
                                .font(.caption2).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
        }
    }
}
