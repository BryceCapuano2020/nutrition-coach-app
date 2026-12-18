import SwiftUI

struct ChatPanelView: View {
    @Binding var showChat: Bool
    @Binding var chatOffset: CGFloat
    let panelWidth: CGFloat
    @ObservedObject var vm: ChatViewModel
    @Binding var pendingPhotoData: Data?
    let isScrollLocked: Bool
    let onMounted: () -> Void
    let onSend: (String, Data?) -> Void
    let onFocusChange: (Bool) -> Void
    let onInteraction: () -> Void
    let lastSendFailed: Bool
    let onRetry: () -> Void

    var body: some View {
        NavigationStack {
            ChatMessageList(
                messages: vm.messages,
                isLoading: vm.isLoading,
                hasHydratedStartupHistory: vm.hasHydratedStartupHistory,
                scrollDisabled: isScrollLocked,
                onMounted: onMounted,
                onDelete: vm.deleteMessage,
                onImageTap: { _ in }
            )
            .equatable()
            .scrollDisabled(isScrollLocked)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if lastSendFailed {
                        Button {
                            onRetry()
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                    }

                    ChatComposer(
                        isSending: vm.isLoading,
                        onMounted: onMounted,
                        onSend: onSend,
                        onFocusChange: onFocusChange,
                        onInteraction: onInteraction,
                        pendingPhotoFromFoodLog: $pendingPhotoData
                    )
                    .equatable()
                }
            }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) { showChat = false }
                    } label: {
                        Image(systemName: "chevron.right")
                            .fontWeight(.semibold)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .ignoresSafeArea(.keyboard)
        .frame(width: panelWidth)
        .scrollDisabled(chatOffset != 0)
        .offset(x: showChat ? chatOffset : -panelWidth)
        .allowsHitTesting(showChat)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let startX = value.startLocation.x
                    guard abs(dx) > abs(dy), dx < 0, startX > panelWidth * 0.75 else { return }
                    chatOffset = dx
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let startX = value.startLocation.x
                    let panelW = panelWidth
                    let isHorizontal = abs(dx) > abs(dy) * 1.5
                    guard isHorizontal, dx < 0, startX > panelWidth * 0.75, abs(dx) > panelW * 0.3 else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { chatOffset = 0 }
                        return
                    }
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    withAnimation(.easeInOut(duration: 0.25)) { showChat = false }
                }
        )
        .zIndex(1)
    }
}
