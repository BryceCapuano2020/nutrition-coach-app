import SwiftUI
import UserNotifications

struct FoodLogRootView: View {
    static let initialProactiveDelay: TimeInterval = 8
    static let interactionIdleDelay: TimeInterval = 6
    static let initialHistoryUpgradeDelay: TimeInterval = 3
    static let historyUpgradeIdleDelay: TimeInterval = 2

    @StateObject private var vm: ChatViewModel = {
        let t = StartupTimer.mark("ChatViewModel.init()")
        let vm = ChatViewModel()
        StartupTimer.end("ChatViewModel.init()", since: t)
        return vm
    }()
    @State private var showProfile = false
    @State private var showChat = false
    @State private var profileEverShown = false
    @State private var chatEverShown = false
    @StateObject private var network: NetworkMonitor = {
        let t = StartupTimer.mark("NetworkMonitor.init()")
        let n = NetworkMonitor()
        StartupTimer.end("NetworkMonitor.init()", since: t)
        return n
    }()
    #if DEBUG
    @State private var keyboardObserver = KeyboardTimingObserver()
    #endif
    @State private var profileOffset: CGFloat = 0
    @State private var chatOffset: CGFloat = 0
    @State private var foodLogVisibleAt = Date()
    @State private var lastInteractionAt = Date()
    @State private var hasUserInteracted = false
    @State private var isChatComposerFocused = false
    @State private var didStartInitialHydration = false
    @State private var proactiveTask: Task<Void, Never>?
    @State private var historyUpgradeTask: Task<Void, Never>?
    @State private var handledNotificationKeys: Set<String> = []
    @ObservedObject var launchReadiness: LaunchReadinessState

    private var isChatScrollLocked: Bool {
        chatOffset != 0
    }

    private var isFoodLogScrollLocked: Bool {
        showProfile || showChat ||
        profileOffset != 0 || chatOffset != 0
    }

    private var panelWidth: CGFloat { UIScreen.main.bounds.width }

    var body: some View {
        #if DEBUG
        let _ = keyboardObserver  // keep observer alive
        #endif
        ZStack {
            NavigationStack {
                FoodLogContainer(
                    isEmbedded: true,
                    isScrollDisabled: isFoodLogScrollLocked,
                    onInitialDataReady: launchReadiness.markMealsReady,
                    onCameraCapture: handleCameraCapture,
                    onOpenProfile: {
                        dismissKeyboard()
                        recordInteraction()
                        profileEverShown = true
                        withAnimation(.easeInOut(duration: 0.3)) { showProfile = true }
                    },
                    onOpenChat: {
                        dismissKeyboard()
                        recordInteraction()
                        chatEverShown = true
                        withAnimation(.easeInOut(duration: 0.3)) { showChat = true }
                    }
                )
                .equatable()
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !network.isOnline {
                        HStack(spacing: 6) {
                            Image(systemName: "wifi.slash")
                            Text("No internet connection")
                                .font(.caption)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color.orange)
                    }
                }
                .navigationTitle("Food Log")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Chat") {
                            dismissKeyboard()
                            recordInteraction()
                            chatEverShown = true
                            withAnimation(.easeInOut(duration: 0.3)) { showChat = true }
                        }
                        .padding(.horizontal, 8)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Profile") {
                            dismissKeyboard()
                            recordInteraction()
                            profileEverShown = true
                            withAnimation(.easeInOut(duration: 0.3)) { showProfile = true }
                        }
                        .padding(.horizontal, 8)
                    }
                }
            }
            .allowsHitTesting(!(showProfile || showChat))

            if profileEverShown {
                ProfilePanelContainer(
                    showProfile: $showProfile,
                    profileOffset: $profileOffset,
                    panelWidth: panelWidth,
                    preloadChartData: launchReadiness.shouldPreloadPanels,
                    onBaseReady: {},
                    onFullReady: launchReadiness.markProfileReady
                )
            }

            if chatEverShown {
                ChatPanelContainer(
                    showChat: $showChat,
                    chatOffset: $chatOffset,
                    panelWidth: panelWidth,
                    vm: vm,
                    pendingPhotoData: $vm.pendingPhotoData,
                    isScrollLocked: isChatScrollLocked,
                    onMounted: launchReadiness.markChatReady,
                    onSend: sendMessage,
                    onFocusChange: { focused in
                        StartupTimer.log("FoodLogRootView.onFocusChange(\(focused))")
                        isChatComposerFocused = focused
                        if focused {
                            recordInteraction()
                            proactiveTask?.cancel()
                            historyUpgradeTask?.cancel()
                        } else {
                            lastInteractionAt = Date()
                            scheduleProactiveChecks()
                            scheduleHistoryUpgrades()
                        }
                    },
                    onInteraction: { recordInteraction() },
                    lastSendFailed: vm.lastSendFailed,
                    onRetry: { Task { await vm.retry() } }
                )
                .equatable()
            }
        }
        .onAppear {
            StartupTimer.log("FoodLogRootView.onAppear")
            #if DEBUG
            MainThreadMonitor.start(intervalMs: 100)
            #endif
            PerfTrace.emit("ChatScreenVisible")
            launchReadiness.beginIfNeeded()
            preloadPanelsIfNeeded()
            markVisible()
            let t1 = StartupTimer.mark("handleNotificationLaunchIfNeeded")
            handleNotificationLaunchIfNeeded()
            StartupTimer.end("handleNotificationLaunchIfNeeded", since: t1)
            let t2 = StartupTimer.mark("startInitialHydrationIfNeeded (kick off)")
            startInitialHydrationIfNeeded()
            StartupTimer.end("startInitialHydrationIfNeeded (kick off)", since: t2)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            markVisible()
            handleNotificationLaunchIfNeeded()
            scheduleProactiveChecks()
        }
        .onChange(of: vm.hasHydratedStartupHistory) { _, hydrated in
            guard hydrated else { return }
            StartupTimer.log("hasHydratedStartupHistory → true, scheduling proactive checks")
            launchReadiness.markHistoryReady()
            scheduleProactiveChecks()
            scheduleHistoryUpgrades()
        }
        .onChange(of: vm.isLoading) { _, loading in
            if loading {
                proactiveTask?.cancel()
                historyUpgradeTask?.cancel()
            } else {
                scheduleProactiveChecks()
                scheduleHistoryUpgrades()
            }
        }
        .onChange(of: showProfile) { _, visible in
            if !visible { profileOffset = 0 }
        }
        .onChange(of: showChat) { _, visible in
            if !visible { chatOffset = 0 }
        }
        .onChange(of: launchReadiness.shouldPreloadPanels) { _, shouldPreload in
            guard shouldPreload else { return }
            preloadPanelsIfNeeded()
        }
        .onDisappear {
            proactiveTask?.cancel()
            proactiveTask = nil
            historyUpgradeTask?.cancel()
            historyUpgradeTask = nil
        }
    }

    // MARK: - Proactive check logic (unchanged)

    static func shouldRunProactiveCheck(
        isFocused: Bool,
        isLoading: Bool,
        hasHydratedInitialHistory: Bool,
        hasUserInteracted: Bool,
        visibleAt: Date,
        lastInteractionAt: Date,
        now: Date = Date(),
        initialDelay: TimeInterval = initialProactiveDelay,
        interactionIdleDelay: TimeInterval = interactionIdleDelay
    ) -> Bool {
        guard !isFocused, !isLoading, hasHydratedInitialHistory else { return false }
        if hasUserInteracted {
            return now.timeIntervalSince(lastInteractionAt) >= interactionIdleDelay
        }
        return now.timeIntervalSince(visibleAt) >= initialDelay
    }

    static func shouldUpgradeHydratedHistory(
        isFocused: Bool,
        isLoading: Bool,
        hasHydratedInitialHistory: Bool,
        hasPendingHistoryUpgrades: Bool,
        hasUserInteracted: Bool,
        visibleAt: Date,
        lastInteractionAt: Date,
        now: Date = Date(),
        initialDelay: TimeInterval = initialHistoryUpgradeDelay,
        interactionIdleDelay: TimeInterval = historyUpgradeIdleDelay
    ) -> Bool {
        guard !isFocused, !isLoading, hasHydratedInitialHistory, hasPendingHistoryUpgrades else { return false }
        if hasUserInteracted {
            return now.timeIntervalSince(lastInteractionAt) >= interactionIdleDelay
        }
        return now.timeIntervalSince(visibleAt) >= initialDelay
    }

    private func markVisible() {
        foodLogVisibleAt = Date()
        if !hasUserInteracted {
            lastInteractionAt = foodLogVisibleAt
        }
    }

    private func recordInteraction() {
        hasUserInteracted = true
        lastInteractionAt = Date()
        proactiveTask?.cancel()
        historyUpgradeTask?.cancel()
    }

    private func startInitialHydrationIfNeeded() {
        guard !didStartInitialHydration else { return }
        didStartInitialHydration = true
        StartupTimer.log("startInitialHydrationIfNeeded: creating Task")
        Task {
            StartupTimer.log("startup hydration task started")
            await vm.hydrateStartupHistoryIfNeeded()
            StartupTimer.log("startup hydration task finished")
        }
    }

    private func scheduleProactiveChecks() {
        proactiveTask?.cancel()
        let delay = hasUserInteracted ? Self.interactionIdleDelay : Self.initialProactiveDelay
        proactiveTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard Self.shouldRunProactiveCheck(
                isFocused: isChatComposerFocused,
                isLoading: vm.isLoading,
                hasHydratedInitialHistory: vm.hasHydratedStartupHistory,
                hasUserInteracted: hasUserInteracted,
                visibleAt: foodLogVisibleAt,
                lastInteractionAt: lastInteractionAt
            ) else { return }
            await vm.runProactiveChecks()
        }
    }

    private func scheduleHistoryUpgrades() {
        historyUpgradeTask?.cancel()
        let delay = hasUserInteracted ? Self.historyUpgradeIdleDelay : Self.initialHistoryUpgradeDelay
        historyUpgradeTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let hasPendingHistoryUpgrades = vm.hasPendingPreviewUpgrades || vm.hasPendingMarkdownUpgrades
            guard Self.shouldUpgradeHydratedHistory(
                isFocused: isChatComposerFocused,
                isLoading: vm.isLoading,
                hasHydratedInitialHistory: vm.hasHydratedStartupHistory,
                hasPendingHistoryUpgrades: hasPendingHistoryUpgrades,
                hasUserInteracted: hasUserInteracted,
                visibleAt: foodLogVisibleAt,
                lastInteractionAt: lastInteractionAt
            ) else { return }
            await vm.upgradeHydratedPreviewMessagesIfNeeded()
            vm.enableHydratedMarkdownParsingIfNeeded()
        }
    }

    private func sendMessage(text: String, imageData: Data?) {
        recordInteraction()
        Task { await vm.send(text: text, imageData: imageData) }
    }

    private func handleCameraCapture(_ data: Data) {
        vm.pendingPhotoData = data
        chatEverShown = true
        withAnimation(.easeInOut(duration: 0.3)) { showChat = true }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func preloadPanelsIfNeeded() {
        guard launchReadiness.shouldPreloadPanels else { return }
        profileEverShown = true
        // Stagger chat panel creation to avoid blocking main thread
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
            chatEverShown = true
        }
    }

    private func handleNotificationLaunchIfNeeded() {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            let now = Date()
            let eligible = notifications
                .filter { now.timeIntervalSince($0.date) < 3600 }
                .filter { notification in
                    let id = notification.request.identifier
                    return id == NotificationService.ID.lunch || id == NotificationService.ID.eod || id == NotificationService.ID.weekly
                }
                .sorted { $0.date < $1.date }

            guard let notification = eligible.last else { return }
            let key = "\(notification.request.identifier)|\(notification.date.timeIntervalSince1970)"

            Task { @MainActor in
                guard !handledNotificationKeys.contains(key) else { return }
                handledNotificationKeys.insert(key)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notification.request.identifier])
                recordInteraction()
                // Open the Chat panel to show the triggered message
                chatEverShown = true
                withAnimation(.easeInOut(duration: 0.3)) { showChat = true }
                switch notification.request.identifier {
                case NotificationService.ID.lunch:
                    await vm.triggerLunchCheck()
                case NotificationService.ID.eod:
                    await vm.triggerEOD()
                case NotificationService.ID.weekly:
                    await vm.triggerWeeklyReview()
                default:
                    break
                }
            }
        }
    }
}

// MARK: - FoodLogContainer

/// Wraps FoodLogView with Equatable conformance so `.equatable()` can short-circuit
/// body re-evaluation when the panel's inputs haven't changed (e.g. during gestures
/// or ChatViewModel @Published cascades).
private struct FoodLogContainer: View, Equatable {
    let isEmbedded: Bool
    let isScrollDisabled: Bool
    let onInitialDataReady: () -> Void
    let onCameraCapture: ((Data) -> Void)?
    let onOpenProfile: (() -> Void)?
    let onOpenChat: (() -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        // isPresented is always .constant(true); closures are semantically stable
        lhs.isEmbedded == rhs.isEmbedded &&
        lhs.isScrollDisabled == rhs.isScrollDisabled
    }

    var body: some View {
        FoodLogView(
            isPresented: .constant(true),
            isScrollDisabled: isScrollDisabled,
            onInitialDataReady: onInitialDataReady,
            isEmbedded: isEmbedded,
            onCameraCapture: onCameraCapture,
            onOpenProfile: onOpenProfile,
            onOpenChat: onOpenChat
        )
    }
}

// MARK: - ProfilePanelContainer

/// Wraps ProfileView with its drag-to-close gesture. Conforms to Equatable so that
/// `.equatable()` prevents body re-evaluation when none of the panel's inputs changed.
private struct ProfilePanelContainer: View, Equatable {
    @Binding var showProfile: Bool
    @Binding var profileOffset: CGFloat
    let panelWidth: CGFloat
    let preloadChartData: Bool
    let onBaseReady: () -> Void
    let onFullReady: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.showProfile == rhs.showProfile &&
        lhs.profileOffset == rhs.profileOffset &&
        lhs.panelWidth == rhs.panelWidth &&
        lhs.preloadChartData == rhs.preloadChartData
    }

    var body: some View {
        ProfileView(
            isPresented: $showProfile,
            preloadChartData: preloadChartData,
            onBaseReady: onBaseReady,
            onFullReady: onFullReady
        )
        .ignoresSafeArea(.keyboard)
        .frame(width: panelWidth)
        .scrollDisabled(profileOffset != 0)
        // Profile slides in from the RIGHT: off-screen = panelWidth, on-screen = 0
        .offset(x: showProfile ? profileOffset : panelWidth)
        .allowsHitTesting(showProfile)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let startX = value.startLocation.x
                    // Drag from left edge of panel rightward to close
                    guard abs(dx) > abs(dy), dx > 0, startX < panelWidth * 0.25 else { return }
                    profileOffset = dx
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let startX = value.startLocation.x
                    let panelW = panelWidth
                    let isHorizontal = abs(dx) > abs(dy) * 1.5
                    guard isHorizontal, dx > 0, startX < panelWidth * 0.25, abs(dx) > panelW * 0.3 else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { profileOffset = 0 }
                        return
                    }
                    withAnimation(.easeInOut(duration: 0.25)) { showProfile = false }
                }
        )
        .zIndex(1)
    }
}

// MARK: - ChatPanelContainer

/// Wraps ChatPanelView with Equatable conformance so `.equatable()` can short-circuit
/// body re-evaluation when none of the panel's inputs changed (e.g. during profile swipes
/// or @State mutations triggered by keyboard focus changes).
private struct ChatPanelContainer: View, Equatable {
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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.showChat == rhs.showChat &&
        lhs.chatOffset == rhs.chatOffset &&
        lhs.panelWidth == rhs.panelWidth &&
        lhs.isScrollLocked == rhs.isScrollLocked &&
        lhs.lastSendFailed == rhs.lastSendFailed &&
        lhs.pendingPhotoData == rhs.pendingPhotoData
        // vm changes are observed independently inside ChatPanelView
        // closures (onMounted, onSend, etc.) are semantically stable
    }

    var body: some View {
        ChatPanelView(
            showChat: $showChat,
            chatOffset: $chatOffset,
            panelWidth: panelWidth,
            vm: vm,
            pendingPhotoData: $pendingPhotoData,
            isScrollLocked: isScrollLocked,
            onMounted: onMounted,
            onSend: onSend,
            onFocusChange: onFocusChange,
            onInteraction: onInteraction,
            lastSendFailed: lastSendFailed,
            onRetry: onRetry
        )
    }
}
