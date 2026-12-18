import SwiftUI
import Charts

struct TrendChart: View {
    let data: [(date: Date, value: Double)]
    let unit: String
    var color: Color = .blue
    var comparisonData: [(date: Date, value: Double)]? = nil

    @State private var selectedPoint: (date: Date, value: Double)?
    @State private var tooltipX: CGFloat = 0

    // Fixed Y domain so scrubbing never causes rescaling
    private var yDomain: ClosedRange<Double> {
        var vals = data.map(\.value)
        if let comp = comparisonData { vals += comp.map(\.value) }
        guard let lo = vals.min(), let hi = vals.max() else { return 0...1 }
        let pad = max((hi - lo) * 0.25, hi * 0.15)
        return max(lo - pad, 0)...(hi + pad)
    }

    // Nearest comparison point to selected date (dates already shifted to overlay)
    private func nearestComparison(to date: Date) -> (date: Date, value: Double)? {
        comparisonData?.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if data.isEmpty {
                Text("No data for this range")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                Chart {
                    // Comparison series (previous period, dates shifted to overlay current)
                    if let comp = comparisonData {
                        ForEach(comp, id: \.date) { point in
                            LineMark(x: .value("Date", point.date), y: .value(unit, point.value))
                                .foregroundStyle(Color.secondary.opacity(0.45))
                                .interpolationMethod(.catmullRom)
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            AreaMark(
                                x: .value("Date", point.date),
                                yStart: .value(unit, yDomain.lowerBound),
                                yEnd: .value(unit, point.value)
                            )
                            .foregroundStyle(Color.secondary.opacity(0.04))
                            .interpolationMethod(.catmullRom)
                        }
                    }

                    // Current series
                    ForEach(data, id: \.date) { point in
                        LineMark(x: .value("Date", point.date), y: .value(unit, point.value))
                            .foregroundStyle(color)
                            .interpolationMethod(.catmullRom)
                        AreaMark(
                            x: .value("Date", point.date),
                            yStart: .value(unit, yDomain.lowerBound),
                            yEnd: .value(unit, point.value)
                        )
                        .foregroundStyle(color.opacity(0.08))
                        .interpolationMethod(.catmullRom)
                        PointMark(x: .value("Date", point.date), y: .value(unit, point.value))
                            .foregroundStyle(selectedPoint?.date == point.date ? color : color.opacity(0.5))
                            .symbolSize(selectedPoint?.date == point.date ? 60 : 20)
                    }
                }
                .frame(height: 180)
                .chartYScale(domain: yDomain)
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.4))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(String(format: "%.0f %@", v, unit))
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    let spanDays = data.count
                    AxisMarks(values: .stride(by: spanDays <= 10 ? .day : .weekOfYear)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.3))
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            .font(.caption2).foregroundStyle(Color.secondary)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        if let sel = selectedPoint {
                            let tooltipWidth: CGFloat = comparisonData != nil ? 140 : 90
                            let plotOriginX = geo[proxy.plotFrame!].origin.x
                            let plotWidth = geo[proxy.plotFrame!].width
                            let clampedX = min(max(tooltipX, plotOriginX + tooltipWidth / 2),
                                               plotOriginX + plotWidth - tooltipWidth / 2)
                            VStack(spacing: 2) {
                                Text(sel.date, format: .dateTime.month(.abbreviated).day())
                                    .font(.caption2).foregroundStyle(.secondary)
                                Text(String(format: "%.0f %@", sel.value, unit))
                                    .font(.caption).bold().foregroundStyle(color)
                                if let comp = nearestComparison(to: sel.date) {
                                    Text(String(format: "Prev: %.0f %@", comp.value, unit))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                            .frame(width: tooltipWidth)
                            .position(x: clampedX, y: 16)
                        }

                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let x = value.location.x - geo[proxy.plotFrame!].origin.x
                                        guard let date: Date = proxy.value(atX: x) else { return }
                                        if let nearest = data.min(by: {
                                            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                                        }) {
                                            selectedPoint = nearest
                                            tooltipX = value.location.x
                                        }
                                    }
                                    .onEnded { _ in selectedPoint = nil }
                            )
                    }
                }

                // Legend when comparison is active
                if comparisonData != nil {
                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 8, height: 8)
                            Text("Current").font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                            Text("Previous period").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
