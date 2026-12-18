import Foundation
import GRDB
import SwiftUI
import Combine

extension Notification.Name {
    static let foodLogDidChange = Notification.Name("foodLogDidChange")
}

// Clamp and sanitize nutrition values; non-isolated so it can be used from background tasks.
private func clampNutrition(_ value: Double?) -> Double {
    guard let v = value, v.isFinite else { return 0 }
    return min(max(v, 0), 5000)
}

private func shouldPreparseStartupMarkdown(role: String, text: String, isPreview: Bool) -> Bool {
    guard role == "assistant", !isPreview else { return false }
    guard text.count <= 600 else { return false }
    guard !text.contains("TOOL:") && !text.contains("[USER]") && !text.contains("[ASSISTANT]") else { return false }
    return text.contains("**") || text.contains("`") || text.contains("[") || text.contains("* ") || text.contains("1.")
}

private func singularizedUnit(_ unit: String) -> String {
    let trimmed = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch trimmed {
    case "peppers": return "pepper"
    case "eggs": return "egg"
    case "bananas": return "banana"
    case "apples": return "apple"
    case "bottles": return "bottle"
    case "cans": return "can"
    case "slices": return "slice"
    case "strips": return "strip"
    case "scoops": return "scoop"
    case "patties": return "patty"
    case "cups": return "cup"
    case "ounces": return "ounce"
    case "tablespoons": return "tablespoon"
    case "teaspoons": return "teaspoon"
    case "servings": return "serving"
    case "bars": return "bar"
    case "pieces": return "piece"
    default: return trimmed
    }
}

private enum RecentSummaryStyle {
    case detailed
    case compactForLogging
}

private enum CorrectionIntent: String {
    case none = "none"
    case quantityCorrection = "quantity_correction"
    case recipeScaleCorrection = "recipe_scale_correction"
    case mealReplacement = "meal_replacement"
}

private struct ToolCallNormalizationResult {
    let toolCalls: [LLMToolCall]
    let correctionIntent: CorrectionIntent
    let suppressedDuplicateMutatingCalls: Int
    let suppressedReplaceMealCalls: Int
}

private struct StartupHydrationPayload: Sendable {
    let history: [ConversationDisplayMessage]
    let lastLogIds: [Int64]
    let markdownCandidateLengths: [Int]
}

struct ChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: String   // "user" | "assistant" | "system"
    var text: String
    let imageData: Data?
    var timestamp: Date
    var dbMessageID: Int64?
    var isPreview: Bool
    var canLoadFullContent: Bool
    var allowsMarkdownParsing: Bool
    /// Optional cached markdown for assistant messages.
    /// Startup hydration now renders plain text first and enables markdown later when idle.
    var parsedMarkdown: AttributedString?

    init(
        id: UUID = UUID(),
        role: String,
        text: String,
        imageData: Data? = nil,
        timestamp: Date = Date(),
        dbMessageID: Int64? = nil,
        isPreview: Bool = false,
        canLoadFullContent: Bool = false,
        allowsMarkdownParsing: Bool = true,
        parsedMarkdown: AttributedString? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.imageData = imageData
        self.timestamp = timestamp
        self.dbMessageID = dbMessageID
        self.isPreview = isPreview
        self.canLoadFullContent = canLoadFullContent
        self.allowsMarkdownParsing = allowsMarkdownParsing
        self.parsedMarkdown = parsedMarkdown
    }

    // Exclude parsedMarkdown from equality — it's a derived value of text.
    // Including it would cause spurious re-renders when parsedMarkdown populates.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id &&
        lhs.role == rhs.role &&
        lhs.text == rhs.text &&
        lhs.imageData == rhs.imageData &&
        lhs.timestamp == rhs.timestamp &&
        lhs.dbMessageID == rhs.dbMessageID &&
        lhs.isPreview == rhs.isPreview &&
        lhs.canLoadFullContent == rhs.canLoadFullContent &&
        lhs.allowsMarkdownParsing == rhs.allowsMarkdownParsing
    }
}

@MainActor
class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isLoading = false
    @Published private(set) var hasHydratedStartupHistory = false
    @Published private(set) var isHydratingStartupHistory = false
    @Published private(set) var hasPendingPreviewUpgrades = false
    @Published private(set) var hasPendingMarkdownUpgrades = false

    @Published var lastSendFailed = false
    @Published var pendingPhotoData: Data?
    private var lastLogIds: [Int64] = []
    let db: AppDatabase
    private let maxHistory = 10
    private var lastFailedText = ""
    private var lastFailedImage: Data?
    private var isRetrying = false
    private var logCache: [String: [FoodLog]] = [:]
    private var handledQueryKeys: Set<String> = []
    private let startupHistoryLimit = 8
    private let shouldLoadStartupHistory: Bool
    private var didStartStartupHydration = false
    private var isUpgradingPreviewMessages = false
    private static let dedupedMutatingToolNames: Set<String> = [
        "manage_recipe",
        "log_food",
        "replace_meal",
        "delete_food",
        "correct_nutrition",
        "reset_day",
    ]

    // Run DB work off the main actor to avoid UI stalls.
    private func dbRead<T>(_ block: @escaping () throws -> T) async -> T? {
        await Task.detached(priority: .userInitiated) {
            do { return try block() }
            catch { print("[DB] read error: \(error)"); return nil }
        }.value
    }

    private func dbWrite<T>(_ block: @escaping () throws -> T) async -> T? {
        await Task.detached(priority: .userInitiated) {
            do { return try block() }
            catch { print("[DB] write error: \(error)"); return nil }
        }.value
    }

    private static func loadStartupHydrationPayload(
        database: AppDatabase,
        limit: Int
    ) async -> StartupHydrationPayload {
        await Task.detached(priority: .userInitiated) {
            let history = (try? database.getRecentDisplayMessages(limit: limit)) ?? []
            let lastLogIds = (try? database.getLastLogIds()) ?? []
            let markdownCandidateLengths = history.compactMap { row -> Int? in
                shouldPreparseStartupMarkdown(role: row.role, text: row.text, isPreview: row.isPreview) ? row.text.count : nil
            }
            return StartupHydrationPayload(
                history: history,
                lastLogIds: lastLogIds,
                markdownCandidateLengths: markdownCandidateLengths
            )
        }.value
    }

    @discardableResult
    private func appendLocalMessage(role: String, text: String, imageData: Data? = nil) -> UUID {
        if role == "assistant" {
            print("\n══════════════════════════════")
            print("[ASSISTANT] \(text.isEmpty ? "[no text]" : text)")
            print("══════════════════════════════")
        }
        let message = ChatMessage(role: role, text: text, imageData: imageData)
        messages.append(message)
        if messages.count > 100 {
            messages = Array(messages.suffix(100))
        }
        refreshPendingPreviewUpgrades()
        return message.id
    }

    private func appendAssistantMessage(_ text: String) {
        _ = appendLocalMessage(role: "assistant", text: text)
    }

    private func persistMessage(localID: UUID, role: String, text: String, actionType: String? = nil) async {
        guard let saved = await dbWrite({ try self.db.saveMessage(role: role, content: text, actionType: actionType) }) else {
            return
        }
        if let index = messages.firstIndex(where: { $0.id == localID }) {
            messages[index].dbMessageID = saved.id
            messages[index].timestamp = saved.createdAt
        }
    }

    private func persistAssistantMessages(startingAt startIndex: Int, actionType: String? = nil) async {
        guard startIndex < messages.count else { return }
        for index in startIndex..<messages.count {
            guard messages[index].role == "assistant", messages[index].dbMessageID == nil else { continue }
            let localID = messages[index].id
            let text = messages[index].text
            await persistMessage(localID: localID, role: "assistant", text: text, actionType: actionType)
        }
    }

    init(db: AppDatabase = AppDatabase.shared, loadHistory: Bool = true) {
        self.db = db
        self.shouldLoadStartupHistory = loadHistory
        messages = []
        hasHydratedStartupHistory = !loadHistory
    }

    private func refreshPendingPreviewUpgrades() {
        hasPendingPreviewUpgrades = messages.contains {
            $0.isPreview && $0.canLoadFullContent && $0.dbMessageID != nil
        }
        hasPendingMarkdownUpgrades = messages.contains {
            !$0.allowsMarkdownParsing &&
            shouldPreparseStartupMarkdown(role: $0.role, text: $0.text, isPreview: $0.isPreview)
        }
    }

    func hydrateStartupHistoryIfNeeded() async {
        StartupTimer.log("hydrateStartupHistoryIfNeeded called")
        guard shouldLoadStartupHistory else {
            StartupTimer.log("hydration skipped (loadHistory=false)")
            if lastLogIds.isEmpty {
                let t = StartupTimer.mark("getLastLogIds (no-history path)")
                let payload = await Self.loadStartupHydrationPayload(database: db, limit: 0)
                lastLogIds = payload.lastLogIds
                StartupTimer.end("getLastLogIds (no-history path)", since: t)
            }
            hasHydratedStartupHistory = true
            refreshPendingPreviewUpgrades()
            return
        }
        guard !didStartStartupHydration else { return }
        didStartStartupHydration = true
        isHydratingStartupHistory = true

        let state = PerfTrace.begin("ChatHistoryHydration")
        let tPayload = StartupTimer.mark("loadStartupHydrationPayload")
        let payload = await Self.loadStartupHydrationPayload(database: db, limit: startupHistoryLimit)
        StartupTimer.end(
            "loadStartupHydrationPayload (history=\(payload.history.count), ids=\(payload.lastLogIds.count))",
            since: tPayload
        )

        let totalMarkdownChars = payload.markdownCandidateLengths.reduce(0, +)
        StartupTimer.log(
            "deferredMarkdown candidates=\(payload.markdownCandidateLengths.count)/\(payload.history.count) totalChars=\(totalMarkdownChars) lengths=\(payload.markdownCandidateLengths)"
        )

        let hydratedMessages = payload.history.map { row in
            ChatMessage(
                role: row.role,
                text: row.text,
                timestamp: row.createdAt,
                dbMessageID: row.id,
                isPreview: row.isPreview,
                canLoadFullContent: row.canLoadFullContent,
                allowsMarkdownParsing: !shouldPreparseStartupMarkdown(role: row.role, text: row.text, isPreview: row.isPreview)
            )
        }

        StartupTimer.log("applyHydratedMessages existing=\(messages.count) incoming=\(hydratedMessages.count)")
        if messages.isEmpty {
            messages = hydratedMessages
        } else if !hydratedMessages.isEmpty {
            messages = hydratedMessages + messages
        }
        StartupTimer.log("applyHydratedMessages total=\(messages.count)")
        lastLogIds = payload.lastLogIds
        isHydratingStartupHistory = false
        hasHydratedStartupHistory = true
        refreshPendingPreviewUpgrades()
        StartupTimer.log("hydration complete, \(messages.count) messages total")
        PerfTrace.end("ChatHistoryHydration", state)
    }

    func enableHydratedMarkdownParsingIfNeeded() {
        StartupTimer.log("enableHydratedMarkdownParsingIfNeeded called")
        var enabledCount = 0
        for index in messages.indices {
            guard !messages[index].allowsMarkdownParsing,
                  shouldPreparseStartupMarkdown(
                    role: messages[index].role,
                    text: messages[index].text,
                    isPreview: messages[index].isPreview
                  ) else { continue }
            messages[index].allowsMarkdownParsing = true
            enabledCount += 1
        }
        if enabledCount > 0 {
            StartupTimer.log("enabled deferred markdown parsing for \(enabledCount) messages")
        }
        refreshPendingPreviewUpgrades()
    }

    func upgradeHydratedPreviewMessagesIfNeeded() async {
        StartupTimer.log("upgradeHydratedPreviewMessagesIfNeeded called")
        guard hasHydratedStartupHistory, !isUpgradingPreviewMessages else { return }
        let previewIDs = messages.compactMap { message -> Int64? in
            guard message.isPreview, message.canLoadFullContent else { return nil }
            return message.dbMessageID
        }
        guard !previewIDs.isEmpty else {
            refreshPendingPreviewUpgrades()
            return
        }

        isUpgradingPreviewMessages = true
        defer {
            isUpgradingPreviewMessages = false
            refreshPendingPreviewUpgrades()
        }

        let database = db
        let fullMessages = await dbRead { try database.getConversationMessages(ids: previewIDs) } ?? []
        let byID = Dictionary(uniqueKeysWithValues: fullMessages.compactMap { row in
            row.id.map { ($0, row) }
        })

        guard !byID.isEmpty else { return }

        for index in messages.indices {
            guard messages[index].isPreview,
                  messages[index].canLoadFullContent,
                  let dbMessageID = messages[index].dbMessageID,
                  let fullMessage = byID[dbMessageID] else { continue }

            let fullText = fullMessage.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fullText.isEmpty else {
                messages[index].isPreview = false
                messages[index].canLoadFullContent = false
                continue
            }

            messages[index].text = fullText
            messages[index].timestamp = fullMessage.createdAt
            messages[index].isPreview = false
            messages[index].canLoadFullContent = false
            messages[index].allowsMarkdownParsing = true
        }
        refreshPendingPreviewUpgrades()
    }

    func send(text: String, imageData: Data? = nil) async {
        guard !isLoading, !text.isEmpty || imageData != nil else { return }
        let sendState = PerfTrace.begin("ChatSend")

        lastSendFailed = false
        lastFailedText = text
        lastFailedImage = imageData

        let userText = text.isEmpty ? "[photo]" : text
        print("\n══════════════════════════════")
        print("[USER] \(userText)\(imageData != nil ? " [+image]" : "")")
        print("══════════════════════════════")
        if !isRetrying {
            let thumbData: Data? = if let imageData { await makeThumbnail(imageData) } else { nil }
            let localID = appendLocalMessage(role: "user", text: userText, imageData: thumbData)
            await persistMessage(localID: localID, role: "user", text: userText)
        }
        isLoading = true
        defer {
            isLoading = false
            PerfTrace.end("ChatSend", sendState)
        }
        handledQueryKeys.removeAll()
        logCache.removeAll()

        let requestKind = chatRequestKind(for: text, imageData: imageData)
        let selectedToolCount = LLMService.selectedTools(for: requestKind).count
        let database = db
        let historyLimit = min(requestKind.historyLimit, maxHistory)
        let history = await dbRead { try database.getRecentModelMessages(limit: historyLimit) } ?? []
        var msgs = history.map { ["role": $0.role, "content": $0.content] }
        msgs.append(["role": "user", "content": text])

        let recentSummaryStyle: RecentSummaryStyle = requestKind.usesCompactToolSet ? .compactForLogging : .detailed
        let recentSummary = await buildRecentSummaryAsync(style: recentSummaryStyle)
        let summaries: [String]
        if requestKind.usesCompactToolSet {
            summaries = []
        } else {
            summaries = await dbRead { try database.getRecentSummaries(limit: 3).map { $0.summary } } ?? []
        }

        let requestContext = BackendRequestContext(
            turnID: UUID().uuidString,
            requestRole: .chat,
            requestKind: requestKind.telemetryValue,
            promptMode: requestKind.promptMode,
            historyCount: history.count,
            toolCountExposed: selectedToolCount,
            itemCount: nil,
            requestOutcome: nil
        )

        do {
            try await BackendRequestTracing.$current.withValue(requestContext) {
                let (naturalText, rawToolCalls) = try await LLMService.chatRespond(
                    messages: msgs,
                    recentSummary: recentSummary,
                    imageData: imageData,
                    summaries: summaries,
                    requestKind: requestKind
                )
                Self.printLogFoodToolCalls(rawToolCalls, label: "RAW")
                let normalization = normalizeToolCalls(rawToolCalls, userText: userText)
                let toolCalls = normalization.toolCalls
                Self.printLogFoodToolCalls(toolCalls, label: "NORMALIZED")

                if !toolCalls.isEmpty {
                    print("\n══════════════════════════════")
                    let toolSummary = toolCalls.map { call in
                        let argKeys = call.args.keys.sorted().joined(separator: ",")
                        return argKeys.isEmpty ? call.name : "\(call.name){\(argKeys)}"
                    }.joined(separator: ", ")
                    print("[TOOLS] \(toolSummary)")
                    print("══════════════════════════════")
                }

                if !naturalText.isEmpty {
                    let localID = appendLocalMessage(role: "assistant", text: naturalText)
                    await persistMessage(localID: localID, role: "assistant", text: naturalText, actionType: toolCalls.isEmpty ? nil : "reply")
                }

                emitCorrectionPathEvent(
                    requestKind: requestKind,
                    toolCalls: toolCalls,
                    correctionIntent: normalization.correctionIntent,
                    suppressedDuplicateMutatingCalls: normalization.suppressedDuplicateMutatingCalls,
                    suppressedReplaceMealCalls: normalization.suppressedReplaceMealCalls,
                    ambiguousTargetRefused: false
                )

                if toolCalls.isEmpty && normalization.suppressedReplaceMealCalls > 0 {
                    let msg = "I didn't change the log because the tool plan would have replaced the whole meal instead of making a surgical correction."
                    let localID = appendLocalMessage(role: "assistant", text: msg)
                    await persistMessage(localID: localID, role: "assistant", text: msg, actionType: "tool_safety")
                }

                if !toolCalls.isEmpty {
                    for tc in toolCalls {
                        let startIndex = messages.count
                        _ = await executeSingleTool(tc, userMessages: msgs, recentSummary: recentSummary)
                        await persistAssistantMessages(startingAt: startIndex, actionType: tc.name)
                    }
                }
                lastFailedImage = nil
                Task.detached { await self.maybeSummarize() }
            }
        } catch {
            lastSendFailed = true
            let userMsg: String
            switch error {
            case let llmError as LLMServiceError:
                userMsg = llmError.userMessage
            default:
                userMsg = "Something went wrong. Please try again."
            }
            let localID = appendLocalMessage(role: "assistant", text: userMsg)
            await persistMessage(localID: localID, role: "assistant", text: userMsg, actionType: "error")
            if requestKind == .foodMutation || requestKind == .foodCorrection || requestKind == .recipe {
                await BackendRequestTracing.$current.withValue(requestContext.withOutcome("error")) {
                    await BackendService.sendClientEvent(
                        .foodPipelineError,
                        metadata: ["stage": "coach_send", "error": String(describing: error)]
                    )
                }
            }
            debugLog("send() error: \(error)")
        }
    }

    func retry() async {
        guard lastSendFailed else { return }
        if !messages.isEmpty { messages.removeLast() }
        isRetrying = true
        defer { isRetrying = false }
        await send(text: lastFailedText, imageData: lastFailedImage)
    }

    // MARK: - Single Tool Execution

    @discardableResult
    private func executeSingleTool(_ tc: LLMToolCall, userMessages: [[String: Any]], recentSummary: String) async -> String {
        let args = tc.args
        if tc.name == "log_food" {
            print("[LOG_FOOD EXECUTE] \(Self.canonicalSignature(for: args))")
        } else if tc.name == "manage_cache", (args["action"] as? String) == "update" {
            print("[MANAGE_CACHE UPDATE] \(Self.canonicalSignature(for: args))")
        }
        switch tc.name {

        case "log_food":
            let items = args["items"] as? [[String: Any]] ?? []
            if let err = validateItems(items) {
                appendAssistantMessage(err)
                return err
            }
            guard !items.isEmpty else { return "" }
            let mealTime = args["meal_time"] as? String
            let parentName = args["parent_name"] as? String
            let logDate = args["date"] as? String
            if let logDate, !validateDate(logDate) { return "Invalid date format." }
            let rawText = (userMessages.last?["content"] as? String) ?? ""
            let (ids, logReply) = await doLog(items: items, rawText: rawText, mealTime: mealTime, date: logDate, parentName: parentName)
            lastLogIds = ids
            return logReply

        case "replace_meal":
            let mealTime = args["meal_time"] as? String
            let dateStr = args["date"] as? String
            if let dateStr, !validateDate(dateStr) {
                let msg = "Invalid date format. Use YYYY-MM-DD."
                appendAssistantMessage(msg)
                return msg
            }
            guard let mealTime, !mealTime.isEmpty else {
                let msg = "I couldn't replace that meal because the meal slot wasn't specified."
                appendAssistantMessage(msg)
                return msg
            }
            let targetDate = dateStr ?? AppDatabase.todayString()
            let items = args["items"] as? [[String: Any]] ?? []
            if let err = validateItems(items) {
                appendAssistantMessage(err)
                return err
            }
            if !items.isEmpty {
                let parentName = args["parent_name"] as? String
                let rawText = (userMessages.last?["content"] as? String) ?? ""
                do {
                    let current = BackendRequestTracing.current?.withItemCount(items.count)
                    let batch: ResolvedMealBatch
                    if let current {
                        batch = try await BackendRequestTracing.$current.withValue(current) {
                            try await self.resolveMealItems(items: items, rawText: rawText)
                        }
                    } else {
                        batch = try await resolveMealItems(items: items, rawText: rawText)
                    }
                    let resolvedItems = batch.items
                    var metrics = batch.metrics
                    metrics.loggedItemCount = resolvedItems.count
                    let entryDrafts = makeEntryDrafts(
                        from: resolvedItems,
                        rawText: rawText,
                        mealTime: mealTime,
                        date: dateStr
                    )
                    let ids = try db.replaceMealAtomically(
                        date: targetDate,
                        mealTime: mealTime,
                        entries: entryDrafts,
                        parentName: parentName
                    )
                    lastLogIds = ids
                    invalidateLogs(date: dateStr)
                    notifyFoodLogDidChange()
                    let logReply = makeLogReply(
                        from: resolvedItems,
                        parentName: parentName,
                        date: dateStr
                    )
                    appendAssistantMessage(logReply)
                    emitFoodPipelineSummaryEvent(mealTime: mealTime, metrics: metrics)
                    return logReply
                } catch {
                    let msg = "I couldn't replace that meal, so I left the original meal unchanged."
                    appendAssistantMessage(msg)
                    emitFoodPipelineErrorEvent(mealTime: mealTime, itemCount: items.count, stage: "replace_meal", error: error)
                    Task {
                        await BackendService.sendClientEvent(
                            .correctionFailed,
                            metadata: ["error": String(describing: error), "tool": "replace_meal"]
                        )
                    }
                    return msg
                }
            }
            return ""

        case "reset_day":
            try? db.clearToday()
            lastLogIds = []
            notifyFoodLogDidChange()
            let meals = args["meals"] as? [[String: Any]] ?? []
            var allIds: [Int64] = []
            var lastReply = ""
            let rawText = (userMessages.last?["content"] as? String) ?? ""
            for meal in meals {
                let mealTime = meal["meal_time"] as? String
                let parentName = meal["parent_name"] as? String
                let items = meal["items"] as? [[String: Any]] ?? []
            if let err = validateItems(items) {
                appendAssistantMessage(err)
                return err
            }
                if !items.isEmpty {
                    let (ids, reply) = await doLog(items: items, rawText: rawText, mealTime: mealTime, parentName: parentName)
                    allIds.append(contentsOf: ids)
                    lastReply = reply
                }
            }
            lastLogIds = allIds
            return lastReply

        case "delete_food":
            let rawTargetItems = args["items"] as? [[String: Any]] ?? []
            let userText = (userMessages.last?["content"] as? String) ?? ""
            let deleteDate = args["date"] as? String
            if let deleteDate, !validateDate(deleteDate) {
                let msg = "Invalid date format. Use YYYY-MM-DD."
                appendAssistantMessage(msg)
                return msg
            }
            let targetItems = Self.normalizedDeleteItems(rawTargetItems, userText: userText)
            if Self.isCorrectionLikeFoodRequest(userText), targetItems.isEmpty {
                let msg = "I couldn't safely identify the exact item to change, so I left the log unchanged."
                appendAssistantMessage(msg)
                emitCorrectionPathEvent(
                    requestKind: .foodCorrection,
                    toolCalls: [tc],
                    correctionIntent: Self.correctionIntent(for: userText),
                    suppressedDuplicateMutatingCalls: 0,
                    suppressedReplaceMealCalls: 0,
                    ambiguousTargetRefused: true
                )
                return msg
            }
            let resolvedDeleteTargets = resolveCorrectionDeleteItems(targetItems, userText: userText, date: deleteDate)
            if let refusalMessage = resolvedDeleteTargets.refusalMessage {
                appendAssistantMessage(refusalMessage)
                emitCorrectionPathEvent(
                    requestKind: .foodCorrection,
                    toolCalls: [tc],
                    correctionIntent: Self.correctionIntent(for: userText),
                    suppressedDuplicateMutatingCalls: 0,
                    suppressedReplaceMealCalls: 0,
                    ambiguousTargetRefused: true
                )
                return refusalMessage
            }
            let deleteMsg: String
            if !resolvedDeleteTargets.items.isEmpty {
                if resolvedDeleteTargets.items.contains(where: { ($0["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }) {
                    let msg = "Missing food name to delete."
                    appendAssistantMessage(msg)
                    return msg
                }
                let (n, names): (Int, [String])
                if let d = deleteDate {
                    (n, names) = (try? db.deleteByNames(date: d, items: resolvedDeleteTargets.items)) ?? (0, [])
                    invalidateLogs(date: d)
                } else {
                    (n, names) = (try? db.deleteTodayByNames(items: resolvedDeleteTargets.items)) ?? (0, [])
                    invalidateLogs()
                }
                if n > 0 { notifyFoodLogDidChange() }
                let logs = fetchLogs(date: deleteDate)
                if n > 0 {
                    deleteMsg = "Removed \(n) item(s): \(names.joined(separator: ", "))\n\n\(fmtTotals(logs))"
                } else {
                    let itemNames = resolvedDeleteTargets.items.compactMap { $0["name"] as? String }
                    deleteMsg = "Couldn't find items matching: \(itemNames.joined(separator: ", "))"
                }
            } else {
                let ids = lastLogIds.isEmpty ? ((try? db.getLastLogIds()) ?? []) : lastLogIds
                if !ids.isEmpty {
                    let n = (try? db.deleteLogs(ids: ids)) ?? 0
                    lastLogIds = []
                    invalidateLogs()
                    if n > 0 { notifyFoodLogDidChange() }
                    let logs = fetchLogs()
                    deleteMsg = "Removed \(n) item(s).\n\n\(fmtTotals(logs))"
                } else {
                    deleteMsg = "No recent log to remove."
                }
            }
            appendAssistantMessage(deleteMsg)
            return deleteMsg

        case "correct_nutrition":
            let userText = (userMessages.last?["content"] as? String) ?? ""
            let scope = (args["scope"] as? String) == "recent_group" ? "recent_group" : "single"
            let newCal   = (args["calories"]  as? Double) ?? (args["calories"]  as? Int).map { Double($0) }
            let protein  = (args["protein_g"] as? Double) ?? (args["protein_g"] as? Int).map { Double($0) }
            let carbs    = (args["carbs_g"]   as? Double) ?? (args["carbs_g"]   as? Int).map { Double($0) }
            let fat      = (args["fat_g"]     as? Double) ?? (args["fat_g"]     as? Int).map { Double($0) }
            let alcohol  = (args["alcohol_g"] as? Double) ?? (args["alcohol_g"] as? Int).map { Double($0) }
            let foodName = args["food_name"] as? String
            if newCal == nil && protein == nil && carbs == nil && fat == nil && alcohol == nil {
                let msg = "Nothing to correct — provide calories or macros."
                appendAssistantMessage(msg)
                return msg
            }
            let corrDate = args["date"] as? String
            if let corrDate, !validateDate(corrDate) {
                let msg = "Invalid date format. Use YYYY-MM-DD."
                appendAssistantMessage(msg)
                return msg
            }
            if scope == "single" && (foodName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                let msg = "I need an exact food_name to correct a single item. No changes made."
                appendAssistantMessage(msg)
                return msg
            }
            let corrLogs: [FoodLog]
            if let d = corrDate {
                corrLogs = fetchAllLogs(date: d)
            } else {
                corrLogs = fetchLogs()
            }
            var corrTargetIds: [Int64]
            if scope == "single" {
                let fn = foodName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pool = corrLogs
                let matchedLogs = pool.filter { Self.normalizedFoodName($0.foodName) == Self.normalizedFoodName(fn) }
                if matchedLogs.isEmpty {
                    let dateText = corrDate.map { " on \($0)" } ?? ""
                    let msg = "Couldn't find an exact item named \"\(fn)\"\(dateText). No changes made."
                    appendAssistantMessage(msg)
                    return msg
                }
                if matchedLogs.count > 1 {
                    let dateText = corrDate.map { " on \($0)" } ?? ""
                    let msg = "I found multiple items named \"\(fn)\"\(dateText). No changes made."
                    appendAssistantMessage(msg)
                    return msg
                }
                corrTargetIds = matchedLogs.compactMap(\.id)
            } else {
                corrTargetIds = lastLogIds
                if corrTargetIds.isEmpty, let lastMeal = corrLogs.last?.mealTime {
                    corrTargetIds = corrLogs.filter { $0.mealTime == lastMeal }.compactMap { $0.id }
                }
            }
            guard !corrTargetIds.isEmpty else {
                let msg = "No recent log to correct."
                appendAssistantMessage(msg)
                return msg
            }
            var corrResultMsg: String
            let affectedBeforeUpdate = (try? db.getLogs(ids: corrTargetIds)) ?? []
            do {
                if let cal = newCal {
                    let correctedCalories = cal
                    let matchedLogs = corrLogs.filter { corrTargetIds.contains($0.id ?? -1) }
                    let uniqueNames = Set(matchedLogs.map { $0.foodName.lowercased() })
                    if corrTargetIds.count > 1 && uniqueNames.count == 1 {
                        for id in corrTargetIds {
                            try db.correctLastLog(ids: [id], newCalories: correctedCalories)
                        }
                        corrResultMsg = "Updated \(corrTargetIds.count) items to \(Int(correctedCalories)) kcal each."
                    } else {
                        try db.correctLastLog(ids: corrTargetIds, newCalories: correctedCalories)
                        corrResultMsg = "Updated to \(Int(correctedCalories)) kcal."
                    }
                } else if protein != nil || carbs != nil || fat != nil || alcohol != nil {
                    try db.setLogMacros(ids: corrTargetIds, protein: protein, carbs: carbs, fat: fat, alcohol: alcohol)
                    corrResultMsg = "Updated macros."
                } else {
                    return ""
                }
            } catch {
                let msg = "I couldn't update those nutrition entries. Please try again."
                appendAssistantMessage(msg)
                Task {
                    await BackendService.sendClientEvent(
                        .correctionFailed,
                        metadata: ["error": String(describing: error)]
                    )
                }
                return msg
            }
            recomputeParentsIfNeeded(from: affectedBeforeUpdate)
            invalidateLogs(date: corrDate)
            notifyFoodLogDidChange()
            // Cache-on-correct: persist corrected nutrition for single named item
            if let fn = foodName, !fn.isEmpty {
                let updatedLogs: [FoodLog]
                if let d = corrDate {
                    updatedLogs = fetchAllLogs(date: d)
                } else {
                    updatedLogs = fetchAllLogs(date: AppDatabase.todayString())
                }
                let correctedItems = updatedLogs.filter { corrTargetIds.contains($0.id ?? -1) && !$0.foodName.lowercased().isEmpty }
                for item in correctedItems {
                    let parts = (item.quantityStr ?? "1 serving").components(separatedBy: .whitespaces)
                    let qty = Double(parts.first ?? "") ?? 1.0
                    let unit = parts.count > 1 ? parts[1...].joined(separator: " ") : "serving"
                    let correctedNutrition: NutritionDict = [
                        "calories":    item.calories   ?? 0,
                        "protein_g":   item.proteinG   ?? 0,
                        "carbs_g":     item.carbsG     ?? 0,
                        "fat_g":       item.fatG       ?? 0,
                        "alcohol_g":   item.alcoholG   ?? 0,
                        "fiber_g":     item.fiberG     ?? 0,
                        "sodium_mg":   item.sodiumMg   ?? 0,
                        "caffeine_mg": item.caffeineMg ?? 0,
                    ]
                    try? db.saveNutritionCache(foodName: item.foodName, quantity: qty, unit: unit, nutrition: correctedNutrition, source: NutritionSource.label.rawValue)
                }
            }
            let corrFinalLogs = corrDate != nil ? fetchLogs(date: corrDate!) : fetchLogs()
            let corrMsg = "\(corrResultMsg)\n\n\(fmtTotals(corrFinalLogs))"
            appendAssistantMessage(corrMsg)
            return corrMsg

        case "set_targets":
            let rawTargets = args["targets"] as? [String: [Any]] ?? [:]
            let targets = rawTargets.compactMapValues { arr -> [Int]? in
                let ints = arr.compactMap { n -> Int? in
                    if let d = n as? Double { return Int(d) }
                    if let i = n as? Int { return i }
                    return nil
                }
                return ints.isEmpty ? nil : ints
            }
            UserDataService.setTargets(targets)
            return "[set_targets]"

        case "update_profile":
            let fields = (args["fields"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
            UserDataService.updateProfile(fields)
            return "[update_profile]"

        case "query_data":
            let qType = args["type"] as? String ?? ""
            let qDate = args["date"] as? String ?? ""
            let qDays = (args["days"] as? Int).map { String($0) } ?? ""
            let key = "\(qType)|\(qDate)|\(qDays)"
            if handledQueryKeys.contains(key) {
                return ""
            }
            handledQueryKeys.insert(key)
            let data = executeQuery(params: args)
            let augmented = userMessages + [
                ["role": "assistant", "content": "Let me look that up."],
                ["role": "user", "content": "Here is the data:\n\(data)"],
            ]
            if let (response, rawFollowUpCalls) = try? await LLMService.chatRespond(messages: augmented, recentSummary: recentSummary) {
                let clean = response.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { appendAssistantMessage(clean) }
                let followUpCalls = normalizeToolCalls(rawFollowUpCalls, userText: userMessages.last?["content"] as? String ?? "").toolCalls
                for ftc in followUpCalls.prefix(3) where ftc.name != "query_data" {
                    await executeSingleTool(ftc, userMessages: augmented, recentSummary: recentSummary)
                }
                return clean
            }
            return "[query]"

        case "log_workout":
            let desc = args["description"] as? String ?? ""
            guard !desc.isEmpty else { return "" }
            let duration = args["duration_min"] as? Int
            let burned = args["calories_burned"] as? Int
            let workoutDate = args["date"] as? String ?? AppDatabase.todayString()
            try? db.saveWorkout(description: desc, durationMin: duration, caloriesBurned: burned, date: workoutDate)
            var parts = ["Logged: \(desc)"]
            if let d = duration { parts.append("\(d) min") }
            if let b = burned { parts.append("~\(b) kcal burned") }
            let workoutMsg = parts.joined(separator: " — ")
            appendAssistantMessage(workoutMsg)
            return workoutMsg

        case "log_weight":
            let weight = (args["weight_lb"] as? Double) ?? (args["weight_lb"] as? Int).map { Double($0) }
            if let w = weight {
                UserDataService.logWeight(w)
                let weightMsg = "Logged \(String(format: "%.1f", w)) lbs."
                appendAssistantMessage(weightMsg)
                return weightMsg
            }
            return ""

        case "update_routine":
            let instruction = args["instruction"] as? String ?? ""
            guard !instruction.isEmpty else { return "" }
            let current = UserDataService.readRoutine()
            do {
                let updated = try await LLMService.rewriteRoutine(current: current, instruction: instruction)
                UserDataService.writeRoutine(updated)
                appendAssistantMessage("Routine updated!")
                return "Routine updated!"
            } catch {
                let msg = "I couldn't update your routine right now. Please try again."
                appendAssistantMessage(msg)
                Task {
                    await BackendService.sendClientEvent(
                        .updateRoutineFailed,
                        metadata: ["error": String(describing: error)]
                    )
                }
                return msg
            }

        case "manage_recipe":
            let action = args["action"] as? String ?? ""
            let name = args["name"] as? String ?? ""
            guard !name.isEmpty else { return "" }

            switch action {
            case "save":
                let notes = args["notes"] as? String
                let items: [[String: Any]]
                if let provided = args["items"] as? [[String: Any]], !provided.isEmpty {
                    items = provided
                } else {
                    let todayLogs = fetchLogs()
                    let compositeParentIds = lastLogIds.isEmpty ? [] : todayLogs
                        .filter { lastLogIds.contains($0.id ?? -1) && $0.source == NutritionSource.composite.rawValue }
                        .compactMap { $0.id }
                    if !compositeParentIds.isEmpty {
                        var compositeItems: [[String: Any]] = []
                        for parentId in compositeParentIds {
                            guard let recipeItems = db.recipeItems(forCompositeParentId: parentId) else { continue }
                            compositeItems.append(contentsOf: recipeItems)
                        }
                        items = compositeItems
                    } else {
                        let pool: [FoodLog]
                        if lastLogIds.isEmpty {
                            pool = todayLogs.filter {
                                $0.mealTime == todayLogs.last?.mealTime &&
                                $0.parentId == nil &&
                                $0.source != NutritionSource.composite.rawValue
                            }
                        } else {
                            pool = todayLogs.filter { lastLogIds.contains($0.id ?? -1) }
                        }
                        items = pool.map { log -> [String: Any] in
                            let parts = (log.quantityStr ?? "").components(separatedBy: .whitespaces)
                            let qty = Double(parts.first ?? "") ?? 1.0
                            let unit = parts.count > 1 ? parts[1...].joined(separator: " ") : "serving"
                            var item: [String: Any] = ["name": log.foodName, "quantity": qty, "unit": unit]
                            if let p = log.proteinG  { item["protein_g"]   = p }
                            if let c = log.carbsG    { item["carbs_g"]     = c }
                            if let f = log.fatG      { item["fat_g"]       = f }
                            if let a = log.alcoholG  { item["alcohol_g"]   = a }
                            if let fi = log.fiberG   { item["fiber_g"]     = fi }
                            if let s = log.sodiumMg  { item["sodium_mg"]   = s }
                            if let ca = log.caffeineMg { item["caffeine_mg"] = ca }
                            return item
                        }
                    }
                }
                guard !items.isEmpty else {
                    let msg = "No items to save as a recipe."
                    appendAssistantMessage(msg)
                    return msg
                }
                guard db.saveRecipe(name: name, items: items, notes: notes) else {
                    let msg = "I couldn't save that recipe right now."
                    appendAssistantMessage(msg)
                    return msg
                }
                let saveMsg = "Saved \"\(name)\" — \(items.count) ingredient(s)."
                appendAssistantMessage(saveMsg)
                return saveMsg

            case "log":
                let mealTime = args["meal_time"] as? String
                let dateStr = args["date"] as? String
                let scale = (args["scale_factor"] as? Double) ?? (args["scale_factor"] as? Int).map { Double($0) } ?? 1.0
                guard let baseItems = db.getRecipeItems(name: name), !baseItems.isEmpty else {
                    let msg = "No saved recipe found matching \"\(name)\"."
                    appendAssistantMessage(msg)
                    return msg
                }
                let scaledItems: [[String: Any]] = scale == 1.0 ? baseItems : baseItems.map { item in
                    var s = item
                    let macroKeys = ["quantity", "protein_g", "carbs_g", "fat_g", "alcohol_g", "fiber_g", "sodium_mg", "caffeine_mg"]
                    for k in macroKeys { if let v = s[k] as? Double { s[k] = v * scale } }
                    return s
                }
                let rawText = (userMessages.last?["content"] as? String) ?? ""
                let (ids, reply) = await doLog(items: scaledItems, rawText: rawText, mealTime: mealTime, date: dateStr, parentName: name)
                lastLogIds = ids
                return reply

            case "delete":
                let deleted = db.deleteRecipe(name: name)
                let msg = deleted ? "Deleted recipe \"\(name)\"." : "No saved recipe found matching \"\(name)\"."
                appendAssistantMessage(msg)
                return msg

            default:
                return ""
            }

        case "save_insight":
            if let insight = tc.args["insight"] as? String {
                UserDataService.appendInsight(insight)
            }
            return ""

        case "manage_cache":
            let action = args["action"] as? String ?? "view"
            switch action {
            case "update":
                guard let foodName = args["food_name"] as? String,
                      let quantity = (args["quantity"] as? Double) ?? (args["quantity"] as? Int).map(Double.init),
                      let unit = args["unit"] as? String,
                      let protein = (args["protein_g"] as? Double) ?? (args["protein_g"] as? Int).map(Double.init),
                      let carbs = (args["carbs_g"] as? Double) ?? (args["carbs_g"] as? Int).map(Double.init),
                      let fat = (args["fat_g"] as? Double) ?? (args["fat_g"] as? Int).map(Double.init),
                      quantity >= 0 else {
                    let msg = "I couldn't update the cache because the exact food_name, quantity, unit, and macros weren't all provided."
                    appendAssistantMessage(msg)
                    return msg
                }
                let alcohol = (args["alcohol_g"] as? Double) ?? (args["alcohol_g"] as? Int).map(Double.init) ?? 0
                let nutrition: NutritionDict = [
                    "calories": NutritionConstants.computeCalories(proteinG: protein, carbsG: carbs, fatG: fat, alcoholG: alcohol),
                    "protein_g": protein,
                    "carbs_g": carbs,
                    "fat_g": fat,
                    "alcohol_g": alcohol,
                    "fiber_g": (args["fiber_g"] as? Double) ?? (args["fiber_g"] as? Int).map(Double.init) ?? 0,
                    "sodium_mg": (args["sodium_mg"] as? Double) ?? (args["sodium_mg"] as? Int).map(Double.init) ?? 0,
                    "caffeine_mg": (args["caffeine_mg"] as? Double) ?? (args["caffeine_mg"] as? Int).map(Double.init) ?? 0,
                ]
                do {
                    let updated = try db.updateNutritionCache(
                        foodName: foodName,
                        quantity: quantity,
                        unit: unit,
                        nutrition: nutrition,
                        source: NutritionSource.label.rawValue
                    )
                    print("[MANAGE_CACHE UPDATE RESULT] found=\(updated)")
                    let msg = updated
                        ? "Updated cache entry for \(foodName) (\(quantity) \(unit))."
                        : "I couldn't find an exact cache entry for \(foodName) (\(quantity) \(unit))."
                    appendAssistantMessage(msg)
                    return msg
                } catch {
                    let msg = "I couldn't update the nutrition cache. Please try again."
                    appendAssistantMessage(msg)
                    Task {
                        await BackendService.sendClientEvent(
                            .manageCacheFailed,
                            metadata: ["error": String(describing: error), "action": action]
                        )
                    }
                    return msg
                }

            case "delete":
                let names = args["food_names"] as? [String] ?? []
                guard !names.isEmpty else { return "" }
                do {
                    let count = try db.deleteNutritionCacheByNames(names)
                    let msg = "Removed \(count) cache entry(ies) for: \(names.joined(separator: ", "))"
                    appendAssistantMessage(msg)
                    return msg
                } catch {
                    let msg = "I couldn't update the nutrition cache. Please try again."
                    appendAssistantMessage(msg)
                    Task {
                        await BackendService.sendClientEvent(
                            .manageCacheFailed,
                            metadata: ["error": String(describing: error), "action": action]
                        )
                    }
                    return msg
                }

            case "clear":
                do {
                    try db.clearNutritionCache()
                    let msg = "Nutrition cache cleared."
                    appendAssistantMessage(msg)
                    return msg
                } catch {
                    let msg = "I couldn't clear the nutrition cache. Please try again."
                    appendAssistantMessage(msg)
                    Task {
                        await BackendService.sendClientEvent(
                            .manageCacheFailed,
                            metadata: ["error": String(describing: error), "action": action]
                        )
                    }
                    return msg
                }

            default: // "view"
                guard let entries = try? db.getAllNutritionCache() else {
                    let msg = "I couldn't load the nutrition cache right now."
                    appendAssistantMessage(msg)
                    Task {
                        await BackendService.sendClientEvent(
                            .manageCacheFailed,
                            metadata: ["action": action, "error": "load_failed"]
                        )
                    }
                    return msg
                }
                guard !entries.isEmpty else {
                    let msg = "Nutrition cache is empty."
                    appendAssistantMessage(msg)
                    return msg
                }
                let lines = entries.map { e in
                    let cal = Int(e.calories ?? 0)
                    let p = Int(e.proteinG ?? 0)
                    let c = Int(e.carbsG ?? 0)
                    let f = Int(e.fatG ?? 0)
                    return "name=\(e.foodName) | qty=\(e.quantity) \(e.unit) | \(cal) kcal P\(p) C\(c) F\(f) [\(e.source)]"
                }
                let data = "\(entries.count) cache entries:\n" + lines.joined(separator: "\n")
                let augmented = userMessages + [
                    ["role": "assistant", "content": "Let me check the cache."],
                    ["role": "user", "content": data],
                ]
                if let (response, rawFollowUpCalls) = try? await LLMService.chatRespond(
                    messages: augmented, recentSummary: recentSummary
                ) {
                    let clean = response.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { appendAssistantMessage(clean) }
                    var combined = clean
                    let followUpCalls = normalizeToolCalls(rawFollowUpCalls, userText: userMessages.last?["content"] as? String ?? "").toolCalls
                    let disallowedFollowUps = followUpCalls.filter { $0.name != "manage_cache" }
                    if !disallowedFollowUps.isEmpty {
                        let msg = "I inspected the cache, but ignored a follow-up tool that would have changed logs instead of the cache."
                        appendAssistantMessage(msg)
                        combined += (combined.isEmpty ? "" : "\n") + msg
                    }
                    for ftc in followUpCalls where ftc.name == "manage_cache" && (ftc.args["action"] as? String) != "view" {
                        let r = await executeSingleTool(ftc, userMessages: augmented, recentSummary: recentSummary)
                        if !r.isEmpty { combined += (combined.isEmpty ? "" : "\n") + r }
                    }
                    return combined
                }
                return data
            }

        default:
            return ""
        }
    }

    // MARK: - Meal Logging

    private func validateDate(_ date: String) -> Bool {
        let pattern = "^\\d{4}-\\d{2}-\\d{2}$"
        return date.range(of: pattern, options: .regularExpression) != nil
    }

    private func validateItems(_ items: [[String: Any]]) -> String? {
        guard !items.isEmpty else { return "No items provided to log." }
        for item in items {
            let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if name.isEmpty { return "Food name is required." }
            let qty = (item["quantity"] as? Double) ?? Double(item["quantity"] as? Int ?? 0)
            if !qty.isFinite || qty <= 0 { return "Quantity must be greater than zero." }
            let unit = (item["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if unit.isEmpty { return "Unit is required." }
        }
        return nil
    }

    private func doLog(items: [[String: Any]], rawText: String, mealTime: String?, date: String? = nil, parentName: String? = nil) async -> ([Int64], String) {
        let resolvedMealTime = mealTime ?? inferMealTime()
        do {
            let current = BackendRequestTracing.current?.withItemCount(items.count)
            let batch: ResolvedMealBatch
            if let current {
                batch = try await BackendRequestTracing.$current.withValue(current) {
                    try await self.resolveMealItems(items: items, rawText: rawText)
                }
            } else {
                batch = try await resolveMealItems(items: items, rawText: rawText)
            }
            let resolvedItems = batch.items
            var metrics = batch.metrics
            metrics.loggedItemCount = resolvedItems.count
            let entryDrafts = makeEntryDrafts(
                from: resolvedItems,
                rawText: rawText,
                mealTime: resolvedMealTime,
                date: date
            )
            let logIds = try db.saveResolvedMeal(
                entries: entryDrafts,
                mealTime: resolvedMealTime,
                date: date,
                parentName: parentName
            )
            invalidateLogs(date: date)
            notifyFoodLogDidChange()
            let reply = makeLogReply(from: resolvedItems, parentName: parentName, date: date)
            appendAssistantMessage(reply)
            emitFoodPipelineSummaryEvent(mealTime: resolvedMealTime, metrics: metrics)
            return (logIds, reply)
        } catch {
            let msg = "I couldn't log that meal right now."
            appendAssistantMessage(msg)
            emitFoodPipelineErrorEvent(mealTime: resolvedMealTime, itemCount: items.count, stage: "log_food", error: error)
            return ([], msg)
        }
    }

    // MARK: - Helpers

    private func friendlySource(_ source: String) -> String {
        FoodLogger.friendlySource(source)
    }

    private func invalidateLogs(date: String? = nil) {
        if let date {
            logCache.removeValue(forKey: date)
        } else {
            logCache.removeAll()
        }
    }

    private func notifyFoodLogDidChange() {
        NotificationCenter.default.post(name: .foodLogDidChange, object: nil)
    }

    private func fetchLogs(date: String? = nil) -> [FoodLog] {
        let key = date ?? AppDatabase.todayString()
        if let cached = logCache[key] { return cached }
        // Synchronous cache miss fallbacks are rare; keep them non-blocking by using the DB queue directly.
        let logs: [FoodLog] = (try? db.dbQueue.read { dbh in
            if let date {
                return try FoodLog
                    .filter(Column("date") == date)
                    .filter(Column("parentId") == nil)
                    .order(Column("createdAt"))
                    .fetchAll(dbh)
            } else {
                return try FoodLog
                    .filter(Column("date") == AppDatabase.todayString())
                    .filter(Column("parentId") == nil)
                    .order(Column("createdAt"))
                    .fetchAll(dbh)
            }
        }) ?? []
        logCache[key] = logs
        return logs
    }

    private func fetchAllLogs(date: String) -> [FoodLog] {
        (try? db.getAllLogsByDate(date: date)) ?? []
    }

    private func recomputeParentsIfNeeded(from logs: [FoodLog]) {
        let parentIds = Set(logs.compactMap { $0.parentId })
        for parentId in parentIds {
            try? db.updateParentMacros(parentId: parentId)
        }
    }

    static func historySummaryText(naturalText: String, actionType: String, toolCalls: [LLMToolCall], toolResults: [String]) -> String {
        let cleanNatural = naturalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !toolCalls.isEmpty else { return cleanNatural }

        let names = toolCalls.map(\.name)
        if names.allSatisfy({ $0 == "query_data" }) {
            return cleanNatural.isEmpty ? "Reviewed historical nutrition data." : cleanNatural
        }

        var parts: [String] = []
        if names.contains("correct_nutrition") { parts.append("Updated nutrition entries.") }
        if names.contains("replace_meal") { parts.append("Replaced a full meal.") }
        if names.contains("log_food") { parts.append("Logged food items.") }
        if names.contains("delete_food") { parts.append("Removed food items.") }
        if names.contains("reset_day") { parts.append("Reset the day's food log.") }
        if parts.isEmpty, !actionType.isEmpty, actionType != "reply" {
            parts.append("Completed \(actionType.replacingOccurrences(of: "_", with: " ")).")
        }
        if parts.isEmpty, !cleanNatural.isEmpty {
            parts.append(cleanNatural)
        }

        let summary = parts.joined(separator: " ")
        if !summary.isEmpty { return summary }

        let firstResultLine = toolResults
            .compactMap { $0.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first ?? ""
        return firstResultLine
    }

    func debugLog(_ message: String) {
        #if DEBUG
        print("[DEBUG] \(message)")
        messages.append(ChatMessage(role: "error", text: "⚠ \(message)"))
        #endif
    }

    private func inferMealTime() -> String {
        FoodLogger.inferMealTime(db: db)
    }

    private func emitFoodPipelineSummaryEvent(
        mealTime: String,
        metrics: FoodFlowMetrics,
        terminalOutcome: FoodFlowTerminalOutcome = .logged,
        requestOutcome: FoodFlowRequestOutcome = .success
    ) {
        guard metrics.parseItemCount > 0 || metrics.resolvedItemCount > 0 || metrics.loggedItemCount > 0 else { return }
        let current = BackendRequestTracing.current?
            .withItemCount(max(metrics.resolvedItemCount, metrics.loggedItemCount, metrics.parseItemCount))
            .withOutcome(requestOutcome.rawValue)
        Task {
            let send = {
                await FoodFlowTelemetry.sendSummary(
                    metrics: metrics,
                    flowOrigin: .chat,
                    entryMode: .toolCall,
                    terminalOutcome: terminalOutcome,
                    requestOutcome: requestOutcome,
                    extraMetadata: ["meal_time": mealTime]
                )
            }
            if let current {
                await BackendRequestTracing.$current.withValue(current, operation: send)
            } else {
                await send()
            }
        }
    }

    private func emitFoodPipelineErrorEvent(
        mealTime: String,
        itemCount: Int,
        stage: String,
        error: Error
    ) {
        Task {
            await BackendService.sendClientEvent(
                .foodPipelineError,
                metadata: [
                    "meal_time": mealTime,
                    "item_count": String(itemCount),
                    "stage": stage,
                    "error": String(describing: error),
                    "request_outcome": "error",
                ]
            )
        }
    }

    private func emitCorrectionPathEvent(
        requestKind: ChatRequestKind,
        toolCalls: [LLMToolCall],
        correctionIntent: CorrectionIntent,
        suppressedDuplicateMutatingCalls: Int,
        suppressedReplaceMealCalls: Int,
        ambiguousTargetRefused: Bool
    ) {
        guard requestKind == .foodCorrection || requestKind == .foodMutation else { return }
        let toolNames = toolCalls.map(\.name)
        let toolCombo = toolNames.joined(separator: "+")
        let destructiveToolUsed = toolNames.contains("replace_meal") || toolNames.contains("reset_day")
        let deleteWithoutCount = toolCalls.reduce(0) { partial, call in
            guard call.name == "delete_food" else { return partial }
            let items = call.args["items"] as? [[String: Any]] ?? []
            return partial + items.filter { $0["count"] == nil }.count
        }
        let usedManageRecipe = toolNames.contains("manage_recipe")
        let usedDeleteAndLogFood = toolNames.contains("delete_food") && toolNames.contains("log_food")
        guard !toolNames.isEmpty || suppressedDuplicateMutatingCalls > 0 || suppressedReplaceMealCalls > 0 || ambiguousTargetRefused else { return }
        Task {
            await BackendService.sendClientEvent(
                .correctionPathChosen,
                metadata: [
                    "tool_combo": toolCombo,
                    "correction_like": requestKind == .foodCorrection ? "true" : "false",
                    "correction_intent": correctionIntent.rawValue,
                    "destructive_tool_used": destructiveToolUsed ? "true" : "false",
                    "replace_meal_used": toolNames.contains("replace_meal") ? "true" : "false",
                    "delete_without_count": String(deleteWithoutCount),
                    "used_manage_recipe": usedManageRecipe ? "true" : "false",
                    "used_delete_and_log_food": usedDeleteAndLogFood ? "true" : "false",
                    "suppressed_duplicate_mutating_calls": String(suppressedDuplicateMutatingCalls),
                    "suppressed_replace_meal_calls": String(suppressedReplaceMealCalls),
                    "ambiguous_target_refused": ambiguousTargetRefused ? "true" : "false",
                ]
            )
            if destructiveToolUsed || deleteWithoutCount > 0 || suppressedDuplicateMutatingCalls > 0 || suppressedReplaceMealCalls > 0 || ambiguousTargetRefused {
                await BackendService.sendClientEvent(
                    .toolSafetyWarning,
                    metadata: [
                        "tool_combo": toolCombo,
                        "correction_intent": correctionIntent.rawValue,
                        "destructive_tool_used": destructiveToolUsed ? "true" : "false",
                        "delete_without_count": String(deleteWithoutCount),
                        "suppressed_duplicate_mutating_calls": String(suppressedDuplicateMutatingCalls),
                        "suppressed_replace_meal_calls": String(suppressedReplaceMealCalls),
                        "ambiguous_target_refused": ambiguousTargetRefused ? "true" : "false",
                    ]
                )
            }
        }
    }

    private static func isCorrectionLikeFoodRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let correctionPatterns = [
            #"\bit was\b"#,
            #"\bi meant\b"#,
            #"\bactually\b"#,
            #"\bmake that\b"#,
            #"\bnot \d"#,
            #"\bnot one\b|\bnot two\b|\bnot three\b"#,
            #"\bjust \d"#,
            #"\bjust one\b|\bjust two\b|\bjust three\b"#,
            #"\byou removed\b"#,
            #"\bshould be\b"#,
            #"\bfix\b|\bcorrect\b"#,
            #"\bscale\b"#,
            #"\bdouble\b|\bhalf\b|\bhalve\b"#,
            #"\b\d+(?:\.\d+)?x\b"#,
            #"\bmultiplier\b"#
        ]
        return correctionPatterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func correctionIntent(for text: String) -> CorrectionIntent {
        guard isCorrectionLikeFoodRequest(text) else { return .none }
        if isExplicitMealReplacementRequest(text) {
            return .mealReplacement
        }
        if isRecipeScaleCorrectionRequest(text) {
            return .recipeScaleCorrection
        }
        return .quantityCorrection
    }

    private static func isExplicitMealReplacementRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let patterns = [
            #"\bswap\b.*\b(completely|entirely|whole)\b"#,
            #"\breplace\b.*\b(completely|entirely|whole meal|meal)\b"#,
            #"\bredo\b.*\bmeal\b"#,
            #"\bre-?log\b.*\bmeal\b"#,
            #"\bstart over\b"#,
            #"\bfrom scratch\b"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isRecipeScaleCorrectionRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let patterns = [
            #"\b\d+(?:\.\d+)?x\b"#,
            #"\bscale\b"#,
            #"\bdouble\b|\bhalf\b|\bhalve\b"#,
            #"\bmultiplier\b"#,
            #"\brecipe\b|\bsaved meal\b|\bprotein shake\b"#
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private func normalizeToolCalls(_ toolCalls: [LLMToolCall], userText: String) -> ToolCallNormalizationResult {
        let correctionIntent = Self.correctionIntent(for: userText)
        var seenMutatingSignatures = Set<String>()
        var normalized: [LLMToolCall] = []
        var suppressedDuplicateMutatingCalls = 0
        var suppressedReplaceMealCalls = 0

        for call in toolCalls {
            if correctionIntent != .none && correctionIntent != .mealReplacement && call.name == "replace_meal" {
                suppressedReplaceMealCalls += 1
                continue
            }

            if Self.dedupedMutatingToolNames.contains(call.name) {
                let signature = "\(call.name)|\(Self.canonicalSignature(for: call.args))"
                if !seenMutatingSignatures.insert(signature).inserted {
                    suppressedDuplicateMutatingCalls += 1
                    continue
                }
            }

            normalized.append(call)
        }

        return ToolCallNormalizationResult(
            toolCalls: normalized,
            correctionIntent: correctionIntent,
            suppressedDuplicateMutatingCalls: suppressedDuplicateMutatingCalls,
            suppressedReplaceMealCalls: suppressedReplaceMealCalls
        )
    }

    private static func printLogFoodToolCalls(_ toolCalls: [LLMToolCall], label: String) {
        let logFoodCalls = toolCalls.filter { $0.name == "log_food" }
        guard !logFoodCalls.isEmpty else { return }
        for call in logFoodCalls {
            print("[LOG_FOOD \(label)] \(canonicalSignature(for: call.args))")
        }
    }

    private static func canonicalSignature(for value: Any) -> String {
        if let dictionary = value as? [String: Any] {
            return "{"
                + dictionary.keys.sorted().map { key in
                    "\"\(key)\":\(canonicalSignature(for: dictionary[key] as Any))"
                }.joined(separator: ",")
                + "}"
        }
        if let array = value as? [Any] {
            return "[" + array.map { canonicalSignature(for: $0) }.joined(separator: ",") + "]"
        }
        if let string = value as? String {
            return "\"\(string.lowercased())\""
        }
        if let int = value as? Int {
            return String(int)
        }
        if let double = value as? Double {
            let rounded = (double * 1_000_000).rounded() / 1_000_000
            if rounded.rounded(.towardZero) == rounded {
                return String(Int(rounded))
            }
            return String(rounded)
        }
        if let bool = value as? Bool {
            return bool ? "true" : "false"
        }
        if value is NSNull {
            return "null"
        }
        return "\"\(String(describing: value).lowercased())\""
    }

    private static func normalizedDeleteItems(
        _ items: [[String: Any]],
        userText: String
    ) -> [[String: Any]] {
        guard isCorrectionLikeFoodRequest(userText) else { return items }
        return items.map { item in
            guard item["count"] == nil else { return item }
            var normalized = item
            normalized["count"] = 1
            return normalized
        }
    }

    private func resolveCorrectionDeleteItems(
        _ items: [[String: Any]],
        userText: String,
        date: String?
    ) -> (items: [[String: Any]], refusalMessage: String?) {
        guard Self.isCorrectionLikeFoodRequest(userText), !items.isEmpty else {
            return (items, nil)
        }

        let topLevelLogs = fetchLogs(date: date)
        guard !topLevelLogs.isEmpty else { return (items, nil) }

        var resolved: [[String: Any]] = []
        for item in items {
            let requestedName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !requestedName.isEmpty else {
                return ([], "I couldn't safely identify the exact item to change, so I left the log unchanged.")
            }

            if let exact = topLevelLogs.first(where: { Self.normalizedFoodName($0.foodName) == Self.normalizedFoodName(requestedName) }) {
                var rewritten = item
                rewritten["name"] = exact.foodName
                resolved.append(rewritten)
                continue
            }

            let heuristicMatches = topLevelLogs.filter { log in
                Self.matchesCorrectionDeleteTarget(requestedName: requestedName, candidateName: log.foodName)
            }
            let uniqueMatches = Dictionary(grouping: heuristicMatches, by: { Self.normalizedFoodName($0.foodName) })
            if uniqueMatches.count == 1, let exactMatch = uniqueMatches.values.first?.first {
                var rewritten = item
                rewritten["name"] = exactMatch.foodName
                resolved.append(rewritten)
                continue
            }

            return ([], "I couldn't safely identify the exact item to change, so I left the log unchanged.")
        }

        return (resolved, nil)
    }

    private static func matchesCorrectionDeleteTarget(requestedName: String, candidateName: String) -> Bool {
        let requested = normalizedFoodName(requestedName)
        let candidate = normalizedFoodName(candidateName)
        if requested.isEmpty || candidate.isEmpty { return false }
        if candidate.contains(requested) || requested.contains(candidate) {
            return true
        }

        let requestedTokens = foodNameTokens(requestedName)
        let candidateTokens = foodNameTokens(candidateName)
        if !requestedTokens.isDisjoint(with: candidateTokens) {
            return true
        }

        let aliasGroups: [Set<String>] = [
            ["bread", "toast", "sourdough", "bun", "roll", "bagel", "muffin", "tortilla", "naan", "pita"],
            ["coffee", "latte", "americano", "espresso", "cappuccino", "mocha", "brew"],
            ["tea", "iced", "green", "black"],
            ["egg", "eggs"],
        ]
        for group in aliasGroups {
            if !requestedTokens.isDisjoint(with: group), !candidateTokens.isDisjoint(with: group) {
                return true
            }
        }
        return false
    }

    private static func foodNameTokens(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
    }

    private func chatRequestKind(for text: String, imageData: Data?) -> ChatRequestKind {
        if imageData != nil { return .foodMutation }

        let lower = text.lowercased()
        if Self.isCorrectionLikeFoodRequest(text) {
            return .foodCorrection
        }
        let recipePatterns = [
            #"recipe"#,
            #"meal prep"#,
            #"saved meal"#,
            #"save .*recipe"#,
            #"log .*recipe"#
        ]
        if recipePatterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
            return .recipe
        }

        let analysisPatterns = [
            #"how.*doing"#,
            #"on track"#,
            #"summary"#,
            #"trend"#,
            #"history"#,
            #"review"#,
            #"average"#,
            #"adherence"#,
            #"progress"#,
            #"weekly"#
        ]
        if analysisPatterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
            return .analysis
        }

        let foodMutationPatterns = [
            #"\b(i ate|i had|i drank|ate|had|drank|logged|log)\b"#,
            #"\bbreakfast\b|\blunch\b|\bdinner\b|\bsnack\b"#,
            #"\breplace\b|\bredo\b|\bre-log\b|\brelog\b|\bdelete\b|\bremove\b"#,
            #"\bfix\b|\bcorrect\b|\bwrong date\b|\byesterday\b"#
        ]
        if foodMutationPatterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
            return .foodMutation
        }

        return .general
    }

    func buildRecentSummary() -> String {
        let allLogs = fetchAllLogs(date: AppDatabase.todayString())
        guard !allLogs.isEmpty else { return "" }
        return Self.makeRecentSummary(from: allLogs, style: .detailed)
    }

    private func buildRecentSummaryAsync(style: RecentSummaryStyle = .detailed) async -> String {
        let today = AppDatabase.todayString()
        let database = db
        let logs = await dbRead {
            try database.dbQueue.read { dbh in
                try FoodLog
                    .filter(Column("date") == today)
                    .order(Column("createdAt"))
                    .fetchAll(dbh)
            }
        } ?? []
        guard !logs.isEmpty else { return "" }
        return Self.makeRecentSummary(from: logs, style: style)
    }

    private static func makeRecentSummary(from allLogs: [FoodLog], style: RecentSummaryStyle) -> String {
        switch style {
        case .detailed:
            return makeDetailedRecentSummary(from: allLogs)
        case .compactForLogging:
            return makeCompactRecentSummary(from: allLogs)
        }
    }

    private static func makeDetailedRecentSummary(from allLogs: [FoodLog]) -> String {
        let logs = allLogs.filter { $0.parentId == nil }
        let order = MealTime.ordered.map(\.rawValue)
        let childrenByParent = Dictionary(grouping: allLogs.filter { $0.parentId != nil }, by: \.parentId)
        var groups: [String: [FoodLog]] = [:]
        for log in logs { groups[log.mealTime ?? "other", default: []].append(log) }
        let sortedMeals = (order.filter { groups[$0] != nil }) + (groups.keys.filter { !order.contains($0) }.sorted())
        var lines: [String] = []
        for meal in sortedMeals {
            lines.append("  \(meal):")
            let correctionTargets = groups[meal]!.flatMap { log -> [String] in
                var parts = "\(displayQuantityString(for: log)) \(log.foodName)"
                var macros: [String] = []
                if let p = log.proteinG, p > 0 { macros.append("P\(Int(p))") }
                if let c = log.carbsG, c > 0 { macros.append("C\(Int(c))") }
                if let f = log.fatG, f > 0 { macros.append("F\(Int(f))") }
                if let a = log.alcoholG, a > 0 { macros.append("A\(Int(a))") }
                if !macros.isEmpty { parts += " [\(macros.joined(separator: " "))]" }
                lines.append("    - \"\(log.foodName)\": \(parts)")
                let childNames = (childrenByParent[log.id] ?? []).map(\.foodName).sorted()
                if !childNames.isEmpty {
                    let childList = childNames.map { "\"\($0)\"" }.joined(separator: ", ")
                    lines.append("      ingredients: \(childList)")
                }
                return [log.foodName] + childNames
            }
            if !correctionTargets.isEmpty {
                let targetLine = correctionTargets
                    .map { "\"\($0)\"" }
                    .joined(separator: ", ")
                lines.append("    correction_targets: \(targetLine)")
            }
        }
        let totP = logs.reduce(0.0) { $0 + ($1.proteinG ?? 0) }
        let totC = logs.reduce(0.0) { $0 + ($1.carbsG ?? 0) }
        let totF = logs.reduce(0.0) { $0 + ($1.fatG ?? 0) }
        let totA = logs.reduce(0.0) { $0 + ($1.alcoholG ?? 0) }
        let totCal = logs.reduce(0.0) { $0 + ($1.calories ?? 0) }
        var totLine = "  Total: \(Int(totCal)) kcal | P\(Int(totP)) C\(Int(totC)) F\(Int(totF))"
        if totA > 0 { totLine += " A\(Int(totA))" }
        lines.append(totLine)
        return lines.joined(separator: "\n")
    }

    private static func makeCompactRecentSummary(from allLogs: [FoodLog]) -> String {
        let logs = allLogs.filter { $0.parentId == nil }
        let order = MealTime.ordered.map(\.rawValue)
        let childrenByParent = Dictionary(grouping: allLogs.filter { $0.parentId != nil }, by: \.parentId)
        var groups: [String: [FoodLog]] = [:]
        for log in logs { groups[log.mealTime ?? "other", default: []].append(log) }
        let sortedMeals = (order.filter { groups[$0] != nil }) + (groups.keys.filter { !order.contains($0) }.sorted())
        var lines: [String] = []
        for meal in sortedMeals {
            lines.append("  \(meal):")
            var exactNames: [String] = []
            for log in groups[meal] ?? [] {
                lines.append("    - \"\(log.foodName)\": \(displayQuantityString(for: log)) \(log.foodName)")
                exactNames.append(log.foodName)
                exactNames.append(contentsOf: (childrenByParent[log.id] ?? []).map(\.foodName))
            }
            if !exactNames.isEmpty {
                var seen = Set<String>()
                let uniqueNames = exactNames.filter { seen.insert($0).inserted }
                let targetLine = uniqueNames.map { "\"\($0)\"" }.joined(separator: ", ")
                lines.append("    exact_names: \(targetLine)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func displayQuantityString(for log: FoodLog) -> String {
        if log.source == NutritionSource.composite.rawValue {
            return "1 serving"
        }
        return log.quantityStr ?? ""
    }

    private nonisolated static func normalizedFoodName(_ name: String) -> String {
        name
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private nonisolated static let fallbackCountUnits: Set<String> = ["pepper", "egg", "banana", "apple", "bottle", "can"]

    nonisolated static func normalizedFallbackUnit(_ unit: String) -> String {
        let singular = singularizedUnit(unit)
        return fallbackCountUnits.contains(singular) ? singular : unit.lowercased()
    }

    private nonisolated static func correctionLooksLikeOverestimateComplaint(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("wasn’t")
            || lower.contains("wasn't")
            || lower.contains("too high")
            || lower.contains("1k")
            || lower.contains("1000")
            || lower.contains("lol")
    }

    private nonisolated static func parsedQuantity(from quantityStr: String?) -> (Double, String)? {
        let parts = (quantityStr ?? "").components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard let first = parts.first, let qty = Double(first) else { return nil }
        let unit = parts.count > 1 ? parts[1...].joined(separator: " ") : "serving"
        return (qty, unit)
    }

    private func resolveMealItems(items: [[String: Any]], rawText: String = "") async throws -> ResolvedMealBatch {
        // Classify items by resolution path
        var labelEmbeddedIndices: [Int] = []
        var calorieUnitIndices: [Int] = []
        var regularIndices: [Int] = []

        for (index, item) in items.enumerated() {
            let unit = (item["unit"] as? String ?? "serving").lowercased()
            if item["protein_g"] as? Double != nil,
               item["carbs_g"] as? Double != nil,
               item["fat_g"] as? Double != nil {
                labelEmbeddedIndices.append(index)
            } else if unit == "calories" {
                calorieUnitIndices.append(index)
            } else {
                regularIndices.append(index)
            }
        }

        var resolvedByIndex: [Int: ResolvedMealItem] = [:]
        var metrics = FoodFlowMetrics()

        // 1. Label-embedded items (LLM provided macros inline) — no I/O needed
        for index in labelEmbeddedIndices {
            let item = items[index]
            let name = item["name"] as? String ?? "unknown"
            let qty = (item["quantity"] as? Double) ?? Double(item["quantity"] as? Int ?? 1)
            let unit = item["unit"] as? String ?? "serving"
            let p = item["protein_g"] as! Double
            let c = item["carbs_g"] as! Double
            let f = item["fat_g"] as! Double
            let a = item["alcohol_g"] as? Double ?? 0
            let nutrition: NutritionDict = [
                "calories": NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a),
                "protein_g": clean(p), "carbs_g": clean(c), "fat_g": clean(f), "alcohol_g": clean(a),
                "fiber_g": clean(item["fiber_g"] as? Double),
                "sodium_mg": clean(item["sodium_mg"] as? Double),
                "caffeine_mg": clean(item["caffeine_mg"] as? Double),
            ]
            let resolved = ResolvedMealItem(name: name, quantity: qty, unit: unit, nutrition: nutrition, source: NutritionSource.label.rawValue)
            resolvedByIndex[index] = resolved
            metrics.recordResolvedSource(resolved.source)
        }

        // 2. Calorie-unit items — async NutritionService lookup + calorie scaling
        if !calorieUnitIndices.isEmpty {
            let calorieResults: [(Int, ResolvedMealItem)] = await withTaskGroup(of: (Int, ResolvedMealItem).self) { group in
                for index in calorieUnitIndices {
                    group.addTask {
                        let item = items[index]
                        let name = item["name"] as? String ?? "unknown"
                        let qty = (item["quantity"] as? Double) ?? Double(item["quantity"] as? Int ?? 1)
                        let refResult = await NutritionService.getNutrition(food: name, qty: 1, unit: "serving")
                        let refNutrition = refResult.nutrition
                        let refCal = NutritionConstants.computeCalories(
                            proteinG: refNutrition["protein_g"] ?? 0,
                            carbsG: refNutrition["carbs_g"] ?? 0,
                            fatG: refNutrition["fat_g"] ?? 0,
                            alcoholG: refNutrition["alcohol_g"] ?? 0
                        )
                        let nutrition: NutritionDict
                        let source: NutritionSource
                        if refCal > 0 {
                            let scale = qty / refCal
                            let p = clean((refNutrition["protein_g"] ?? 0) * scale)
                            let c = clean((refNutrition["carbs_g"] ?? 0) * scale)
                            let f = clean((refNutrition["fat_g"] ?? 0) * scale)
                            let a = clean((refNutrition["alcohol_g"] ?? 0) * scale)
                            nutrition = [
                                "calories": NutritionConstants.computeCalories(proteinG: p, carbsG: c, fatG: f, alcoholG: a),
                                "protein_g": p, "carbs_g": c, "fat_g": f, "alcohol_g": a,
                                "fiber_g": clean((refNutrition["fiber_g"] ?? 0) * scale),
                                "sodium_mg": clean((refNutrition["sodium_mg"] ?? 0) * scale),
                                "caffeine_mg": clean((refNutrition["caffeine_mg"] ?? 0) * scale),
                            ]
                            source = .label
                        } else {
                            nutrition = refResult.nutrition.mapValues { clean($0) }
                            source = refResult.source
                        }
                        let resolved = ResolvedMealItem(name: name, quantity: qty, unit: "calories", nutrition: nutrition, source: source.rawValue)
                        return (index, resolved)
                    }
                }
                var out: [(Int, ResolvedMealItem)] = []
                for await result in group { out.append(result) }
                return out
            }
            for (index, item) in calorieResults {
                resolvedByIndex[index] = item
                metrics.recordResolvedSource(item.source)
            }
        }

        // 3. Regular items — delegate to DescribeService.resolveNutrition()
        if !regularIndices.isEmpty {
            let tuples = regularIndices.map { index -> (name: String, qty: Double, unit: String, description: String?) in
                let item = items[index]
                let name = item["name"] as? String ?? "unknown"
                let qty = (item["quantity"] as? Double) ?? Double(item["quantity"] as? Int ?? 1)
                let unit = item["unit"] as? String ?? "serving"
                return (name: name, qty: qty, unit: Self.normalizedFallbackUnit(unit), description: nil)
            }
            let resolvedBatch = await DescribeService.resolveNutrition(items: tuples)
            metrics.merge(resolvedBatch.metrics)
            for (i, index) in regularIndices.enumerated() {
                let r = resolvedBatch.items[i]
                if r.source == NutritionSource.error.rawValue {
                    debugLog("nutrition lookup failed for '\(r.name)' — logged as zeros")
                }
                resolvedByIndex[index] = ResolvedMealItem(name: r.name, quantity: r.quantity, unit: r.unit, nutrition: r.nutrition, source: r.source)
            }
        }

        // 4. Assemble in original order
        let resolvedItems = items.indices.compactMap { resolvedByIndex[$0] }
        return ResolvedMealBatch(items: resolvedItems, metrics: metrics)
    }

    private func makeEntryDrafts(
        from items: [ResolvedMealItem],
        rawText: String,
        mealTime: String,
        date: String?
    ) -> [FoodLogEntryDraft] {
        items.map { item in
            FoodLogEntryDraft(
                foodName: item.name,
                quantityStr: "\(item.quantity) \(item.unit)",
                rawText: rawText,
                mealTime: mealTime,
                nutrition: item.nutrition,
                source: item.source,
                date: date,
                parentId: nil
            )
        }
    }

    private func makeLogReply(from items: [ResolvedMealItem], parentName: String?, date: String?) -> String {
        var loggedLines: [String] = []
        let estimatedCalories = items.reduce(0.0) { $0 + ($1.nutrition["calories"] ?? 0) }
        let estimatedProtein = items.reduce(0.0) { $0 + ($1.nutrition["protein_g"] ?? 0) }
        let estimatedCarbs = items.reduce(0.0) { $0 + ($1.nutrition["carbs_g"] ?? 0) }
        let estimatedFat = items.reduce(0.0) { $0 + ($1.nutrition["fat_g"] ?? 0) }
        let estimatedAlcohol = items.reduce(0.0) { $0 + ($1.nutrition["alcohol_g"] ?? 0) }
        let anyEstimated = items.contains { $0.source.hasPrefix(NutritionSource.llmEstimate.rawValue) }
        let mealLabel = parentName ?? (items.count == 1 ? items[0].name : "meal")
        var estimateHeader = "Estimated \(mealLabel): ~\(Int(estimatedCalories)) kcal | P\(Int(estimatedProtein))g C\(Int(estimatedCarbs))g F\(Int(estimatedFat))g"
        if estimatedAlcohol > 0 { estimateHeader += " A\(Int(estimatedAlcohol))g" }
        if let parentName, items.count > 1 {
            loggedLines.append(estimateHeader)
            for item in items {
                loggedLines.append("  \(item.quantity) \(item.unit) \(item.name): \(Int(item.nutrition["calories"] ?? 0)) kcal · \(friendlySource(item.source))")
            }
        } else {
            loggedLines.append(estimateHeader)
            for item in items {
                loggedLines.append("\(item.quantity) \(item.unit) \(item.name): \(Int(item.nutrition["calories"] ?? 0)) kcal · \(friendlySource(item.source))")
            }
        }
        if anyEstimated {
            loggedLines.append("Restaurant estimate, so treat it as rough.")
        }

        let logs = fetchLogs(date: date)
        let warning = macroWarnings(logs: logs)
        var reply = loggedLines.joined(separator: "\n") + "\n\n" + fmtTotals(logs)
        if !warning.isEmpty { reply += "\n" + warning }
        return reply
    }

    private func fmtTotals(_ logs: [FoodLog]) -> String {
        FoodLogger.fmtTotals(logs)
    }

    private func macroWarnings(logs: [FoodLog]) -> String {
        let targets = UserDataService.parseTargets()
        return FoodLogger.macroWarnings(logs: logs, targets: targets[UserDataService.todayWeekdayIndex()])
    }

    private func executeQuery(params: [String: Any]) -> String {
        QueryExecutor.run(params: params, db: db)
    }

    nonisolated private static func makeThumbnailSync(_ data: Data, maxSide: CGFloat = 400) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let size = image.size
        let scale = min(maxSide / size.width, maxSide / size.height, 1.0)
        guard scale < 1.0 else { return data }
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.jpegData(compressionQuality: 0.6) ?? data
    }

    private func makeThumbnail(_ data: Data) async -> Data {
        await Task.detached(priority: .utility) { Self.makeThumbnailSync(data) }.value
    }

    #if DEBUG
    func testExecuteTool(_ tc: LLMToolCall, userMessages: [[String: Any]], recentSummary: String = "") async -> String {
        await executeSingleTool(tc, userMessages: userMessages, recentSummary: recentSummary)
    }

    func testHydrateStartupHistory() async {
        await hydrateStartupHistoryIfNeeded()
    }

    func testUpgradeHydratedPreviewMessages() async {
        await upgradeHydratedPreviewMessagesIfNeeded()
    }

    func testEnableHydratedMarkdownParsing() async {
        enableHydratedMarkdownParsingIfNeeded()
    }

    func testLoadUnsummarizedMessagesForSummary() async -> [ConversationMessage] {
        await loadUnsummarizedMessagesForSummary() ?? []
    }

    var testHasHydratedStartupHistory: Bool {
        hasHydratedStartupHistory
    }

    var testHasPendingPreviewUpgrades: Bool {
        hasPendingPreviewUpgrades
    }

    var testHasPendingMarkdownUpgrades: Bool {
        hasPendingMarkdownUpgrades
    }

    func testSetLastLogIds(_ ids: [Int64]) {
        lastLogIds = ids
    }

    func testCoachRequestKind(for text: String, imageData: Data? = nil) -> ChatRequestKind {
        chatRequestKind(for: text, imageData: imageData)
    }

    func testNormalizeToolCalls(_ toolCalls: [LLMToolCall], userText: String) -> [LLMToolCall] {
        normalizeToolCalls(toolCalls, userText: userText).toolCalls
    }

    func testResolveMealItems(_ items: [[String: Any]], rawText: String = "") async throws -> ResolvedMealBatch {
        try await resolveMealItems(items: items, rawText: rawText)
    }
    #endif

    // MARK: - Auto-summarization

    private func maybeSummarize() async {
        guard let count = await dbRead({ try self.db.countUnsummarized() }), count > 40 else { return }
        guard let msgs = await loadUnsummarizedMessagesForSummary(), msgs.count >= 10 else { return }
        let msgDicts = msgs.map { ["role": $0.role, "content": $0.content] }
        guard let summary = try? await LLMService.summarizeConversation(messages: msgDicts) else { return }
        _ = await dbWrite {
            try self.db.saveSummary(periodStart: msgs.first!.createdAt, periodEnd: msgs.last!.createdAt, summary: summary)
        }
    }

    private func loadUnsummarizedMessagesForSummary() async -> [ConversationMessage]? {
        await dbRead { try self.db.getUnsummarizedModelMessages(limit: 30) }
    }

    // MARK: - Proactive triggers

    func runProactiveChecks() async {
        StartupTimer.log("runProactiveChecks called")
        guard !isLoading else { return }
        let state = PerfTrace.begin("ProactiveCheck")
        defer { PerfTrace.end("ProactiveCheck", state) }
        let tPatterns = StartupTimer.mark("ProactiveAgent.detectPatterns")
        let patterns = await Task.detached(priority: .utility) { ProactiveAgent.detectPatterns() }.value
        StartupTimer.end("ProactiveAgent.detectPatterns (\(patterns.count) found)", since: tPatterns)
        guard let pattern = patterns.first else { return }
        ProactiveAgent.markFired(pattern.type)
        let recentSummary = await buildRecentSummaryAsync()
        let summaries = await dbRead { try self.db.getRecentSummaries(limit: 3).map { $0.summary } } ?? []
        let msgs: [[String: Any]] = [["role": "user", "content": pattern.prompt]]
        if let (text, rawToolCalls) = try? await LLMService.chatRespond(messages: msgs, recentSummary: recentSummary, summaries: summaries) {
            if !text.isEmpty {
                let localID = appendLocalMessage(role: "assistant", text: text)
                await persistMessage(localID: localID, role: "assistant", text: text, actionType: "proactive_check")
            }
            let toolCalls = normalizeToolCalls(rawToolCalls, userText: pattern.prompt).toolCalls
            for tc in toolCalls {
                let startIndex = messages.count
                _ = await executeSingleTool(tc, userMessages: msgs, recentSummary: recentSummary)
                await persistAssistantMessages(startingAt: startIndex, actionType: tc.name)
            }
        }
    }

    func triggerLunchCheck() async {
        let summary = await buildRecentSummaryAsync()
        guard !summary.contains("lunch:") && !summary.contains("dinner:") else { return }
        let prompt = "Send a brief, friendly lunch reminder. The user hasn't logged anything since breakfast."
        let msgs: [[String: Any]] = [["role": "user", "content": prompt]]
        do {
            let (text, _) = try await LLMService.chatRespond(messages: msgs, recentSummary: summary)
            if !text.isEmpty {
                let localID = appendLocalMessage(role: "assistant", text: text)
                await persistMessage(localID: localID, role: "assistant", text: text, actionType: "notification_lunch")
            }
        } catch {
            await BackendService.sendClientEvent(
                .notificationHandlingFailed,
                metadata: ["notification": NotificationService.ID.lunch, "error": String(describing: error)]
            )
        }
    }

    func triggerEOD() async {
        let summary = await buildRecentSummaryAsync()
        let prompt = "Give a brief end-of-day nutrition wrap-up. Comment on how the day went vs targets. Be encouraging but honest. Keep it to 2-3 sentences."
        let msgs: [[String: Any]] = [["role": "user", "content": prompt]]
        do {
            let (text, _) = try await LLMService.chatRespond(messages: msgs, recentSummary: summary)
            if !text.isEmpty {
                let localID = appendLocalMessage(role: "assistant", text: text)
                await persistMessage(localID: localID, role: "assistant", text: text, actionType: "notification_eod")
            }
        } catch {
            await BackendService.sendClientEvent(
                .notificationHandlingFailed,
                metadata: ["notification": NotificationService.ID.eod, "error": String(describing: error)]
            )
        }
    }

    func triggerWeeklyReview() async {
        let adherence = UserDataService.buildAdherenceSummary()
        let workouts = UserDataService.buildWorkoutSummary()
        let weight = UserDataService.getWeightTrend()
        let prompt = "Give a weekly review. Summarize the week's nutrition adherence, workouts, and weight trend. Highlight wins and areas to improve. Keep it to 3-4 sentences."
        let msgs: [[String: Any]] = [["role": "user", "content": prompt]]
        let summaries = [adherence, workouts, weight].filter { !$0.isEmpty }
        do {
            let (text, _) = try await LLMService.chatRespond(messages: msgs, summaries: summaries)
            if !text.isEmpty {
                let localID = appendLocalMessage(role: "assistant", text: text)
                await persistMessage(localID: localID, role: "assistant", text: text, actionType: "notification_weekly")
            }
        } catch {
            await BackendService.sendClientEvent(
                .notificationHandlingFailed,
                metadata: ["notification": NotificationService.ID.weekly, "error": String(describing: error)]
            )
        }
    }

    func deleteMessage(_ message: ChatMessage) {
        messages.removeAll { $0.id == message.id }
        refreshPendingPreviewUpgrades()
        guard let dbMessageID = message.dbMessageID else { return }
        do {
            try db.deleteMessage(id: dbMessageID)
        } catch {
            Task {
                await BackendService.sendClientEvent(
                    .deleteMessageFailed,
                    metadata: ["error": String(describing: error)]
                )
            }
        }
    }

    func clearToday() {
        do {
            try db.clearToday()
            lastLogIds = []
            notifyFoodLogDidChange()
            messages.removeAll()
            refreshPendingPreviewUpgrades()
        } catch {
            let localID = appendLocalMessage(role: "assistant", text: "I couldn't clear today's log. Please try again.")
            Task {
                await self.persistMessage(localID: localID, role: "assistant", text: "I couldn't clear today's log. Please try again.", actionType: "clear_today")
                await BackendService.sendClientEvent(
                    .clearTodayFailed,
                    metadata: ["error": String(describing: error)]
                )
            }
        }
    }
}

private func clean(_ value: Double?) -> Double {
    guard let v = value, v.isFinite else { return 0 }
    return min(max(v, 0), 5000)
}
