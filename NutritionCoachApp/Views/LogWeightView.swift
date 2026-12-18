import SwiftUI

struct LogWeightView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var weightEntry = ""
    @State private var history: [WeightLog] = []

    private let displayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Today")
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("0.0", text: $weightEntry)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .fontWeight(.medium)
                    Text("lbs")
                        .foregroundStyle(.secondary)
                }
            }

            if !history.isEmpty {
                Section("History") {
                    ForEach(history.reversed()) { entry in
                        HStack {
                            Text(displayFmt.string(from: DateHelpers.ymd.date(from: entry.date) ?? Date()))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1f lbs", entry.weightLb))
                                .fontWeight(.medium)
                        }
                    }
                }
            }
        }
        .navigationTitle("Log Weight")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    if let w = Double(weightEntry), w > 0 {
                        UserDataService.logWeight(w)
                        weightEntry = ""
                    }
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .task { await loadHistory() }
    }

    private func loadHistory() async {
        history = await Task.detached(priority: .userInitiated) {
            (try? AppDatabase.shared.getWeightHistory()) ?? []
        }.value
    }
}
