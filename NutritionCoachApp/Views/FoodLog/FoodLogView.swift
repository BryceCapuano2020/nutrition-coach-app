import SwiftUI
import GRDB
import VisionKit

struct FoodLogView: View {
    var isPresented: Binding<Bool>
    var isScrollDisabled: Bool = false
    var onInitialDataReady: () -> Void = {}
    var isEmbedded: Bool = false
    var onCameraCapture: ((Data) -> Void)? = nil
    var onOpenProfile: (() -> Void)? = nil
    var onOpenChat: (() -> Void)? = nil

    @State private var logsByDate: [(date: String, meals: [(String, [FoodLog])])] = []
    @State private var quickAddCandidates: [QuickAddCandidate] = []
    @State private var favorites: [FoodLog] = []
    @State private var favoritedNames: Set<String> = []
    @State private var showManualLog = false
    @State private var quickAddFood: FoodLog?
    @State private var editingLog: FoodLog?
    @State private var expandedMeals: Set<String> = []
    @State private var expandedParents: Set<Int64> = []
    @State private var childrenByParent: [Int64: [FoodLog]] = [:]
    @State private var daysLoaded = 7
    @State private var selectedDate: String = AppDatabase.todayString()
    @State private var showQuickAdd = false
    @State private var movingLog: FoodLog? = nil
    @State private var targets: [Int: (Int, Int, Int, Int)] = [:]
    @State private var goals: [String: Int] = [:]
    @State private var didReportInitialDataReady = false
    @State private var showCamera = false
    @State private var capturedPhotoForDescribe: Data? = nil
    @State private var showBarcodeScanner = false
    @State private var isScanningBarcode = false
    @State private var barcodeScanError: String? = nil
    @State private var showDescribe = false

    private let mealOrder = MealTime.ordered.map(\.rawValue)
    private let horizontalScreenMargin: CGFloat = 6

    // Thread-safe: Calendar.dateComponents is safe to call from any thread,
    // unlike DateHelpers.ymd (a shared DateFormatter with no locale/tz guard).
    private var today: String { Self.calendarDateString(from: Date()) }

    private static func calendarDateString(from date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"; return f
    }()

    // Cache this once — it may be slow to check every body eval
    private static let isBarcodeSupported: Bool = {
        let t = StartupTimer.mark("DataScannerViewController.isSupported")
        let result = DataScannerViewController.isSupported
        StartupTimer.end("DataScannerViewController.isSupported → \(result)", since: t)
        return result
    }()

    @ViewBuilder
    private func actionButtonsSection() -> some View {
        GeometryReader { geo in
            let spacing: CGFloat = 8
            let hPad: CGFloat = 12
            let btnW = (geo.size.width - hPad * 2 - spacing * 2) / 3
            VStack(spacing: 8) {
                HStack(spacing: spacing) {
                    ActionButton(icon: "plus", label: "Manual") { showManualLog = true }
                        .frame(width: btnW)
                    ActionButton(icon: "text.bubble", label: "Describe") { showDescribe = true }
                        .frame(width: btnW)
                    ActionButton(icon: "camera", label: "Camera") { showCamera = true }
                        .frame(width: btnW)
                }
                HStack(spacing: spacing) {
                    Spacer(minLength: 0)
                    if Self.isBarcodeSupported {
                        ActionButton(icon: "barcode.viewfinder", label: "Scan") { showBarcodeScanner = true }
                            .frame(width: btnW)
                    }
                    ActionButton(icon: "bolt.fill", label: "Quick Add") { showQuickAdd = true }
                        .frame(width: btnW)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .frame(width: geo.size.width)
        }
        .frame(height: 144)
    }

    @ViewBuilder
    private func compactDayTotalsView() -> some View {
        if let entry = logsByDate.first(where: { $0.date == selectedDate }) {
            let logs = entry.meals.flatMap { $0.1 }
            let cal = logs.reduce(0.0) { $0 + ($1.calories ?? 0) }
            let p   = logs.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
            let c   = logs.reduce(0.0) { $0 + ($1.carbsG ?? 0) }
            let f   = logs.reduce(0.0) { $0 + ($1.fatG ?? 0) }
            let weekdayIdx = DateHelpers.weekdayIndex(from: entry.date)
            let (tKcal, tP, tC, tF) = targets[weekdayIdx] ?? (2500, 175, 250, 80)
            Divider()
            HStack(spacing: 0) {
                compactMacroCell(label: "kcal", actual: Int(cal), target: tKcal)
                Divider().frame(height: 28)
                compactMacroCell(label: "protein", actual: Int(p), target: tP)
                Divider().frame(height: 28)
                compactMacroCell(label: "carbs", actual: Int(c), target: tC)
                Divider().frame(height: 28)
                compactMacroCell(label: "fat", actual: Int(f), target: tF)
            }
            .padding(.vertical, 4)
        }
    }

    private func compactMacroCell(label: String, actual: Int, target: Int) -> some View {
        let progress = min(Double(actual) / Double(target), 1.0)
        let color: Color = actual > Int(Double(target) * 1.05) ? .orange : actual >= Int(Double(target) * 0.9) ? .green : .blue
        return VStack(spacing: 3) {
            Text("\(actual)").font(.system(size: 13, weight: .semibold))
            Text(label).font(.caption2).foregroundColor(.secondary)
            Capsule()
                .fill(.secondary.opacity(0.2))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(color).frame(width: g.size.width * progress)
                    }
                }
                .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func dayNavHeader() -> some View {
        let isNextDisabled = selectedDate >= today
        HStack {
            Button { prevDay() } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }

            Spacer()

            VStack(spacing: 2) {
                Text(displayDate(selectedDate))
                    .font(.headline)
                Text(dayCalSummary())
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button { nextDay() } label: {
                Image(systemName: "chevron.right")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(isNextDisabled)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    var body: some View {
        let content = Group {
            List {
                // Single-day content
                let dayEntry = logsByDate.first(where: { $0.date == selectedDate })

                if let entry = dayEntry {
                    let dayCalories = entry.meals
                        .flatMap { $0.1 }
                        .reduce(0.0) { $0 + ($1.calories ?? 0) }
                    ForEach(entry.meals, id: \.0) { meal, items in
                        Section {
                            mealSubHeader(
                                meal: meal,
                                items: items,
                                dayCalories: dayCalories,
                                isExpanded: expandedMeals.contains(meal)
                            )
                            .onTapGesture {
                                if expandedMeals.contains(meal) {
                                    expandedMeals.remove(meal)
                                } else {
                                    expandedMeals.insert(meal)
                                }
                            }
                            .accessibilityAddTraits(.isButton)
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                            if expandedMeals.contains(meal) {
                            ForEach(items, id: \.id) { log in
                                if log.source == "composite" {
                                    // Collapsible parent row
                                    HStack {
                                        Button {
                                            guard let id = log.id else { return }
                                            if expandedParents.contains(id) {
                                                expandedParents.remove(id)
                                            } else {
                                                expandedParents.insert(id)
                                                childrenByParent[id] = (try? AppDatabase.shared.getChildren(parentId: id)) ?? []
                                            }
                                        } label: {
                                            Image(systemName: log.id != nil && expandedParents.contains(log.id!) ? "chevron.down" : "chevron.right")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                                .frame(width: 20, height: 32)
                                        }
                                        .buttonStyle(.plain)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(log.foodName).font(.body)
                                            Text(log.quantityStr ?? "").font(.caption).foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text("\(Int(log.calories ?? 0)) kcal")
                                            .font(.caption).foregroundColor(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { editingLog = log }
                                    .onLongPressGesture { movingLog = log }
                                    // Expanded children
                                    if let id = log.id, expandedParents.contains(id) {
                                        ForEach(childrenByParent[id] ?? [], id: \.id) { child in
                                            HStack {
                                                Color.clear.frame(width: 20)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(child.foodName).font(.subheadline)
                                                    Text(child.quantityStr ?? "").font(.caption2).foregroundColor(.secondary)
                                                }
                                                Spacer()
                                                Text("\(Int(child.calories ?? 0)) kcal")
                                                    .font(.caption2).foregroundColor(.secondary)
                                            }
                                            .foregroundColor(.secondary)
                                            .contentShape(Rectangle())
                                            .onTapGesture { editingLog = child }
                                            .onLongPressGesture { movingLog = child }
                                            .swipeActions(edge: .leading) {
                                                Button {
                                                    detachChild(child)
                                                } label: {
                                                    Label("Detach", systemImage: "arrow.up.left.and.arrow.down.right")
                                                }
                                                .tint(.blue)
                                            }
                                        }
                                    }
                                } else {
                                    // Standalone item row
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(log.foodName).font(.body)
                                            Text(log.quantityStr ?? "").font(.caption).foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text("\(Int(log.calories ?? 0)) kcal")
                                            .font(.caption).foregroundColor(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { editingLog = log }
                                    .onLongPressGesture { movingLog = log }
                                }
                            }
                            } // end if expandedMeals
                        }
                    }
                } else {
                    Section {
                        ContentUnavailableView(
                            "No food logged",
                            systemImage: "fork.knife",
                            description: Text("Tap Manual, Camera, or Scan to log food.")
                        )
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .safeAreaPadding(.horizontal, horizontalScreenMargin)
            .listSectionSpacing(9)
            .contentMargins(.top, 9, for: .scrollContent)
            .scrollDisabled(isScrollDisabled)
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    actionButtonsSection()
                    Divider()
                    dayNavHeader()
                    compactDayTotalsView()
                }
                .background(.regularMaterial)
            }
        }

        if isEmbedded {
            content
                .simultaneousGesture(dayNavGesture())
                .navigationTitle("Food Log")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    movingLogBar()
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: movingLog?.id)
                .sheet(item: $editingLog) { log in
                    NewLogSheet(
                        editing: log,
                        isFavoriteOverride: log.isFavorite,
                        onDelete: {
                            deleteEntry(log)
                            editingLog = nil
                        },
                        onToggleFavorite: {
                            toggleFavorite(for: log)
                        },
                        onSaveRecipe: {
                            saveRecipeResult(for: log)
                        }
                    ) {
                        if let parentId = log.parentId {
                            try? AppDatabase.shared.updateParentMacros(parentId: parentId)
                        }
                        loadLogs()
                    }
                }
                .sheet(isPresented: $showManualLog) {
                    NewLogSheet { loadLogs() }
                }
                .sheet(item: $quickAddFood) { log in
                    NewLogSheet(prefill: log) { loadLogs() }
                }
                .sheet(isPresented: $showQuickAdd) {
                    QuickAddSheet(
                        favorites: favorites,
                        candidates: quickAddCandidates,
                        favoritedNames: favoritedNames,
                        onSelect: { log in quickAddFood = log }
                    )
                }
                .sheet(isPresented: $showCamera) {
                    CameraPicker { data in
                        Task {
                            let compressed = await ImageCompression.compressImageAsync(data)
                            await MainActor.run { capturedPhotoForDescribe = compressed }
                        }
                    }
                    .ignoresSafeArea()
                }
                .sheet(isPresented: $showBarcodeScanner) {
                    BarcodeScannerView { code in
                        showBarcodeScanner = false
                        handleBarcodeScan(code)
                    }
                    .ignoresSafeArea()
                }
                .sheet(isPresented: $showDescribe) {
                    DescribeFoodSheet(
                        onSingleItem: { prefill in
                            showDescribe = false
                            quickAddFood = prefill
                        },
                        onSaved: { loadLogs() }
                    )
                }
                .sheet(isPresented: Binding(
                    get: { capturedPhotoForDescribe != nil },
                    set: { if !$0 { capturedPhotoForDescribe = nil } }
                )) {
                    DescribeFoodSheet(
                        imageData: capturedPhotoForDescribe,
                        onSingleItem: { prefill in
                            capturedPhotoForDescribe = nil
                            quickAddFood = prefill
                        },
                        onSaved: {
                            capturedPhotoForDescribe = nil
                            loadLogs()
                        }
                    )
                }
                .alert("Product not found", isPresented: Binding(
                    get: { barcodeScanError != nil },
                    set: { if !$0 { barcodeScanError = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(barcodeScanError ?? "")
                }
                .task { await loadInitialData() }
                .onChange(of: isPresented.wrappedValue) { _, visible in
                    if visible { loadLogs(); loadFavorites() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .foodLogDidChange)) { _ in
                    loadLogs()
                    loadFavorites()
                }
                .onReceive(NotificationCenter.default.publisher(for: .goalsDidChange)) { _ in
                    reloadTargets()
                }
        } else {
            NavigationStack {
                content
                    .navigationTitle("Food Log")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.3)) { isPresented.wrappedValue = false }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .fontWeight(.semibold)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                        }
                    }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                movingLogBar()
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: movingLog?.id)
            .sheet(item: $editingLog) { log in
                NewLogSheet(
                    editing: log,
                    isFavoriteOverride: log.isFavorite,
                    onDelete: {
                        deleteEntry(log)
                        editingLog = nil
                    },
                    onToggleFavorite: {
                        toggleFavorite(for: log)
                    },
                    onSaveRecipe: {
                        saveRecipeResult(for: log)
                    }
                ) {
                    if let parentId = log.parentId {
                        try? AppDatabase.shared.updateParentMacros(parentId: parentId)
                    }
                    loadLogs()
                }
            }
            .sheet(isPresented: $showManualLog) {
            }
            .sheet(item: $quickAddFood) { log in
                NewLogSheet(prefill: log) { loadLogs() }
            }
            .sheet(isPresented: $showQuickAdd) {
                QuickAddSheet(
                    favorites: favorites,
                    candidates: quickAddCandidates,
                    favoritedNames: favoritedNames,
                    onSelect: { log in quickAddFood = log }
                )
            }
            .sheet(isPresented: $showCamera) {
                CameraPicker { data in
                    Task {
                        let compressed = await ImageCompression.compressImageAsync(data)
                        await MainActor.run {
                            onCameraCapture?(compressed)
                        }
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showBarcodeScanner) {
                BarcodeScannerView { code in
                    showBarcodeScanner = false
                    handleBarcodeScan(code)
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showDescribe) {
                DescribeFoodSheet(
                    onSingleItem: { prefill in
                        showDescribe = false
                        quickAddFood = prefill
                    },
                    onSaved: { loadLogs() }
                )
            }
            .sheet(isPresented: Binding(
                get: { capturedPhotoForDescribe != nil },
                set: { if !$0 { capturedPhotoForDescribe = nil } }
            )) {
                DescribeFoodSheet(
                    imageData: capturedPhotoForDescribe,
                    onSingleItem: { prefill in
                        capturedPhotoForDescribe = nil
                        quickAddFood = prefill
                    },
                    onSaved: {
                        capturedPhotoForDescribe = nil
                        loadLogs()
                    }
                )
            }
            .alert("Product not found", isPresented: Binding(
                get: { barcodeScanError != nil },
                set: { if !$0 { barcodeScanError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(barcodeScanError ?? "")
            }
            .task { await loadInitialData() }
            .onChange(of: isPresented.wrappedValue) { _, visible in
                if visible { loadLogs(); loadFavorites() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .foodLogDidChange)) { _ in
                loadLogs()
                loadFavorites()
            }
            .onReceive(NotificationCenter.default.publisher(for: .goalsDidChange)) { _ in
                reloadTargets()
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func movingLogBar() -> some View {
        if let log = movingLog {
            let isFavorite = log.isFavorite
            VStack(spacing: 0) {
                Divider()
                VStack(spacing: 8) {
                    HStack {
                        Text("Move \"\(log.foodName)\" to:")
                            .font(.subheadline).bold()
                        Spacer()
                        Button { movingLog = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                    HStack(spacing: 10) {
                        ForEach(MealTime.ordered, id: \.self) { meal in
                            Button {
                                moveItem(log, to: meal.rawValue)
                                movingLog = nil
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: mealIcon(meal.rawValue))
                                    Text(meal.rawValue.capitalized)
                                        .font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(log.mealTime == meal.rawValue ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground))
                                .foregroundColor(log.mealTime == meal.rawValue ? .accentColor : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .disabled(log.mealTime == meal.rawValue)
                        }
                    }
                    HStack(spacing: 10) {
                        Button {
                            toggleFavorite(for: log)
                        } label: {
                            Label(isFavorite ? "Unfavorite" : "Favorite",
                                  systemImage: isFavorite ? "star.slash" : "star")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.yellow)

                        Button(role: .destructive) {
                            deleteEntry(log)
                            movingLog = nil
                        } label: {
                            Label("Delete", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(.regularMaterial)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Barcode

    private func handleBarcodeScan(_ code: String) {
        isScanningBarcode = true
        Task {
            let result = await OpenFoodFactsService.lookupBarcode(code)
            await MainActor.run {
                isScanningBarcode = false
                if let result {
                    // Create a temporary FoodLog prefilled from the barcode result
                    let mealTime = FoodLogger.mealTimeForHour(Calendar.current.component(.hour, from: Date()))
                    let prefill = FoodLog(
                        id: nil,
                        date: AppDatabase.todayString(),
                        mealTime: mealTime,
                        rawText: nil,
                        foodName: result.name,
                        quantityStr: "\(Int(result.servingG)) g",
                        calories: result.nutrition["calories"],
                        proteinG: result.nutrition["protein_g"],
                        carbsG: result.nutrition["carbs_g"],
                        fatG: result.nutrition["fat_g"],
                        alcoholG: nil,
                        fiberG: result.nutrition["fiber_g"],
                        sodiumMg: result.nutrition["sodium_mg"],
                        caffeineMg: result.nutrition["caffeine_mg"],
                        source: "barcode",
                        parentId: nil,
                        isFavorite: false,
                        createdAt: Date()
                    )
                    quickAddFood = prefill
                } else {
                    barcodeScanError = "No product found for that barcode."
                }
            }
        }
    }

    // MARK: - Data Loading

    private func loadFavorites() {
        Task {
            async let faves = Task.detached(priority: .userInitiated) {
                (try? AppDatabase.shared.getFavorites()) ?? []
            }.value
            async let candidates = Task.detached(priority: .userInitiated) {
                (try? AppDatabase.shared.getQuickAddCandidates()) ?? []
            }.value
            let (f, c) = await (faves, candidates)
            favorites = f
            favoritedNames = Set(f.map { $0.foodName.lowercased() })
            quickAddCandidates = c
        }
    }

    private func loadLogs() {
        let days = daysLoaded
        let expanded = expandedParents
        Task {
            let all = await Task.detached(priority: .userInitiated) {
                (try? AppDatabase.shared.getRecentLogs(days: days)) ?? []
            }.value
            var children: [Int64: [FoodLog]] = [:]
            for parentId in expanded {
                children[parentId] = await Task.detached(priority: .userInitiated) {
                    (try? AppDatabase.shared.getChildren(parentId: parentId)) ?? []
                }.value
            }
            applyLogs(all)
            for (k, v) in children { childrenByParent[k] = v }
        }
    }

    private static func groupLogsByDate(_ all: [FoodLog]) -> [(date: String, meals: [(String, [FoodLog])])] {
        let mealOrder = MealTime.ordered.map(\.rawValue)
        var byDate: [String: [FoodLog]] = [:]
        for log in all { byDate[log.date, default: []].append(log) }
        let sortedDates = byDate.keys.sorted().reversed()
        return sortedDates.map { date in
            let logsForDate = byDate[date]!
            var groups: [String: [FoodLog]] = [:]
            for log in logsForDate { groups[log.mealTime ?? "other", default: []].append(log) }
            let ordered = (mealOrder.filter { groups[$0] != nil }) + (groups.keys.filter { !mealOrder.contains($0) }.sorted())
            return (date: String(date), meals: ordered.map { ($0, groups[$0]!) })
        }
    }

    private func applyLogs(_ all: [FoodLog]) {
        logsByDate = Self.groupLogsByDate(all)
    }

    private func reloadTargets() {
        Task.detached(priority: .userInitiated) {
            let updatedTargets = UserDataService.parseTargets()
            let updatedGoals = UserDataService.loadGoals()
            await MainActor.run {
                targets = updatedTargets
                goals = updatedGoals
            }
        }
    }

    private func loadInitialData() async {
        let t = StartupTimer.mark("FoodLogView.loadInitialData")
        let loadedDays = daysLoaded

        let result = await Task.detached(priority: .userInitiated) {
            let t1 = StartupTimer.mark("FoodLogView.getRecentLogs")
            let logs = (try? AppDatabase.shared.getRecentLogs(days: loadedDays)) ?? []
            StartupTimer.end("FoodLogView.getRecentLogs (\(logs.count) rows)", since: t1)

            let t2 = StartupTimer.mark("FoodLogView.getQuickAddCandidates")
            let candidates = (try? AppDatabase.shared.getQuickAddCandidates()) ?? []
            StartupTimer.end("FoodLogView.getQuickAddCandidates (\(candidates.count) rows)", since: t2)

            let t3 = StartupTimer.mark("FoodLogView.getFavorites")
            let favorites = (try? AppDatabase.shared.getFavorites()) ?? []
            StartupTimer.end("FoodLogView.getFavorites (\(favorites.count) rows)", since: t3)

            let t4 = StartupTimer.mark("FoodLogView.parseTargets")
            let targets = UserDataService.parseTargets()
            StartupTimer.end("FoodLogView.parseTargets", since: t4)

            let t5 = StartupTimer.mark("FoodLogView.loadGoals")
            let goals = UserDataService.loadGoals()
            StartupTimer.end("FoodLogView.loadGoals", since: t5)

            let grouped = Self.groupLogsByDate(logs)
            return (grouped, candidates, favorites, targets, goals)
        }.value

        let t6 = StartupTimer.mark("FoodLogView.applyLogs (main thread)")
        logsByDate = result.0
        quickAddCandidates = result.1
        favorites = result.2
        favoritedNames = Set(result.2.map { $0.foodName.lowercased() })
        targets = result.3
        goals = result.4
        StartupTimer.end("FoodLogView.applyLogs (main thread)", since: t6)
        StartupTimer.end("FoodLogView.loadInitialData total", since: t)
        reportInitialDataReadyIfNeeded()
    }

    // MARK: - Day Navigation

    private static let panelEdgeSize: CGFloat = 22

    private func dayNavGesture() -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.5 else { return }
                let startX = value.startLocation.x
                let screenWidth = UIScreen.main.bounds.width
                // Absolute edge → open panel
                if startX < Self.panelEdgeSize && dx > 0 { onOpenChat?(); return }
                if startX > screenWidth - Self.panelEdgeSize && dx < 0 { onOpenProfile?(); return }
                // Everywhere else → day navigation
                if dx > 0 { prevDay() } else { nextDay() }
            }
    }

    private func prevDay() {
        guard let prev = adjustDate(selectedDate, by: -1) else { return }
        selectedDate = prev
        expandedMeals = []
        let oldestLoaded = logsByDate.last?.date ?? today
        if prev <= oldestLoaded {
            daysLoaded += 7
            loadLogs()
        }
    }

    private func nextDay() {
        let current = today
        guard selectedDate < current,
              let next = adjustDate(selectedDate, by: 1),
              next <= current else { return }
        selectedDate = next
        expandedMeals = []
    }

    /// Adds `days` to a "yyyy-MM-dd" string using Calendar only (no DateFormatter).
    private func adjustDate(_ dateStr: String, by days: Int) -> String? {
        let parts = dateStr.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d
        guard let date = Calendar.current.date(from: comps),
              let adjusted = Calendar.current.date(byAdding: .day, value: days, to: date) else { return nil }
        return Self.calendarDateString(from: adjusted)
    }

    private func dayCalSummary() -> String {
        guard let entry = logsByDate.first(where: { $0.date == selectedDate }) else { return "No entries" }
        let cal = entry.meals.flatMap(\.1).reduce(0.0) { $0 + ($1.calories ?? 0) }
        return "\(Int(cal)) kcal"
    }

    // MARK: - Mutations

    private func moveItem(_ log: FoodLog, to mealTime: String) {
        var updated = log
        updated.mealTime = mealTime
        if updated.source == "composite", let parentId = updated.id {
            let children = (try? AppDatabase.shared.getChildren(parentId: parentId)) ?? []
            try? AppDatabase.shared.write { db in
                try updated.update(db)
                for var child in children {
                    child.mealTime = mealTime
                    try child.update(db)
                }
            }
        } else {
            try? AppDatabase.shared.write { db in
                try updated.update(db)
            }
        }
        loadLogs()
    }

    private func saveRecipeResult(for log: FoodLog) -> (title: String, message: String)? {
        guard log.parentId == nil,
              log.source == NutritionSource.composite.rawValue,
              let parentId = log.id else { return nil }

        if let ingredientCount = AppDatabase.shared.saveRecipe(
            name: log.foodName,
            fromCompositeParentId: parentId,
            notes: nil
        ) {
            return ("Recipe Saved", "Saved \"\(log.foodName)\" with \(ingredientCount) ingredient(s).")
        }
        return ("Recipe Error", "Couldn't save that recipe.")
    }

    private func toggleFavorite(for log: FoodLog) {
        guard let id = log.id else { return }
        let newValue = !log.isFavorite
        try? AppDatabase.shared.setFavorite(id: id, isFavorite: newValue)
        updateLocalLog(id: id) { entry in
            entry.isFavorite = newValue
        }
        loadFavorites()
    }

    private func deleteEntry(_ log: FoodLog) {
        guard let id = log.id else { return }
        try? AppDatabase.shared.deleteLogs(ids: [id])
        if log.parentId == nil {
            expandedParents.remove(id)
            childrenByParent.removeValue(forKey: id)
        } else if let parentId = log.parentId {
            try? AppDatabase.shared.updateParentMacros(parentId: parentId)
            childrenByParent[parentId] = (try? AppDatabase.shared.getChildren(parentId: parentId)) ?? []
        }
        if movingLog?.id == id {
            movingLog = nil
        }
        loadLogs()
        loadFavorites()
    }

    private func updateLocalLog(id: Int64, _ mutate: (inout FoodLog) -> Void) {
        for dateIndex in logsByDate.indices {
            for mealIndex in logsByDate[dateIndex].meals.indices {
                for itemIndex in logsByDate[dateIndex].meals[mealIndex].1.indices {
                    if logsByDate[dateIndex].meals[mealIndex].1[itemIndex].id == id {
                        mutate(&logsByDate[dateIndex].meals[mealIndex].1[itemIndex])
                    }
                }
            }
        }
        for parentId in childrenByParent.keys {
            guard var children = childrenByParent[parentId] else { continue }
            for childIndex in children.indices where children[childIndex].id == id {
                mutate(&children[childIndex])
            }
            childrenByParent[parentId] = children
        }
        if var selectedLog = movingLog, selectedLog.id == id {
            mutate(&selectedLog)
            movingLog = selectedLog
        }
        if var selectedLog = editingLog, selectedLog.id == id {
            mutate(&selectedLog)
            editingLog = selectedLog
        }
    }

    private func reportInitialDataReadyIfNeeded() {
        guard !didReportInitialDataReady else { return }
        didReportInitialDataReady = true
        onInitialDataReady()
    }

    private func detachChild(_ child: FoodLog) {
        guard let childId = child.id, let parentId = child.parentId else { return }
        var updated = child
        updated.parentId = nil
        try? AppDatabase.shared.updateLog(updated)
        try? AppDatabase.shared.updateParentMacros(parentId: parentId)
        childrenByParent[parentId] = (try? AppDatabase.shared.getChildren(parentId: parentId)) ?? []
        loadLogs()
    }

    private func displayDate(_ dateStr: String) -> String {
        if dateStr == today { return "Today" }
        guard let date = DateHelpers.ymd.date(from: dateStr) else { return dateStr }
        return Self.dayFmt.string(from: date)
    }

    private func mealSubHeader(
        meal: String,
        items: [FoodLog],
        dayCalories: Double,
        isExpanded: Bool
    ) -> some View {
        let summary = FoodLogger.mealVisualSummary(items: items, dayCalories: dayCalories)
        let tint = mealColor(meal)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 9) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                    Image(systemName: mealIcon(meal))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 30, height: 30)

                Text(meal.capitalized)
                    .font(.subheadline.weight(.semibold))

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Text("\(summary.daySharePercent)% of day")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.systemBackground).opacity(0.88), in: Capsule())

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            MealPatternRail(summary: summary, tint: tint)

            HStack(spacing: 6) {
                ForEach(summary.macroSegments, id: \.kind) { segment in
                    MealMacroChip(segment: segment)
                }
                MealValueChip(value: "\(summary.totalCalories)", label: "kcal", tint: tint)
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func mealIcon(_ meal: String) -> String {
        switch meal {
        case "breakfast": return "sunrise.fill"
        case "lunch":     return "sun.max.fill"
        case "dinner":    return "moon.fill"
        default:          return "takeoutbag.and.cup.and.straw.fill"
        }
    }

    private func mealColor(_ meal: String) -> Color {
        switch meal {
        case "breakfast": return .orange
        case "lunch":     return .yellow
        case "dinner":    return .indigo
        default:          return .pink
        }
    }

}

private struct MealPatternRail: View {
    let summary: FoodLogger.MealVisualSummary
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let filledWidth = summary.dayShare > 0
                ? min(max(geometry.size.width * CGFloat(summary.dayShare), 8), geometry.size.width)
                : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.14))

                if filledWidth > 0 {
                    HStack(spacing: 0) {
                        ForEach(summary.macroSegments, id: \.kind) { segment in
                            Rectangle()
                                .fill(macroColor(for: segment.kind))
                                .frame(width: filledWidth * CGFloat(segment.energyFraction))
                        }
                    }
                    .frame(width: filledWidth, height: geometry.size.height, alignment: .leading)
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 7)
    }
}

private struct MealMacroChip: View {
    let segment: FoodLogger.MacroSegment

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(macroColor(for: segment.kind))
                .frame(width: 5, height: 5)
            Text("\(segment.kind.rawValue) \(segment.grams)g")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(macroColor(for: segment.kind).opacity(0.12), in: Capsule())
    }
}

private struct MealValueChip: View {
    let value: String
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(value)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.1), in: Capsule())
    }
}

private func macroColor(for kind: FoodLogger.MacroSegment.Kind) -> Color {
    switch kind {
    case .protein: return .blue
    case .carbs: return .green
    case .fat: return .orange
    case .alcohol: return .pink
    }
}

// MARK: - ActionButton

private struct ActionButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                Text(label)
                    .font(.caption).bold()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.blue)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - QuickAddSheet

private struct QuickAddSheet: View {
    let favorites: [FoodLog]
    let candidates: [QuickAddCandidate]
    let favoritedNames: Set<String>
    let onSelect: (FoodLog) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sortByFrequency = true

    private var suggested: [QuickAddCandidate] {
        let filtered = candidates.filter { !favoritedNames.contains($0.foodLog.foodName.lowercased()) }
        let sorted = sortByFrequency
            ? filtered.sorted { $0.count > $1.count }
            : filtered.sorted { $0.foodLog.createdAt > $1.foodLog.createdAt }
        return Array(sorted.prefix(20))
    }

    var body: some View {
        NavigationStack {
            List {
                if !favorites.isEmpty {
                    Section("Favorites") {
                        ForEach(favorites) { fav in
                            Button {
                                onSelect(fav)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "star.fill")
                                        .foregroundColor(.yellow)
                                        .font(.caption)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(fav.foodName).font(.body).foregroundColor(.primary)
                                        Text(fav.quantityStr ?? "").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("\(Int(fav.calories ?? 0)) kcal")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !suggested.isEmpty {
                    Section("Suggested") {
                        ForEach(suggested, id: \.foodLog.id) { item in
                            Button {
                                onSelect(item.foodLog)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.foodLog.foodName).font(.body).foregroundColor(.primary)
                                        Text(item.foodLog.quantityStr ?? "").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("\(Int(item.foodLog.calories ?? 0)) kcal")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if favorites.isEmpty && suggested.isEmpty {
                    ContentUnavailableView("No recent foods", systemImage: "clock")
                }
            }
            .navigationTitle("Quick Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        sortByFrequency.toggle()
                    } label: {
                        Label(
                            sortByFrequency ? "Most Frequent" : "Most Recent",
                            systemImage: sortByFrequency ? "chart.bar.fill" : "clock.fill"
                        )
                        .font(.caption)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
