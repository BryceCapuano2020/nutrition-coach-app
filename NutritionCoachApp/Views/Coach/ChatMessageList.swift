import SwiftUI

struct ChatMessageList: View, Equatable {
    let messages: [ChatMessage]
    let isLoading: Bool
    let hasHydratedStartupHistory: Bool
    let scrollDisabled: Bool
    let onMounted: () -> Void
    let onDelete: (ChatMessage) -> Void
    let onImageTap: (UIImage) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.messages == rhs.messages &&
        lhs.isLoading == rhs.isLoading &&
        lhs.scrollDisabled == rhs.scrollDisabled
    }

    @State private var handledInitialHydration = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(messages) { msg in
                        MessageBubble(
                            message: msg,
                            onDelete: { onDelete(msg) },
                            onImageTap: onImageTap
                        )
                        .id(msg.id)
                    }
                    if isLoading {
                        HStack {
                            TypingIndicator()
                            Spacer()
                        }
                        .id("typing")
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDisabled(scrollDisabled)
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .onAppear {
                StartupTimer.log("ChatMessageList.onAppear")
                onMounted()
            }
            .onChange(of: messages.count) { oldCount, newCount in
                StartupTimer.log("messages.count changed \(oldCount) → \(newCount)")
                guard newCount > 0 else { return }
                if hasHydratedStartupHistory && !handledInitialHydration {
                    handledInitialHydration = true
                    PerfTrace.emit("ChatInitialScroll")
                    StartupTimer.log("ChatInitialScroll handled (defaultScrollAnchor positions)")
                    // No scrollTo here — defaultScrollAnchor(.bottom) handles initial positioning
                    // using estimated heights, avoiding a full LazyVStack measurement pass (~3s).
                    return
                }
                guard newCount > oldCount else { return }
                withAnimation {
                    if isLoading {
                        proxy.scrollTo("typing", anchor: .bottom)
                    } else {
                        proxy.scrollTo(messages.last?.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: isLoading) { _, loading in
                guard handledInitialHydration, loading else { return }
                withAnimation {
                    proxy.scrollTo("typing", anchor: .bottom)
                }
            }
        }
    }
}
