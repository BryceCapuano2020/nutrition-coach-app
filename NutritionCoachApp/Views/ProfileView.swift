import SwiftUI

enum MetricOption: String, CaseIterable {
    case calories = "Calories"
    case protein = "Protein"
    case carbs = "Carbs"
    case fat = "Fat"
    case alcohol = "Alcohol"
    case fiber = "Fiber"
    case sodium = "Sodium"
    case caffeine = "Caffeine"
    case weight = "Weight"

    var unit: String {
        switch self {
        case .calories: return "kcal"
        case .protein, .carbs, .fat, .alcohol, .fiber: return "g"
        case .sodium, .caffeine: return "mg"
        case .weight: return "lbs"
        }
    }

    var color: Color {
        switch self {
        case .calories: return .orange
        case .protein: return .blue
        case .carbs: return .green
        case .fat: return .yellow
        case .alcohol: return .purple
        case .fiber: return .brown
        case .sodium: return .red
        case .caffeine: return .teal
        case .weight: return .indigo
        }
    }
}

struct ProfileView: View {
    var isPresented: Binding<Bool>
    var preloadChartData: Bool = false
    var onBaseReady: () -> Void = {}
    var onFullReady: () -> Void = {}

    @State private var todayTarget: (kcal: Int, protein: Int, carbs: Int, fat: Int) = (2500, 175, 250, 80)
    @State private var allDailyTotals: [AppDatabase.DailyTotal] = []
    @State private var weightTrend: [(date: Date, value: Double)] = []
    @State private var selectedDayLabel = DateHelpers.displayShort.string(from: Date())
    @State private var includeTodayInMacroChart = false
    @State private var didLoadBaseData = false
    @State private var didLoadChartData = false
    @State private var didReportBaseReady = false
    @State private var didReportFullReady = false

    private var macroChartDailyTotals: [AppDatabase.DailyTotal] {
        guard !includeTodayInMacroChart else { return allDailyTotals }
        let today = DateHelpers.ymd.string(from: Date())
        return allDailyTotals.filter { $0.date != today }
    }

    private var macroChartEndDate: Date {
        guard !includeTodayInMacroChart,
              let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) else {
            return Date()
        }
        return yesterday
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ChartCard(title: "7-Day Macro Split") {
                        MacroDonutChart(
                            dailyTotals: macroChartDailyTotals,
                            endDate: macroChartEndDate
                        )
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    NavigationLink("More Trends") {
                        TrendChartView()
                    }
                }

                Section("Today's Goals") {
                    LabeledContent("Day", value: selectedDayLabel)
                    LabeledContent("Calories", value: "\(todayTarget.kcal) kcal")
                    LabeledContent("Protein", value: "\(todayTarget.protein) g")
                    LabeledContent("Carbs", value: "\(todayTarget.carbs) g")
                    LabeledContent("Fat", value: "\(todayTarget.fat) g")
                    NavigationLink("Edit Weekly Goals") {
                        GoalsEditView()
                    }
                }

                Section {
                    NavigationLink("Log Weight") {
                        LogWeightView()
                    }
                    NavigationLink("Workout Routine") {
                        WorkoutRoutineEditView()
                    }
                    NavigationLink("Diagnostics") {
                        APISettingsView()
                    }
                }

                Section("Data") {
                    NavigationLink("Saved Recipes") {
                        SavedRecipesView()
                    }
                    NavigationLink("Nutrition Cache") {
                        NutritionCacheView()
                    }
                }
            }
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) { isPresented.wrappedValue = false }
                    } label: {
                        Image(systemName: "chevron.left")
                            .fontWeight(.semibold)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
            .task {
                await loadBaseIfNeeded()
                if preloadChartData {
                    await loadChartDataIfNeeded()
                }
            }
            .onChange(of: preloadChartData) { _, shouldPreload in
                guard shouldPreload else { return }
                Task { await loadChartDataIfNeeded() }
            }
            .onChange(of: isPresented.wrappedValue) { _, visible in
                if visible { Task { await loadChartDataIfNeeded() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .goalsDidChange)) { _ in
                Task { await reloadTargets() }
            }
        }
    }

    private func reloadTargets() async {
        let todayIndex = UserDataService.todayWeekdayIndex()
        let targets = await Task.detached(priority: .userInitiated) {
            UserDataService.parseTargets()
        }.value
        let selectedTarget = targets[todayIndex] ?? (2500, 175, 250, 80)
        todayTarget = (selectedTarget.0, selectedTarget.1, selectedTarget.2, selectedTarget.3)
        // Also reload chart data so surplus/deficit/adherence charts update
        didLoadChartData = false
        await loadChartDataIfNeeded()
    }

    /// Phase 1 — runs on preload (fast: only parseTargets ~0.3ms).
    /// Keeps ProfileView's initial render cheap so it doesn't block the main thread at startup.
    private func loadBaseIfNeeded() async {
        guard !didLoadBaseData else {
            reportBaseReadyIfNeeded()
            return
        }
        didLoadBaseData = true
        let t = StartupTimer.mark("ProfileView.load")
        let todayIndex = UserDataService.todayWeekdayIndex()

        let targets = await Task.detached(priority: .userInitiated) {
            UserDataService.parseTargets()
        }.value

        let selectedTarget = targets[todayIndex] ?? (2500, 175, 250, 80)
        todayTarget = (selectedTarget.0, selectedTarget.1, selectedTarget.2, selectedTarget.3)
        selectedDayLabel = DateHelpers.displayShort.string(from: Date())
        StartupTimer.end("ProfileView.load total", since: t)
        reportBaseReadyIfNeeded()
    }

    /// Phase 2 — runs when the panel is actually opened (heavy: 90-day DB queries).
    /// The slide-in animation (~0.3s) gives enough time for the data to arrive.
    private func loadChartDataIfNeeded() async {
        guard !didLoadChartData else {
            reportFullReadyIfNeeded()
            return
        }
        didLoadChartData = true
        let t = StartupTimer.mark("ProfileView.loadChartData")
        let today = DateHelpers.ymd.string(from: Date())

        let result = await Task.detached(priority: .userInitiated) {
            let dailyTotals = (try? AppDatabase.shared.getDailyTotals(days: 90)) ?? []
            let weightHistory = (try? AppDatabase.shared.getWeightHistory()) ?? []
            let dinnerLogs = (try? AppDatabase.shared.getTopLevelLogs(date: today, mealTime: MealTime.dinner.rawValue)) ?? []
            return (dailyTotals, weightHistory, dinnerLogs)
        }.value

        let t2 = StartupTimer.mark("ProfileView.applyChartData (main thread)")
        includeTodayInMacroChart = !result.2.isEmpty
        allDailyTotals = result.0
        weightTrend = result.1.compactMap { entry in
            DateHelpers.ymd.date(from: entry.date).map { (date: $0, value: entry.weightLb) }
        }
        StartupTimer.end("ProfileView.applyChartData (main thread)", since: t2)
        StartupTimer.end("ProfileView.loadChartData total", since: t)
        reportFullReadyIfNeeded()
    }

    private func reportBaseReadyIfNeeded() {
        guard !didReportBaseReady else { return }
        didReportBaseReady = true
        onBaseReady()
    }

    private func reportFullReadyIfNeeded() {
        guard !didReportFullReady else { return }
        didReportFullReady = true
        onFullReady()
    }
}
