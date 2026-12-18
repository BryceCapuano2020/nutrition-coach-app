import SwiftUI
import Charts

struct TrendChartView: View {
    @State private var dateRange = ChartDateRange()
    @State private var showComparison = false
    @State private var selectedMetric: MetricOption = .calories

    @State private var allDailyTotals: [AppDatabase.DailyTotal] = []
    @State private var previousTotals: [AppDatabase.DailyTotal] = []
    @State private var weightTrend: [(date: Date, value: Double)] = []
    @State private var workoutLogs: [WorkoutLog] = []
    @State private var foodLogs: [FoodLog] = []
    @State private var targets: [Int: (Int, Int, Int, Int)] = [:]

    private var avgProteinTarget: Double {
        let vals = targets.values.map { Double($0.1) }
        guard !vals.isEmpty else { return 175 }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private var avgCalorieTarget: Double {
        let vals = targets.values.map { Double($0.0) }
        guard !vals.isEmpty else { return 2500 }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private var chartData: [(date: Date, value: Double)] {
        let fmt = DateHelpers.ymd
        if selectedMetric == .weight {
            return weightTrend.filter { $0.date >= dateRange.start && $0.date <= dateRange.end }
        }
        return allDailyTotals.compactMap { t in
            fmt.date(from: t.date).map { date in (date: date, value: value(from: t)) }
        }
    }

    private func value(from t: AppDatabase.DailyTotal) -> Double {
        switch selectedMetric {
        case .calories:  return t.calories
        case .protein:   return t.proteinG
        case .carbs:     return t.carbsG
        case .fat:       return t.fatG
        case .alcohol:   return t.alcoholG
        case .fiber:     return t.fiberG
        case .sodium:    return t.sodiumMg
        case .caffeine:  return t.caffeineMg
        case .weight:    return 0
        }
    }

    // Previous period data shifted forward to overlay current period on the same X axis
    private var comparisonChartData: [(date: Date, value: Double)]? {
        guard showComparison else { return nil }
        let shift = dateRange.duration
        let fmt = DateHelpers.ymd

        if selectedMetric == .weight {
            let prevStart = dateRange.previousStart
            let prevEnd = dateRange.previousEnd
            return weightTrend
                .filter { $0.date >= prevStart && $0.date < prevEnd }
                .map { (date: $0.date.addingTimeInterval(shift), value: $0.value) }
        }

        return previousTotals.compactMap { t in
            fmt.date(from: t.date).map { date in
                (date: date.addingTimeInterval(shift), value: value(from: t))
            }
        }
    }

    private var metricGoal: Double? {
        switch selectedMetric {
        case .calories: return avgCalorieTarget
        case .protein:  return avgProteinTarget
        default:        return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Global date range control
                ChartCard {
                    DateRangeBar(range: $dateRange)
                }

                // Metric trend + stats + comparison
                ChartCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            metricPicker
                            Spacer()
                            Button {
                                withAnimation { showComparison.toggle() }
                            } label: {
                                Label(showComparison ? "Comparing" : "Compare",
                                      systemImage: showComparison ? "chart.xyaxis.line" : "arrow.left.arrow.right")
                                    .font(.caption)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(showComparison ? Color.secondary.opacity(0.2) : Color(.tertiarySystemGroupedBackground),
                                                in: Capsule())
                                    .foregroundStyle(showComparison ? .primary : .secondary)
                            }
                        }

                        StatsStrip(data: chartData, unit: selectedMetric.unit, goal: metricGoal)

                        TrendChart(
                            data: chartData,
                            unit: selectedMetric.unit,
                            color: selectedMetric.color,
                            comparisonData: comparisonChartData
                        )
                    }
                }

                ChartCard(title: "Calorie Goal Adherence") {
                    GoalAdherenceBars(dailyTotals: allDailyTotals, targets: targets)
                }

                ChartCard(title: "Daily Surplus / Deficit") {
                    SurplusDeficitChart(dailyTotals: allDailyTotals, targets: targets)
                }

                ChartCard(title: "Cumulative Net Calories") {
                    CumulativeDeficitChart(dailyTotals: allDailyTotals, targets: targets)
                }

                ChartCard(title: "Weight Trend") {
                    WeightTrendChart(data: weightTrend.filter {
                        $0.date >= dateRange.start && $0.date <= dateRange.end
                    })
                }

                ChartCard(title: "Protein Consistency") {
                    ProteinConsistencyChart(dailyTotals: allDailyTotals, targetG: avgProteinTarget)
                }

                ChartCard(title: "Adherence Score") {
                    AdherenceScoreChart(dailyTotals: allDailyTotals, targets: targets)
                }

                ChartCard(title: "Macro Ratio") {
                    MacroRatioChart(dailyTotals: allDailyTotals)
                }

                ChartCard(title: "Workout Volume") {
                    WorkoutVolumeChart(workouts: workoutLogs)
                }

                ChartCard(title: "Meal Timing (14 days)") {
                    MealTimingHeatmap(foodLogs: foodLogs)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Trends")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAll() }
        .onChange(of: dateRange) { _, _ in Task { await reloadRangeData() } }
        .onChange(of: showComparison) { _, on in if on { Task { await loadPreviousPeriod() } } }
        .onReceive(NotificationCenter.default.publisher(for: .goalsDidChange)) { _ in
            Task {
                targets = await Task.detached(priority: .userInitiated) {
                    UserDataService.parseTargets()
                }.value
            }
        }
    }

    private var metricPicker: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(MetricOption.allCases, id: \.self) { option in
                    Button(option.rawValue) { selectedMetric = option }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(selectedMetric.rawValue).fontWeight(.semibold)
                    Image(systemName: "chevron.down").font(.caption)
                }
                .foregroundStyle(selectedMetric.color)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(selectedMetric.color.opacity(0.1), in: Capsule())
            }
            Text("per day").foregroundStyle(.secondary)
        }
        .font(.system(size: 15))
    }

    // MARK: - Data Loading

    private func loadAll() async {
        async let t = Task.detached(priority: .userInitiated) { UserDataService.parseTargets() }.value
        async let w = Task.detached(priority: .userInitiated) { try? AppDatabase.shared.getRecentWorkouts(days: 90) }.value
        async let f = Task.detached(priority: .userInitiated) { try? AppDatabase.shared.getRecentLogs(days: 14) }.value
        async let d = Task.detached(priority: .userInitiated) {
            try? AppDatabase.shared.getDailyTotals(from: ChartDateRange().start, to: Date())
        }.value
        async let wh = Task.detached(priority: .userInitiated) { try? AppDatabase.shared.getWeightHistory() }.value

        targets = await t
        workoutLogs = await w ?? []
        foodLogs = await f ?? []
        allDailyTotals = await d ?? []
        if let wh = await wh {
            weightTrend = wh.compactMap { entry in
                DateHelpers.ymd.date(from: entry.date).map { (date: $0, value: entry.weightLb) }
            }
        }
    }

    private func reloadRangeData() async {
        let start = dateRange.start
        let end = dateRange.end
        let result = await Task.detached(priority: .userInitiated) {
            try? AppDatabase.shared.getDailyTotals(from: start, to: end)
        }.value
        allDailyTotals = result ?? []
        if showComparison { await loadPreviousPeriod() }
    }

    private func loadPreviousPeriod() async {
        let start = dateRange.previousStart
        let end = dateRange.previousEnd
        let result = await Task.detached(priority: .userInitiated) {
            try? AppDatabase.shared.getDailyTotals(from: start, to: end)
        }.value
        previousTotals = result ?? []
    }
}
