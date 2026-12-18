import SwiftUI

struct IngredientPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recentFoods: [FoodLog] = []
    @State private var selectedFood: FoodLog?
    @State private var showManual = false
    var onAdd: (IngredientEntry) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Quick Add") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button { showManual = true } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 18, weight: .medium))
                                    Text("Manual")
                                        .font(.caption).bold()
                                }
                                .frame(width: 58, height: 58)
                                .background(Color.blue.opacity(0.1))
                                .foregroundColor(.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            ForEach(recentFoods, id: \.id) { food in
                                Button { selectedFood = food } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(food.foodName)
                                            .font(.caption).bold()
                                            .lineLimit(2)
                                            .frame(maxWidth: 90, alignment: .leading)
                                        Text(food.quantityStr ?? "")
                                            .font(.caption2).foregroundColor(.secondary)
                                        Text("\(Int(food.calories ?? 0)) kcal")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                    .padding(8)
                                    .background(Color(.systemGray6))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                }
            }
            .navigationTitle("Add Ingredient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(item: $selectedFood) { food in
                NewLogSheet(prefill: food, onIngredient: { entry in
                    onAdd(entry)
                    dismiss()
                }, onSave: {})
            }
            .sheet(isPresented: $showManual) {
                NewLogSheet(onIngredient: { entry in
                    onAdd(entry)
                    dismiss()
                }, onSave: {})
            }
        }
        .onAppear {
            recentFoods = (try? AppDatabase.shared.getRecentUniqueFoods()) ?? []
        }
    }
}

// MARK: - MacroRow

struct MacroRow: View {
    let label: String
    let actual: Int
    let target: Int
    let unit: String

    var progress: Double { min(Double(actual) / Double(target), 1.0) }
    var color: Color { actual > Int(Double(target) * 1.05) ? .orange : actual >= Int(Double(target) * 0.9) ? .green : .blue }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.subheadline)
                Spacer()
                Text("\(actual) / \(target) \(unit)").font(.caption).foregroundColor(.secondary)
            }
            Capsule()
                .fill(.secondary.opacity(0.2))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule()
                            .fill(color)
                            .frame(width: g.size.width * max(progress, 0))
                    }
                }
        }
    }
}
