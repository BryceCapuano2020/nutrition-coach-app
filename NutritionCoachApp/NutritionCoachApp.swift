import SwiftUI
import os
import Combine
import FirebaseCore
import FirebaseCrashlytics

// MARK: - Debug wall-clock timer
enum StartupTimer {
    private static let origin = CFAbsoluteTimeGetCurrent()
    static func log(_ label: String, file: String = #fileID, line: Int = #line) {
        #if DEBUG
        let ms = (CFAbsoluteTimeGetCurrent() - origin) * 1000
        print(String(format: "[⏱ %8.1fms] %@ (%@:%d)", ms, label, file, line))
        #endif
    }
    static func mark(_ label: String) -> CFAbsoluteTime {
        #if DEBUG
        log(label + " ▶ START")
        #endif
        return CFAbsoluteTimeGetCurrent()
    }
    static func end(_ label: String, since start: CFAbsoluteTime) {
        #if DEBUG
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let total = (CFAbsoluteTimeGetCurrent() - origin) * 1000
        print(String(format: "[⏱ %8.1fms] %@ ◀ END (%.1fms elapsed)", total, label, elapsed))
        #endif
    }
}

#if DEBUG
// MARK: - Keyboard lifecycle observer (debug only)
final class KeyboardTimingObserver {
    init() {
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidShow), name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide), name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidHide), name: UIResponder.keyboardDidHideNotification, object: nil)
        StartupTimer.log("KeyboardTimingObserver installed")
    }
    @objc private func keyboardWillShow(_ n: Notification) {
        let duration = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? -1
        StartupTimer.log("⌨️ keyboardWillShow (animDuration=\(duration)s)")
    }
    @objc private func keyboardDidShow(_ n: Notification) {}
    @objc private func keyboardWillHide(_ n: Notification) {}
    @objc private func keyboardDidHide(_ n: Notification) {}
}

// MARK: - Main thread heartbeat monitor (debug only)
enum MainThreadMonitor {
    private static var timer: Timer?
    private static var lastBeat = CFAbsoluteTimeGetCurrent()
    private static var lastReportedBlockAt = CFAbsoluteTimeGetCurrent()

    static func start(intervalMs: Int = 200) {
        let interval = Double(intervalMs) / 1000.0
        lastBeat = CFAbsoluteTimeGetCurrent()
        // Use RunLoop.main.add(forMode: .common) instead of scheduledTimer so the
        // heartbeat fires in BOTH .default AND UITrackingRunLoopMode (scrolling/keyboard).
        // scheduledTimer only runs in .default mode, producing false-positive "block"
        // reports of 13000ms+ during keyboard animations and touch tracking.
        let t = Timer(timeInterval: interval, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            let gap = (now - lastBeat) * 1000
            if gap > Double(intervalMs) * 1.5 {
                StartupTimer.log("🚨 MAIN THREAD BLOCKED for \(Int(gap))ms (expected \(intervalMs)ms)")
                if gap >= 1000, (now - lastReportedBlockAt) >= 30 {
                    lastReportedBlockAt = now
                    Task {
                        await BackendService.sendClientEvent(
                            .uiMainThreadBlocked,
                            metadata: [
                                "duration_ms": String(Int(gap)),
                                "monitor_interval_ms": String(intervalMs),
                            ]
                        )
                    }
                }
            }
            lastBeat = now
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        StartupTimer.log("MainThreadMonitor started (interval=\(intervalMs)ms)")
    }

    static func stop() {
        timer?.invalidate()
        timer = nil
    }
}
#endif

enum PerfTrace {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "NutritionCoachApp"
    private static let logger = Logger(subsystem: subsystem, category: "Performance")
    private static let signposter = OSSignposter(logger: logger)

    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name)
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    static func emit(_ name: StaticString) {
        signposter.emitEvent(name)
    }
}

@MainActor
final class LaunchReadinessState: ObservableObject {
    @Published private(set) var chatReady = false
    @Published private(set) var historyReady = false
    @Published private(set) var mealsReady = false
    @Published private(set) var profileReady = false
    @Published private(set) var didTimeout = false
    @Published private(set) var isLaunchShellVisible = true

    private let timeoutNanoseconds: UInt64
    private var hasStarted = false
    private var hasCompleted = false
    private var timeoutTask: Task<Void, Never>?

    init(timeoutNanoseconds: UInt64 = 20_000_000_000) {
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    deinit {
        timeoutTask?.cancel()
    }

    var shouldPreloadPanels: Bool {
        isLaunchShellVisible
    }

    func reset() {
        timeoutTask?.cancel()
        timeoutTask = nil
        chatReady = false
        historyReady = false
        mealsReady = false
        profileReady = false
        didTimeout = false
        isLaunchShellVisible = true
        hasStarted = false
        hasCompleted = false
    }

    func beginIfNeeded() {
        guard !hasStarted, !hasCompleted else { return }
        hasStarted = true
        // Chat is now a lazy panel; auto-mark these gates so they don't block the launch shell.
        // mealsReady and profileReady remain the real gates.
        chatReady = true
        historyReady = true
        StartupTimer.log("LaunchShell started (chat+history auto-marked ready)")
        timeoutTask = Task { [timeoutNanoseconds] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            await MainActor.run {
                guard self.hasStarted, !self.hasCompleted else { return }
                self.didTimeout = true
                StartupTimer.log("LaunchShell timed out; pending=\(self.pendingGatesDescription)")
                self.finishShell()
            }
        }
    }

    func markChatReady() {
        markReady(flag: \.chatReady, label: "chat")
    }

    func markHistoryReady() {
        markReady(flag: \.historyReady, label: "history")
    }

    func markMealsReady() {
        markReady(flag: \.mealsReady, label: "meals")
    }

    func markProfileReady() {
        markReady(flag: \.profileReady, label: "profile")
    }

    private func markReady(flag: ReferenceWritableKeyPath<LaunchReadinessState, Bool>, label: String) {
        guard !self[keyPath: flag], !hasCompleted else { return }
        self[keyPath: flag] = true
        StartupTimer.log("LaunchShell ready → \(label)")
        finishIfReady()
    }

    private func finishShell() {
        guard !hasCompleted else { return }
        hasCompleted = true
        timeoutTask?.cancel()
        timeoutTask = nil
        StartupTimer.log("LaunchShell dismissing (timeout=\(didTimeout), pending=\(pendingGatesDescription))")
        withAnimation(.easeOut(duration: 0.2)) {
            isLaunchShellVisible = false
        }
    }

    private func finishIfReady() {
        guard isLaunchShellVisible else { return }
        guard chatReady, historyReady, mealsReady, profileReady else { return }
        StartupTimer.log("LaunchShell all gates ready")
        finishShell()
    }

    private var pendingGatesDescription: String {
        var pending: [String] = []
        if !chatReady { pending.append("chat") }
        if !historyReady { pending.append("history") }
        if !mealsReady { pending.append("meals") }
        if !profileReady { pending.append("profile") }
        return pending.isEmpty ? "none" : pending.joined(separator: ",")
    }
}

@main
struct NutritionCoachApp: App {
    @State private var isOnboarding = !Config.hasCompletedOnboarding
    @State private var didBootstrap = false
    @State private var launchFailureMessage: String?
    @State private var bootstrapTask: Task<Void, Never>?
    @StateObject private var launchReadiness = LaunchReadinessState()

    init() {
        FirebaseApp.configure()
        Crashlytics.crashlytics().setUserID(Config.userID)
        StartupTimer.log("App.init() entered")
        #if DEBUG
        // Observe iOS scene/application lifecycle to diagnose startup timing gaps.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didFinishLaunchingNotification,
            object: nil, queue: .main
        ) { _ in StartupTimer.log("📱 UIApplication.didFinishLaunching") }
        NotificationCenter.default.addObserver(
            forName: UIScene.willConnectNotification,
            object: nil, queue: .main
        ) { _ in StartupTimer.log("📱 UIScene.willConnect") }
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil, queue: .main
        ) { _ in StartupTimer.log("📱 UIScene.didActivate") }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in StartupTimer.log("📱 UIApplication.didBecomeActive") }
        #endif
        _launchFailureMessage = State(initialValue: Self.attemptDatabaseSetup())
        StartupTimer.log("App.init() done")
    }

    var body: some Scene {
        let _ = StartupTimer.log("NutritionCoachApp.body evaluated")
        WindowGroup {
            Group {
                if let launchFailureMessage {
                    LaunchFailureView(
                        message: launchFailureMessage,
                        onRetry: retryLaunchSetup,
                        onReset: resetLocalData
                    )
                } else if isOnboarding {
                    OnboardingView {
                        isOnboarding = false
                    }
                } else {
                    ZStack {
                        FoodLogRootView(launchReadiness: launchReadiness)
                            .allowsHitTesting(!launchReadiness.isLaunchShellVisible)

                        if launchReadiness.isLaunchShellVisible {
                            LaunchShellView()
                                .transition(.opacity)
                        }
                    }
                }
            }
            .onAppear {
                scheduleDeferredBootstrapIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                scheduleDeferredBootstrapIfNeeded()
            }
        }
    }

    private static func attemptDatabaseSetup() -> String? {
        let state = PerfTrace.begin("AppDBSetup")
        let t = StartupTimer.mark("AppDatabase.setup()")
        do {
            try AppDatabase.shared.setup()
            StartupTimer.end("AppDatabase.setup()", since: t)
            PerfTrace.end("AppDBSetup", state)
            return nil
        } catch {
            StartupTimer.end("AppDatabase.setup() FAILED", since: t)
            PerfTrace.end("AppDBSetup", state)
            Task {
                await BackendService.sendClientEvent(
                    .appLaunchSetupFailed,
                    metadata: ["error": String(describing: error)]
                )
            }
            return "We couldn't open the local database. You can retry or reset local app data."
        }
    }

    private func retryLaunchSetup() {
        bootstrapTask?.cancel()
        bootstrapTask = nil
        launchFailureMessage = Self.attemptDatabaseSetup()
        if launchFailureMessage == nil {
            isOnboarding = !Config.hasCompletedOnboarding
            didBootstrap = false
            launchReadiness.reset()
        }
    }

    private func resetLocalData() {
        do {
            bootstrapTask?.cancel()
            bootstrapTask = nil
            try AppDatabase.resetPersistentStore()
            UserDataService.resetLocalFiles()
            NotificationService.cancelAll()
            Config.hasCompletedOnboarding = false
            didBootstrap = false
            isOnboarding = true
            launchReadiness.reset()
            launchFailureMessage = Self.attemptDatabaseSetup()
            Task {
                await BackendService.sendClientEvent(.appLaunchResetPerformed)
            }
        } catch {
            launchFailureMessage = "Local reset failed. \(error.localizedDescription)"
        }
    }

    private func scheduleDeferredBootstrapIfNeeded() {
        guard launchFailureMessage == nil else { return }
        guard !didBootstrap else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        didBootstrap = true
        PerfTrace.emit("AppBootstrapScheduled")
        StartupTimer.log("AppBootstrap scheduled after app became active")
        bootstrapTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            StartupTimer.log("AppBootstrap detached work starting")
            await Task.detached(priority: .utility) {
                AppDatabase.shared.migrateWeightFile()
                UserDataService.seedDefaultTargets()
                AppDatabase.pruneConversationLogIfNeeded()
            }.value
            StartupTimer.log("AppBootstrap detached work finished")
        }
    }
}

// MARK: - Keyboard pre-warmer
// Triggers becomeFirstResponder + resignFirstResponder synchronously in didMoveToWindow
// so the keyboard daemon (out-of-process on iOS 17+) starts up during the loading screen
// rather than on the user's first tap. Both calls are in the same synchronous block so
// the keyboard never actually appears on screen.
private final class _KeyboardPrewarmView: UIView {
    private var hasWarmed = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !hasWarmed, let window else { return }
        hasWarmed = true
        // Warm UITextView — SwiftUI's multiline TextField(axis:) is backed by UITextView,
        // so this hits the same keyboard cache path as the actual composer input.
        let tv = UITextView(frame: .zero)
        window.addSubview(tv)
        let fired = tv.becomeFirstResponder()
        tv.resignFirstResponder()
        tv.removeFromSuperview()
        StartupTimer.log("Keyboard pre-warm triggered (becomeFirstResponder=\(fired))")
    }
}

private struct KeyboardPrewarmView: UIViewRepresentable {
    func makeUIView(context: Context) -> _KeyboardPrewarmView { _KeyboardPrewarmView() }
    func updateUIView(_ uiView: _KeyboardPrewarmView, context: Context) {}
}

private struct LaunchShellView: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            KeyboardPrewarmView()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

            VStack(spacing: 16) {
                Text("Nutrition Chat")
                    .font(.title2.bold())
                ProgressView()
                    .controlSize(.large)
                Text("Getting everything ready…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
        }
    }
}

private struct LaunchFailureView: View {
    let message: String
    let onRetry: () -> Void
    let onReset: () -> Void

    @State private var showResetConfirmation = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            Text("App Startup Failed")
                .font(.title3.bold())
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Retry", action: onRetry)
                .buttonStyle(.borderedProminent)
            Button("Reset Local Data") {
                showResetConfirmation = true
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .alert("Reset local data?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive, action: onReset)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the local database, saved logs, profile files, and reminder schedule on this device.")
        }
    }
}
