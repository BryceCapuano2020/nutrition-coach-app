import SwiftUI

struct DescribeFoodSheet: View {
    let imageData: Data?
    let onSingleItem: (FoodLog) -> Void
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: DescribeFlowSession
    @State private var text = ""
    @State private var phase: Phase = .input
    @State private var reviewItems: [EditableResolvedItem] = []
    @State private var mealTime: String = FoodLogger.mealTimeForHour(Calendar.current.component(.hour, from: Date()))

    init(
        imageData: Data? = nil,
        onSingleItem: @escaping (FoodLog) -> Void,
        onSaved: @escaping () -> Void
    ) {
        self.imageData = imageData
        self.onSingleItem = onSingleItem
        self.onSaved = onSaved
        _session = StateObject(wrappedValue: DescribeFlowSession(entryMode: imageData != nil ? .image : .text))
    }

    private enum Phase: Equatable {
        case input
        case loading
        case reviewMulti
        case error(String)

        static func == (lhs: Phase, rhs: Phase) -> Bool {
            switch (lhs, rhs) {
            case (.input, .input), (.loading, .loading), (.reviewMulti, .reviewMulti): return true
            case (.error(let a), .error(let b)): return a == b
            default: return false
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .input:    inputView
                case .loading:  loadingView
                case .reviewMulti: multiReviewView
                case .error(let msg): errorView(msg)
                }
            }
            .navigationTitle("Describe Food")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onDisappear(perform: reportTerminalIfNeededOnDisappear)
        }
    }

    // MARK: - Input Phase

    private var inputView: some View {
        VStack(spacing: 20) {
            if let imageData, let uiImage = UIImage(data: imageData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(imageData != nil ? "Add details (optional)" : "What did you eat?")
                    .font(.headline)
                TextEditor(text: $text)
                    .frame(minHeight: 100)
                    .padding(8)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(imageData != nil
                                 ? "e.g. large portion, extra sauce…"
                                 : "e.g. 0.6 lb TJ's pork tenderloin, 2 eggs and toast with butter...")
                                .foregroundColor(Color(.placeholderText))
                                .padding(16)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(.horizontal)

            let canLookUp = imageData != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button(action: lookUp) {
                Text("Look Up")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(canLookUp ? Color.accentColor : Color.secondary)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!canLookUp)
            .padding(.horizontal)

            Spacer()
        }
        .padding(.top, 24)
    }

    // MARK: - Loading Phase

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.3)
            Text("Estimating nutrition…")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Multi-Item Review Phase

    private var multiReviewView: some View {
        List {
            Section("Meal Time") {
                Picker("Meal", selection: $mealTime) {
                    ForEach(MealTime.ordered, id: \.rawValue) { meal in
                        Text(meal.rawValue.capitalized).tag(meal.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)

            Section("Items") {
                ForEach(reviewItems.indices, id: \.self) { i in
                    EditableItemRow(item: $reviewItems[i])
                }
            }

            Section {
                let totalCal = reviewItems.reduce(0.0) { $0 + $1.computedCalories }
                let totalP = reviewItems.reduce(0.0) { $0 + $1.proteinDouble }
                let totalC = reviewItems.reduce(0.0) { $0 + $1.carbsDouble }
                let totalF = reviewItems.reduce(0.0) { $0 + $1.fatDouble }
                HStack {
                    Text("Total").bold()
                    Spacer()
                    Text("\(Int(totalCal)) kcal · P\(Int(totalP)) C\(Int(totalC)) F\(Int(totalF))")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            Section {
                Button(action: saveAll) {
                    Text("Log All")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
            }
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Error Phase

    private func errorView(_ msg: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text(msg)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
            Button("Try Again") {
                session.resetTransientFailure()
                phase = .input
            }
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func lookUp() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard imageData != nil || !trimmed.isEmpty else { return }
        print("[DESCRIBE:sheet] Look Up tapped: \"\(trimmed)\" hasImage=\(imageData != nil)")
        session.resetTransientFailure()
        phase = .loading
        Task {
            do {
                let requestContext = session.requestContext
                let batch = try await BackendRequestTracing.$current.withValue(requestContext) {
                    if let imageData {
                        return try await DescribeService.describe(text: trimmed, imageData: imageData)
                    }
                    return try await DescribeService.describe(trimmed)
                }
                await MainActor.run {
                    session.updateMetrics(batch.metrics)
                    let resolved = batch.items
                    print("[DESCRIBE:sheet] resolved \(resolved.count) item(s)")
                    guard !resolved.isEmpty else {
                        session.setLastFailureOutcome(.parseError)
                        print("[DESCRIBE:sheet] ERROR: empty resolved list")
                        phase = .error("Couldn't identify food items. Try being more specific.")
                        return
                    }
                    if resolved.allSatisfy({ $0.source == NutritionSource.error.rawValue }) {
                        session.setLastFailureOutcome(.resolveError)
                        print("[DESCRIBE:sheet] ERROR: all resolved items failed nutrition lookup")
                        phase = .error("Couldn't estimate nutrition for that. Try being more specific.")
                        return
                    }
                    if resolved.count == 1 {
                        let item = resolved[0]
                        print("[DESCRIBE:sheet] single item → NewLogSheet: \(item.quantity) \(item.unit) \(item.name) (\(Int(item.nutrition["calories"] ?? 0)) kcal)")
                        var metrics = batch.metrics
                        metrics.handoffItemCount = 1
                        session.updateMetrics(metrics)
                        let prefill = makePrefill(from: item)
                        _ = session.reportTerminalIfNeeded(
                            outcome: .handoffSingle,
                            requestOutcome: .success,
                            extraMetadata: ["meal_time": mealTime]
                        )
                        onSingleItem(prefill)
                        dismiss()
                    } else {
                        print("[DESCRIBE:sheet] multi-item review: \(resolved.map(\.name).joined(separator: ", "))")
                        reviewItems = resolved.map { EditableResolvedItem(from: $0) }
                        phase = .reviewMulti
                    }
                }
            } catch {
                await MainActor.run {
                    print("[DESCRIBE:sheet] ERROR: \(error)")
                    session.setLastFailureOutcome(.parseError)
                    phase = .error(messageForDescribeError(error))
                }
            }
        }
    }

    private func messageForDescribeError(_ error: Error) -> String {
        if let llmError = error as? LLMServiceError {
            return llmError.userMessage
        }
        return "Couldn't identify food items. Try being more specific."
    }

    private func saveAll() {
        print("[DESCRIBE:sheet] Log All tapped: \(reviewItems.count) items, mealTime=\(mealTime)")
        let drafts: [FoodLogEntryDraft] = reviewItems.map { item in
            let p = item.proteinDouble
            let c = item.carbsDouble
            let f = item.fatDouble
            let a = item.alcoholDouble
            let nutrition: NutritionDict = [
                "calories": NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a),
                "protein_g": p, "carbs_g": c, "fat_g": f, "alcohol_g": a,
                "fiber_g": item.originalNutrition["fiber_g"] ?? 0,
                "sodium_mg": item.originalNutrition["sodium_mg"] ?? 0,
                "caffeine_mg": item.originalNutrition["caffeine_mg"] ?? 0,
            ]
            return FoodLogEntryDraft(
                foodName: item.name,
                quantityStr: "\(item.quantity) \(item.unit)",
                rawText: text,
                mealTime: mealTime,
                nutrition: nutrition,
                source: item.source,
                date: nil,
                parentId: nil
            )
        }
        let parentName = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try AppDatabase.shared.saveResolvedMeal(
                entries: drafts,
                mealTime: mealTime,
                date: nil,
                parentName: parentName.count <= 60 ? parentName : nil
            )
            var metrics = session.metrics
            metrics.loggedItemCount = drafts.count
            session.updateMetrics(metrics)
            _ = session.reportTerminalIfNeeded(
                outcome: .savedMulti,
                requestOutcome: .success,
                extraMetadata: ["meal_time": mealTime]
            )
            NotificationCenter.default.post(name: .foodLogDidChange, object: nil)
            onSaved()
            dismiss()
        } catch {
            print("[DESCRIBE:sheet] SAVE ERROR: \(error)")
            session.setLastFailureOutcome(.saveError)
            phase = .error("Couldn't save that meal right now.")
        }
    }

    private func reportTerminalIfNeededOnDisappear() {
        if session.didReportTerminal {
            return
        }
        if let failureOutcome = session.lastFailureOutcome {
            _ = session.reportTerminalIfNeeded(
                outcome: failureOutcome,
                requestOutcome: .error,
                extraMetadata: ["meal_time": mealTime]
            )
            return
        }
        let cancelOutcome: FoodFlowTerminalOutcome = phase == .reviewMulti ? .cancelReview : .cancelInput
        _ = session.reportTerminalIfNeeded(
            outcome: cancelOutcome,
            requestOutcome: .cancelled,
            extraMetadata: ["meal_time": mealTime]
        )
    }

    private func makePrefill(from item: ResolvedMealItem) -> FoodLog {
        FoodLog(
            id: nil,
            date: AppDatabase.todayString(),
            mealTime: mealTime,
            rawText: text,
            foodName: item.name,
            quantityStr: "\(item.quantity) \(item.unit)",
            calories: item.nutrition["calories"],
            proteinG: item.nutrition["protein_g"],
            carbsG: item.nutrition["carbs_g"],
            fatG: item.nutrition["fat_g"],
            alcoholG: item.nutrition["alcohol_g"],
            fiberG: item.nutrition["fiber_g"],
            sodiumMg: item.nutrition["sodium_mg"],
            caffeineMg: item.nutrition["caffeine_mg"],
            source: item.source,
            parentId: nil,
            isFavorite: false,
            createdAt: Date()
        )
    }
}

// MARK: - EditableResolvedItem

struct EditableResolvedItem: Identifiable {
    let id: UUID
    let name: String
    let quantity: Double
    let unit: String
    let source: String
    let originalNutrition: NutritionDict
    var proteinStr: String
    var carbsStr: String
    var fatStr: String
    var alcoholStr: String

    init(from item: ResolvedMealItem) {
        id = UUID()
        name = item.name
        quantity = item.quantity
        unit = item.unit
        source = item.source
        originalNutrition = item.nutrition
        proteinStr = fmt(item.nutrition["protein_g"])
        carbsStr = fmt(item.nutrition["carbs_g"])
        fatStr = fmt(item.nutrition["fat_g"])
        alcoholStr = fmt(item.nutrition["alcohol_g"])
    }

    var proteinDouble: Double { Double(proteinStr) ?? 0 }
    var carbsDouble: Double { Double(carbsStr) ?? 0 }
    var fatDouble: Double { Double(fatStr) ?? 0 }
    var alcoholDouble: Double { Double(alcoholStr) ?? 0 }
    var computedCalories: Double {
        NutritionConstants.computeCalories(proteinG: proteinDouble, carbsG: carbsDouble, fatG: fatDouble, alcoholG: alcoholDouble)
    }
}

private func fmt(_ val: Double?) -> String {
    guard let v = val, v > 0 else { return "" }
    return String(Int(v.rounded()))
}

// MARK: - EditableItemRow

private struct EditableItemRow: View {
    @Binding var item: EditableResolvedItem
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.body)
                    Text("\(item.quantity.formatted()) \(item.unit)")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(item.computedCalories)) kcal")
                        .font(.subheadline)
                    Text("P\(Int(item.proteinDouble)) C\(Int(item.carbsDouble)) F\(Int(item.fatDouble))")
                        .font(.caption).foregroundColor(.secondary)
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.leading, 4)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { expanded.toggle() } }

            if expanded {
                HStack(spacing: 12) {
                    InlineMacroField(label: "Protein", value: $item.proteinStr)
                    InlineMacroField(label: "Carbs", value: $item.carbsStr)
                    InlineMacroField(label: "Fat", value: $item.fatStr)
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct InlineMacroField: View {
    let label: String
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundColor(.secondary)
            HStack(spacing: 2) {
                TextField("0", text: $value)
                    .keyboardType(.decimalPad)
                    .frame(width: 44)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Text("g").font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
