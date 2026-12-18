import SwiftUI

private enum StartupBubbleLogger {
    @MainActor static var seenKeys: Set<String> = []

    @MainActor
    static func logIfNeeded(for message: ChatMessage) {
        guard let dbMessageID = message.dbMessageID else { return }
        let key = "\(dbMessageID)|\(message.text.count)|\(message.isPreview)|\(message.parsedMarkdown != nil)|\(message.imageData != nil)"
        guard seenKeys.insert(key).inserted else { return }
        StartupTimer.log(
            "MessageBubble.onAppear id=\(dbMessageID) role=\(message.role) chars=\(message.text.count) preview=\(message.isPreview) parsed=\(message.parsedMarkdown != nil) image=\(message.imageData != nil)"
        )
    }
}

struct MessageBubble: View {
    private static let markdownLengthLimit = 600

    let message: ChatMessage
    var onDelete: (() -> Void)? = nil
    var onImageTap: ((UIImage) -> Void)? = nil

    @State private var cachedImage: UIImage?
    @State private var parsedText: AttributedString?
    var isUser: Bool { message.role == "user" }

    var body: some View {
        if message.role == "error" {
            Text(message.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contextMenu {
                    Button { UIPasteboard.general.string = message.text } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) { onDelete?() } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        } else {
        HStack(alignment: .bottom, spacing: 8) {
            if isUser { Spacer(minLength: 48) }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                if let uiImage = cachedImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 200, maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onTapGesture { onImageTap?(uiImage) }
                        .contextMenu {
                            Button(role: .destructive) { onDelete?() } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                if !message.text.isEmpty && message.text != "[photo]" {
                    Text(isUser ? AttributedString(message.text) : (message.parsedMarkdown ?? parsedText ?? AttributedString(message.text)))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        // .background(Color, in: Shape) composites the fill directly into the
                        // shape path — no CALayer mask, no offscreen buffer. Previously using
                        // .background(Color) + .clipShape() required two offscreen passes per
                        // bubble, causing ~550ms render cost × 8 messages = 4400ms block.
                        .background(
                            isUser ? Color.blue : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .foregroundStyle(isUser ? Color.white : Color.primary)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = message.text
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            Button(role: .destructive) { onDelete?() } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }

            if !isUser { Spacer(minLength: 48) }
        }
        .task(id: message.imageData) {
            if cachedImage == nil, let data = message.imageData {
                let decoded = await Task.detached(priority: .utility) { UIImage(data: data) }.value
                guard !Task.isCancelled else { return }
                cachedImage = decoded
            }
        }
        .onAppear {
            StartupBubbleLogger.logIfNeeded(for: message)
        }
        .task(id: "\(message.text)|\(message.allowsMarkdownParsing)") {
            // Startup-hydrated messages render as plain text first and only opt into
            // markdown parsing after the UI has had time to become interactive.
            guard message.parsedMarkdown == nil, message.allowsMarkdownParsing else { return }
            parsedText = nil
            if !isUser && !message.isPreview && Self.shouldParseMarkdown(message.text) {
                let parsed = await Task.detached(priority: .utility) {
                    try? AttributedString(
                        markdown: message.text,
                        options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    )
                }.value
                guard !Task.isCancelled else { return }
                parsedText = parsed
            }
        }
        } // else
    }

    private static func shouldParseMarkdown(_ text: String) -> Bool {
        guard text.count <= markdownLengthLimit else { return false }
        guard !text.contains("TOOL:") && !text.contains("[USER]") && !text.contains("[ASSISTANT]") else { return false }
        return text.contains("**") || text.contains("`") || text.contains("[") || text.contains("* ") || text.contains("1.")
    }
}

struct TypingIndicator: View {
    @State private var opacity = 0.3

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle()
                    .frame(width: 7, height: 7)
                    .foregroundStyle(Color.secondary)
                    .opacity(opacity)
                    .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.2), value: opacity)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { opacity = 1 }
    }
}
