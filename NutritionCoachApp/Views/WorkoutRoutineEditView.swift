import SwiftUI

struct WorkoutRoutineEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 300)
                    .font(.system(.body, design: .monospaced))
            }
        }
        .navigationTitle("Workout Routine")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    UserDataService.writeRoutine(text)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .onAppear { text = UserDataService.readRoutine() }
    }
}
