import SwiftUI

struct DateRangeBar: View {
    @Binding var range: ChartDateRange
    @State private var showCustomPicker = false

    var body: some View {
        VStack(spacing: 8) {
            Picker("Range", selection: $range.preset) {
                ForEach(ChartDateRange.Preset.allCases, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: range.preset) { _, preset in
                if preset == .custom { showCustomPicker = true }
            }

            if range.preset == .custom {
                VStack(spacing: 4) {
                    HStack {
                        Text("From").font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                        DatePicker("", selection: $range.customStart, in: ...range.customEnd, displayedComponents: .date)
                            .labelsHidden()
                        Spacer()
                    }
                    HStack {
                        Text("To").font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                        DatePicker("", selection: $range.customEnd, in: range.customStart...Date(), displayedComponents: .date)
                            .labelsHidden()
                        Spacer()
                    }
                }
                .padding(.horizontal, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: range.preset)
    }
}
