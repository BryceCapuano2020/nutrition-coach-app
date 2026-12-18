import SwiftUI

struct MacroDonutChart: View {
    let dailyTotals: [AppDatabase.DailyTotal]
    var endDate: Date = Date()

    private struct Slice {
        let name: String
        let grams: Double
        let kcal: Double
        let color: Color
    }

    private var slices: [Slice] {
        let fmt = DateHelpers.ymd
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: endDate)
        let cutoff = calendar.date(byAdding: .day, value: -6, to: dayStart) ?? dayStart
        let upperBound = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let recent = dailyTotals.filter {
            guard let date = fmt.date(from: $0.date) else { return false }
            return date >= cutoff && date < upperBound
        }
        guard !recent.isEmpty else { return [] }
        let n = Double(recent.count)
        let protein = recent.map(\.proteinG).reduce(0, +) / n
        let carbs   = recent.map(\.carbsG).reduce(0, +) / n
        let fat     = recent.map(\.fatG).reduce(0, +) / n
        return [
            Slice(name: "Protein", grams: protein, kcal: protein * 4, color: .blue),
            Slice(name: "Carbs",   grams: carbs,   kcal: carbs * 4,   color: .green),
            Slice(name: "Fat",     grams: fat,     kcal: fat * 9,     color: .yellow),
        ].filter { $0.kcal > 0 }
    }

    private var avgDailyKcal: Double { slices.map(\.kcal).reduce(0, +) }

    var body: some View {
        if slices.isEmpty {
            Text("No data yet")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            let total = slices.map(\.kcal).reduce(0, +)
            HStack(spacing: 20) {
                ZStack {
                    // Canvas-based donut: no Metal pipeline, ~0ms first render
                    Canvas { context, size in
                        let cx = size.width / 2
                        let cy = size.height / 2
                        let outer = min(cx, cy)
                        let inner = outer * 0.62
                        var start = Angle.degrees(-90)
                        for slice in slices {
                            let sweep = Angle.degrees(360 * slice.kcal / total)
                            let end = start + sweep
                            var path = Path()
                            path.move(to: CGPoint(
                                x: cx + inner * CGFloat(cos(start.radians)),
                                y: cy + inner * CGFloat(sin(start.radians))
                            ))
                            path.addArc(center: CGPoint(x: cx, y: cy),
                                        radius: outer,
                                        startAngle: start,
                                        endAngle: end,
                                        clockwise: false)
                            path.addArc(center: CGPoint(x: cx, y: cy),
                                        radius: inner,
                                        startAngle: end,
                                        endAngle: start,
                                        clockwise: true)
                            path.closeSubpath()
                            context.fill(path, with: .color(slice.color))
                            start = end
                        }
                    }
                    .frame(width: 140, height: 140)

                    VStack(spacing: 1) {
                        Text(String(format: "%.0f", avgDailyKcal))
                            .font(.system(size: 20, weight: .bold))
                        Text("kcal / day")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(slices, id: \.name) { slice in
                        HStack(spacing: 6) {
                            Circle().fill(slice.color).frame(width: 9, height: 9)
                            Text(slice.name).font(.subheadline)
                            Spacer()
                            Text(String(format: "%.0fg", slice.grams))
                                .font(.subheadline).fontWeight(.medium)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
    }
}
