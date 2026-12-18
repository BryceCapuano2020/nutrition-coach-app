import SwiftUI
import PhotosUI

struct ChatComposer: View, Equatable {
    let isSending: Bool
    let onMounted: () -> Void
    let onSend: (String, Data?) -> Void
    let onFocusChange: (Bool) -> Void
    let onInteraction: () -> Void
    /// When non-nil on appear, load into local pendingImageData/previewImage and clear the binding.
    @Binding var pendingPhotoFromFoodLog: Data?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isSending == rhs.isSending
    }

    @State private var input = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var pendingImageData: Data?
    @State private var previewImage: UIImage?
    @State private var didLogFirstFocus = false
    @State private var didLogFirstKeystroke = false
    @FocusState private var inputFocused: Bool

    private var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingImageData != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let preview = previewImage {
                HStack {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Spacer()
                    Button {
                        pendingImageData = nil
                        previewImage = nil
                        selectedPhoto = nil
                        onInteraction()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 20))
                        .foregroundColor(.blue)
                }

                TextField("Message chat...", text: $input, axis: .vertical)
                    .lineSpacing(4)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .onSubmit { sendMessage() }
                    .simultaneousGesture(TapGesture().onEnded {
                        StartupTimer.log("👆 TextField TAP detected (gesture)")
                    })

                Button(action: sendMessage) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28))
                        .foregroundColor(canSend ? .blue : .gray)
                }
                .disabled(!canSend || isSending)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.regularMaterial)
        .onAppear {
            StartupTimer.log("ChatComposer.onAppear")
            onMounted()
            // Load any photo handed off from FoodLog
            if let photoData = pendingPhotoFromFoodLog {
                Task {
                    let compressed = await ImageCompression.compressImageAsync(photoData)
                    await MainActor.run {
                        pendingImageData = compressed
                        previewImage = UIImage(data: compressed)
                    }
                }
                pendingPhotoFromFoodLog = nil
            }
        }
        .onChange(of: pendingPhotoFromFoodLog) { _, photoData in
            guard let photoData else { return }
            Task {
                let compressed = await ImageCompression.compressImageAsync(photoData)
                await MainActor.run {
                    pendingImageData = compressed
                    previewImage = UIImage(data: compressed)
                }
            }
            pendingPhotoFromFoodLog = nil
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            onInteraction()
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                let compressed = await ImageCompression.compressImageAsync(data)
                await MainActor.run {
                    pendingImageData = compressed
                    previewImage = UIImage(data: compressed)
                }
            }
        }
        .onChange(of: inputFocused) { _, focused in
            StartupTimer.log("inputFocused changed → \(focused)")
            if focused, !didLogFirstFocus {
                didLogFirstFocus = true
                PerfTrace.emit("ComposerFirstFocus")
                StartupTimer.log("ComposerFirstFocus (keyboard should appear)")
            }
            onFocusChange(focused)
        }
        .onChange(of: input) { oldValue, newValue in
            guard !didLogFirstKeystroke else { return }
            guard oldValue.isEmpty, !newValue.isEmpty else { return }
            didLogFirstKeystroke = true
            PerfTrace.emit("ComposerFirstKeystroke")
            StartupTimer.log("ComposerFirstKeystroke")
        }
    }

    private func sendMessage() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        onInteraction()
        let imageData = pendingImageData
        input = ""
        pendingImageData = nil
        previewImage = nil
        selectedPhoto = nil
        onSend(text, imageData)
    }
}
