import SwiftUI

struct OnboardingView: View {
    @State private var currentStep = 0

    // Step 1
    @State private var inviteCode = ""
    @State private var isValidatingCode = false
    @State private var codeError: String?

    // Step 2
    @State private var age = ""
    @State private var gender = "Male"
    @State private var heightStr = ""
    @State private var weightStr = ""

    // Step 3
    @State private var goalText = ""

    // Step 4
    @State private var isGeneratingMacros = false
    @State private var macrosGenerated = false
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""

    var onComplete: () -> Void

    private var canContinue: Bool {
        switch currentStep {
        case 0: return true
        case 1: return !inviteCode.trimmingCharacters(in: .whitespaces).isEmpty && !isValidatingCode
        case 2: return true
        case 3: return !goalText.trimmingCharacters(in: .whitespaces).isEmpty
        case 4: return macrosGenerated && !isGeneratingMacros
        default: return false
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                // Progress dots
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { step in
                        Circle()
                            .fill(step <= currentStep ? Color.primary : Color.secondary.opacity(0.25))
                            .frame(width: 7, height: 7)
                            .animation(.spring(duration: 0.3), value: currentStep)
                    }
                }
                .padding(.top, 60)
                .padding(.bottom, 8)
                .opacity(currentStep == 0 ? 0 : 1)

                // Step cards
                ZStack {
                    if currentStep == 0 {
                        WelcomeStep()
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing),
                                removal: .move(edge: .leading)
                            ))
                    } else if currentStep == 1 {
                        InviteCodeStep(inviteCode: $inviteCode, error: codeError)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing),
                                removal: .move(edge: .leading)
                            ))
                    } else if currentStep == 2 {
                        AboutYouStep(age: $age, gender: $gender, height: $heightStr, weight: $weightStr)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing),
                                removal: .move(edge: .leading)
                            ))
                    } else if currentStep == 3 {
                        GoalStep(goalText: $goalText)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing),
                                removal: .move(edge: .leading)
                            ))
                    } else if currentStep == 4 {
                        MacroPlanStep(
                            isGenerating: $isGeneratingMacros,
                            isGenerated: $macrosGenerated,
                            protein: $protein,
                            carbs: $carbs,
                            fat: $fat
                        )
                        .onAppear { generateMacros() }
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing),
                            removal: .move(edge: .leading)
                        ))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Continue button
                Button(action: advance) {
                    Group {
                        if isValidatingCode {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Text(currentStep == 4 ? "Start" : (currentStep == 0 ? "Get Started" : "Continue"))
                                .font(.headline)
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(canContinue ? Color.accentColor : Color.secondary.opacity(0.35))
                    )
                }
                .disabled(!canContinue)
                .padding(.horizontal, 24)
                .padding(.bottom, 48)
                .animation(.spring(duration: 0.3), value: canContinue)
            }
        }
    }

    // MARK: - Actions

    private func advance() {
        if currentStep == 1 {
            Task { await validateAndAdvance() }
        } else if currentStep == 4 {
            complete()
        } else {
            withAnimation(.spring(duration: 0.4)) {
                currentStep += 1
            }
        }
    }

    private func validateAndAdvance() async {
        let trimmed = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        #if DEBUG
        let isDevBypass = trimmed.uppercased() == "DEV"
        #else
        let isDevBypass = false
        #endif

        if !isDevBypass {
            isValidatingCode = true
            defer { isValidatingCode = false }
            do {
                _ = try await BackendService.register(inviteCode: trimmed)
                codeError = nil
            } catch {
                codeError = (error as? LocalizedError)?.errorDescription ?? "We couldn't verify that invite code."
                await BackendService.sendClientEvent(
                    .onboardingRegistrationFailed,
                    metadata: ["error": String(describing: error), "stage": "register"]
                )
                return
            }
        }

        withAnimation(.spring(duration: 0.4)) {
            currentStep += 1
        }
    }

    private func generateMacros() {
        guard !isGeneratingMacros && !macrosGenerated else { return }
        isGeneratingMacros = true
        let ageInt = Int(age) ?? 25
        let weightLb = Double(weightStr) ?? 170
        let heightVal = heightStr.isEmpty ? "5'9\"" : heightStr
        Task {
            do {
                let result = try await LLMService.suggestMacroTargets(
                    age: ageInt,
                    gender: gender,
                    height: heightVal,
                    weightLb: weightLb,
                    goal: goalText
                )
                await MainActor.run {
                    protein = String(result.protein)
                    carbs = String(result.carbs)
                    fat = String(result.fat)
                    withAnimation(.spring(duration: 0.5)) {
                        macrosGenerated = true
                        isGeneratingMacros = false
                    }
                }
            } catch {
                await MainActor.run {
                    protein = "175"
                    carbs = "250"
                    fat = "80"
                    withAnimation(.spring(duration: 0.5)) {
                        macrosGenerated = true
                        isGeneratingMacros = false
                    }
                }
            }
        }
    }

    private func complete() {
        let weight = Double(weightStr) ?? 0
        UserDataService.seedProfile(
            weightLb: weight,
            goal: goalText,
            age: Int(age),
            gender: gender,
            height: heightStr.isEmpty ? nil : heightStr
        )

        let p = Int(protein) ?? 175
        let c = Int(carbs) ?? 250
        let f = Int(fat) ?? 80
        let kcal = p * 4 + c * 4 + f * 9
        let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        let targets = Dictionary(uniqueKeysWithValues: days.map { ($0, [kcal, p, c, f]) })
        UserDataService.setTargets(targets)

        if weight > 0 {
            UserDataService.logWeight(weight)
        }

        NotificationService.requestPermission()
        NotificationService.ensureRemindersScheduled()
        Config.hasCompletedOnboarding = true
        onComplete()
    }
}

// MARK: - Step Views

private struct WelcomeStep: View {
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                Text("Nutrition Chat")
                    .font(.largeTitle).bold()
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 24)
                Text("Your personal AI nutrition coach.\nLog meals, track macros, reach your goals.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 16)
            }
            .padding(.horizontal, 32)
            Spacer()
            Spacer()
        }
        .onAppear {
            withAnimation(.spring(duration: 0.6).delay(0.1)) {
                appeared = true
            }
        }
    }
}

private struct InviteCodeStep: View {
    @Binding var inviteCode: String
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Enter your\ninvite code")
                    .font(.largeTitle).bold()
                Text("This beta build is invite-only.")
                    .font(.body).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField("Invite code", text: $inviteCode)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.body)
                    .padding()
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))

                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 32)
        .padding(.top, 20)
    }
}

private struct AboutYouStep: View {
    @Binding var age: String
    @Binding var gender: String
    @Binding var height: String
    @Binding var weight: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("About you")
                        .font(.largeTitle).bold()
                    Text("Help us personalize your macro targets.")
                        .font(.body).foregroundStyle(.secondary)
                }

                VStack(spacing: 16) {
                    fieldRow(label: "Age", placeholder: "e.g. 28", text: $age, keyboard: .numberPad)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Gender")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Picker("Gender", selection: $gender) {
                            Text("Male").tag("Male")
                            Text("Female").tag("Female")
                            Text("Other").tag("Other")
                        }
                        .pickerStyle(.segmented)
                    }

                    fieldRow(label: "Height", placeholder: "e.g. 5'10\"", text: $height, keyboard: .default)
                    fieldRow(label: "Weight (lbs)", placeholder: "e.g. 175", text: $weight, keyboard: .decimalPad)
                }

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 120)
        }
    }

    @ViewBuilder
    private func fieldRow(label: String, placeholder: String, text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .font(.body)
                .padding()
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
        }
    }
}

private struct GoalStep: View {
    @Binding var goalText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Your goal")
                    .font(.largeTitle).bold()
                Text("Describe what you want to achieve\nin your own words.")
                    .font(.body).foregroundStyle(.secondary)
            }

            TextField(
                "e.g. Lose 15 lbs while keeping muscle, eat cleaner, feel more energetic...",
                text: $goalText,
                axis: .vertical
            )
            .lineLimit(4...8)
            .font(.body)
            .padding()
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))

            Spacer()
        }
        .padding(.horizontal, 32)
        .padding(.top, 20)
    }
}

private struct MacroPlanStep: View {
    @Binding var isGenerating: Bool
    @Binding var isGenerated: Bool
    @Binding var protein: String
    @Binding var carbs: String
    @Binding var fat: String

    private var calories: Int {
        (Int(protein) ?? 0) * 4 + (Int(carbs) ?? 0) * 4 + (Int(fat) ?? 0) * 9
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your plan")
                        .font(.largeTitle).bold()
                    Text("Personalized daily macro targets based on your profile.")
                        .font(.body).foregroundStyle(.secondary)
                }

                if isGenerating {
                    VStack(spacing: 16) {
                        ProgressView().scaleEffect(1.4)
                        Text("Crafting your plan…")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                } else if isGenerated {
                    VStack(spacing: 24) {
                        MacroPreviewDonut(
                            protein: Int(protein) ?? 0,
                            carbs: Int(carbs) ?? 0,
                            fat: Int(fat) ?? 0
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)

                        VStack(spacing: 12) {
                            macroRow(label: "Protein", value: $protein)
                            macroRow(label: "Carbs",   value: $carbs)
                            macroRow(label: "Fat",     value: $fat)

                            HStack {
                                Text("Calories")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(calories) kcal")
                                    .font(.subheadline).fontWeight(.medium)
                            }
                            .padding()
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
                        }

                        Text("You can adjust these anytime in your profile.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 120)
        }
    }

    @ViewBuilder
    private func macroRow(label: String, value: Binding<String>) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 4) {
                TextField("0", text: value)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .font(.body)
                Text("g").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
    }
}

// MARK: - MacroPreviewDonut

private struct MacroPreviewDonut: View {
    let protein: Int
    let carbs: Int
    let fat: Int

    private var calories: Int { protein * 4 + carbs * 4 + fat * 9 }

    private struct Slice {
        let name: String
        let grams: Int
        let kcal: Double
        let color: Color
    }

    private var slices: [Slice] {
        [
            Slice(name: "Protein", grams: protein, kcal: Double(protein) * 4, color: .blue),
            Slice(name: "Carbs",   grams: carbs,   kcal: Double(carbs) * 4,   color: .green),
            Slice(name: "Fat",     grams: fat,     kcal: Double(fat) * 9,     color: .yellow),
        ].filter { $0.kcal > 0 }
    }

    var body: some View {
        let total = slices.map(\.kcal).reduce(0, +)
        HStack(spacing: 20) {
            ZStack {
                if total > 0 {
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
                            path.addArc(center: CGPoint(x: cx, y: cy), radius: outer,
                                        startAngle: start, endAngle: end, clockwise: false)
                            path.addArc(center: CGPoint(x: cx, y: cy), radius: inner,
                                        startAngle: end, endAngle: start, clockwise: true)
                            path.closeSubpath()
                            context.fill(path, with: .color(slice.color))
                            start = end
                        }
                    }
                    .frame(width: 120, height: 120)
                } else {
                    Circle()
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 16)
                        .frame(width: 120, height: 120)
                }

                VStack(spacing: 1) {
                    Text("\(calories)")
                        .font(.system(size: 18, weight: .bold))
                    Text("kcal")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(slices, id: \.name) { slice in
                    HStack(spacing: 6) {
                        Circle().fill(slice.color).frame(width: 9, height: 9)
                        Text(slice.name).font(.subheadline)
                        Spacer()
                        Text("\(slice.grams)g")
                            .font(.subheadline).fontWeight(.medium)
                    }
                }
            }
        }
    }
}
