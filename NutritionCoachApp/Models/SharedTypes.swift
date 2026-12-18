import Foundation
import Combine

// MARK: - Type Alias
typealias NutritionDict = [String: Double]

// MARK: - NutritionSource

enum NutritionSource: String {
    case usda = "usda"
    case openFoodFacts = "openfoodfacts"
    case llmEstimate = "llm_estimate"
    case cache = "cache"
    case label = "label"
    case composite = "composite"
    case error = "error"
}

struct ResolvedMealItem: Sendable {
    let name: String
    let quantity: Double
    let unit: String
    let nutrition: NutritionDict
    let source: String
}

struct FoodFlowMetrics: Sendable {
    var parseItemCount: Int = 0
    var resolvedItemCount: Int = 0
    var loggedItemCount: Int = 0
    var handoffItemCount: Int = 0
    var cacheHits: Int = 0
    var llmEstimateCount: Int = 0
    var sourceCounts: [String: Int] = [:]

    mutating func recordResolvedSource(_ source: String) {
        resolvedItemCount += 1
        sourceCounts[source, default: 0] += 1
        if source == NutritionSource.cache.rawValue {
            cacheHits += 1
        }
        if source.hasPrefix(NutritionSource.llmEstimate.rawValue) {
            llmEstimateCount += 1
        }
    }

    mutating func merge(_ other: FoodFlowMetrics) {
        parseItemCount += other.parseItemCount
        resolvedItemCount += other.resolvedItemCount
        loggedItemCount += other.loggedItemCount
        handoffItemCount += other.handoffItemCount
        cacheHits += other.cacheHits
        llmEstimateCount += other.llmEstimateCount
        for (key, value) in other.sourceCounts {
            sourceCounts[key, default: 0] += value
        }
    }

    func sourceMixString() -> String {
        sourceCounts
            .sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }
            .joined(separator: ",")
    }

    func metadata(
        flowOrigin: FoodFlowOrigin,
        entryMode: FoodFlowEntryMode,
        terminalOutcome: FoodFlowTerminalOutcome,
        requestOutcome: FoodFlowRequestOutcome
    ) -> [String: String] {
        [
            "flow_origin": flowOrigin.rawValue,
            "entry_mode": entryMode.rawValue,
            "terminal_outcome": terminalOutcome.rawValue,
            "parse_item_count": String(parseItemCount),
            "resolved_item_count": String(resolvedItemCount),
            "logged_item_count": String(loggedItemCount),
            "handoff_item_count": String(handoffItemCount),
            "cache_hits": String(cacheHits),
            "llm_estimate_count": String(llmEstimateCount),
            "source_mix": sourceMixString(),
            "request_outcome": requestOutcome.rawValue,
        ]
    }
}

struct ResolvedMealBatch: Sendable {
    let items: [ResolvedMealItem]
    let metrics: FoodFlowMetrics
}

enum FoodFlowOrigin: String, Sendable {
    case chat
    case describe
}

enum FoodFlowEntryMode: String, Sendable {
    case toolCall = "tool_call"
    case text
    case image
}

enum FoodFlowTerminalOutcome: String, Sendable {
    case logged = "logged"
    case handoffSingle = "handoff_single"
    case savedMulti = "saved_multi"
    case parseError = "parse_error"
    case resolveError = "resolve_error"
    case saveError = "save_error"
    case cancelInput = "cancel_input"
    case cancelReview = "cancel_review"
}

enum FoodFlowRequestOutcome: String, Sendable {
    case success
    case error
    case cancelled
}

enum FoodFlowTelemetry {
    static func sendSummary(
        metrics: FoodFlowMetrics,
        flowOrigin: FoodFlowOrigin,
        entryMode: FoodFlowEntryMode,
        terminalOutcome: FoodFlowTerminalOutcome,
        requestOutcome: FoodFlowRequestOutcome,
        extraMetadata: [String: String] = [:]
    ) async {
        let metadata = metrics.metadata(
            flowOrigin: flowOrigin,
            entryMode: entryMode,
            terminalOutcome: terminalOutcome,
            requestOutcome: requestOutcome
        ).merging(extraMetadata) { _, new in new }
        await BackendService.sendClientEvent(.foodPipelineSummary, metadata: metadata)
    }
}

@MainActor
final class DescribeFlowSession: ObservableObject {
    let entryMode: FoodFlowEntryMode
    let requestContext: BackendRequestContext

    private(set) var didReportTerminal = false
    private(set) var metrics = FoodFlowMetrics()
    private(set) var lastFailureOutcome: FoodFlowTerminalOutcome?

    init(entryMode: FoodFlowEntryMode) {
        self.entryMode = entryMode
        self.requestContext = BackendRequestContext(
            turnID: UUID().uuidString,
            requestRole: .describe,
            requestKind: "food_describe",
            promptMode: entryMode == .image ? "describe_image" : "describe_text"
        )
    }

    func resetTransientFailure() {
        lastFailureOutcome = nil
    }

    func setLastFailureOutcome(_ outcome: FoodFlowTerminalOutcome?) {
        lastFailureOutcome = outcome
    }

    func updateMetrics(_ metrics: FoodFlowMetrics) {
        self.metrics = metrics
    }

    @discardableResult
    func reportTerminalIfNeeded(
        outcome: FoodFlowTerminalOutcome,
        requestOutcome: FoodFlowRequestOutcome,
        extraMetadata: [String: String] = [:]
    ) -> Task<Void, Never>? {
        guard !didReportTerminal else { return nil }
        didReportTerminal = true
        let finalMetrics = metrics
        let entryMode = self.entryMode
        let context = requestContext
            .withItemCount(max(finalMetrics.resolvedItemCount, finalMetrics.parseItemCount))
            .withOutcome(requestOutcome.rawValue)
        return Task {
            await BackendRequestTracing.$current.withValue(context) {
                await FoodFlowTelemetry.sendSummary(
                    metrics: finalMetrics,
                    flowOrigin: .describe,
                    entryMode: entryMode,
                    terminalOutcome: outcome,
                    requestOutcome: requestOutcome,
                    extraMetadata: extraMetadata
                )
            }
        }
    }
}

// MARK: - MealTime

enum MealTime: String, CaseIterable {
    case breakfast, lunch, snacks, dinner

    static let ordered: [MealTime] = [.breakfast, .lunch, .snacks, .dinner]
}
