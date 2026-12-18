import SwiftUI

struct GoalsEditView: View {
    @Environment(\.dismiss) private var dismiss
    private let dayKeys = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    private let dayLabels = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var sodiumMax = ""
    @State private var fiberMin = ""
    @State private var alcoholMax = ""
    @State private var caffeineMax = ""
    @State private var selectedDayIndex = UserDataService.todayWeekdayIndex()
    @State private var weeklyTargets: [Int: (Int, Int, Int, Int)] = [:]
    @State private var showApplyToAllConfirmation = false

    private var computedCalories: Int {
        let p = Double(protein) ?? 0
        let c = Double(carbs) ?? 0
        let f = Double(fat) ?? 0
        return Int(NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f))
    }

    var body: some View {
        Form {
            Section("Day") {
                Picker("Edit Day", selection: $selectedDayIndex) {
                    ForEach(dayKeys.indices, id: \.self) { index in
                        Text(dayLabels[index]).tag(index)
                    }
                }
                .onChange(of: selectedDayIndex) { oldIndex, newIndex in
                    saveCurrentDayToDraft(index: oldIndex)
                    loadDay(index: newIndex)
                }
            }

            Section("Macro Targets") {
                HStack {
                    Text("Calories (kcal)")
                    Spacer()
                    Text("\(computedCalories)").foregroundStyle(.secondary)
                }
                goalField("Protein (g)", text: $protein)
                goalField("Carbs (g)", text: $carbs)
                goalField("Fat (g)", text: $fat)
            }

            Section {
                goalField("Sodium max (mg)", text: $sodiumMax)
                goalField("Fiber min (g)", text: $fiberMin)
                goalField("Alcohol max (g)", text: $alcoholMax)
                goalField("Caffeine max (mg)", text: $caffeineMax)
            } header: {
                Text("Daily Limits & Minimums")
            } footer: {
                Text("Leave blank to disable a limit.")
            }

            Section {
                Button("Apply Current Day To All Days") {
                    saveCurrentDayToDraft(index: selectedDayIndex)
                    showApplyToAllConfirmation = true
                }
            } footer: {
                Text("Current values apply only to \(dayLabels[selectedDayIndex]) unless you explicitly apply them across the week.")
            }
        }
        .navigationTitle("Goals")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { save(); dismiss() }.fontWeight(.semibold)
            }
        }
        .confirmationDialog("Apply these targets to every day?", isPresented: $showApplyToAllConfirmation, titleVisibility: .visible) {
            Button("Apply to All Days") {
                let kcal = computedCalories
                let p = Int(protein) ?? 0
                let c = Int(carbs) ?? 0
                let f = Int(fat) ?? 0
                for index in dayKeys.indices {
                    weeklyTargets[index] = (kcal, p, c, f)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will overwrite every day's macro targets with the values shown for \(dayLabels[selectedDayIndex]).")
        }
        .onAppear { load() }
    }

    private func goalField(_ label: String, text: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("—", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
        }
    }

    private func load() {
        let parsedTargets = UserDataService.parseTargets()
        var hydratedTargets: [Int: (Int, Int, Int, Int)] = [:]
        for index in dayKeys.indices {
            hydratedTargets[index] = parsedTargets[index] ?? (2500, 175, 250, 80)
        }
        weeklyTargets = hydratedTargets
        loadDay(index: selectedDayIndex)

        let goals = UserDataService.loadGoals()
        sodiumMax   = goals["sodium_mg_max"].map(String.init) ?? ""
        fiberMin    = goals["fiber_g_min"].map(String.init) ?? ""
        alcoholMax  = goals["alcohol_g_max"].map(String.init) ?? ""
        caffeineMax = goals["caffeine_mg_max"].map(String.init) ?? ""
    }

    private func save() {
        saveCurrentDayToDraft(index: selectedDayIndex)
        let persistedTargets = Dictionary(uniqueKeysWithValues: dayKeys.enumerated().map { index, key in
            let target = weeklyTargets[index] ?? (2500, 175, 250, 80)
            return (key, [target.0, target.1, target.2, target.3])
        })
        UserDataService.setTargets(persistedTargets)

        var goals: [String: Int] = [:]
        if let v = Int(sodiumMax),   v > 0 { goals["sodium_mg_max"]  = v }
        if let v = Int(fiberMin),    v > 0 { goals["fiber_g_min"]    = v }
        if let v = Int(alcoholMax),  v > 0 { goals["alcohol_g_max"]  = v }
        if let v = Int(caffeineMax), v > 0 { goals["caffeine_mg_max"] = v }
        UserDataService.saveGoals(goals)
    }

    private func loadDay(index: Int) {
        let target = weeklyTargets[index] ?? (2500, 175, 250, 80)
        protein = "\(target.1)"
        carbs = "\(target.2)"
        fat = "\(target.3)"
    }

    private func saveCurrentDayToDraft(index: Int) {
        let p = Int(protein) ?? 0
        let c = Int(carbs) ?? 0
        let f = Int(fat) ?? 0
        let kcal = Int(NutritionConstants.computeCalories(proteinG: Double(p), carbsG: Double(c), fatG: Double(f)))
        weeklyTargets[index] = (kcal, p, c, f)
    }
}
