import Foundation
import FirebaseCrashlytics

enum BackendRequestRole: String, Sendable {
    case chat
    case describe
    case submodel
}

struct BackendRequestContext: Sendable {
    let turnID: String
    let rootTurnID: String
    let requestRole: BackendRequestRole
    let requestKind: String?
    let promptMode: String?
    let historyCount: Int?
    let toolCountExposed: Int?
    let itemCount: Int?
    let requestOutcome: String?

    init(
        turnID: String,
        rootTurnID: String? = nil,
        requestRole: BackendRequestRole,
        requestKind: String? = nil,
        promptMode: String? = nil,
        historyCount: Int? = nil,
        toolCountExposed: Int? = nil,
        itemCount: Int? = nil,
        requestOutcome: String? = nil
    ) {
        self.turnID = turnID
        self.rootTurnID = rootTurnID ?? turnID
        self.requestRole = requestRole
        self.requestKind = requestKind
        self.promptMode = promptMode
        self.historyCount = historyCount
        self.toolCountExposed = toolCountExposed
        self.itemCount = itemCount
        self.requestOutcome = requestOutcome
    }

    var parentTurnID: String? {
        turnID == rootTurnID ? nil : rootTurnID
    }

    func child(role: BackendRequestRole) -> BackendRequestContext {
        BackendRequestContext(
            turnID: UUID().uuidString,
            rootTurnID: rootTurnID,
            requestRole: role,
            requestKind: requestKind,
            promptMode: promptMode,
            historyCount: historyCount,
            toolCountExposed: toolCountExposed,
            itemCount: itemCount,
            requestOutcome: requestOutcome
        )
    }

    func withItemCount(_ itemCount: Int?) -> BackendRequestContext {
        BackendRequestContext(
            turnID: turnID,
            rootTurnID: rootTurnID,
            requestRole: requestRole,
            requestKind: requestKind,
            promptMode: promptMode,
            historyCount: historyCount,
            toolCountExposed: toolCountExposed,
            itemCount: itemCount,
            requestOutcome: requestOutcome
        )
    }

    func withOutcome(_ requestOutcome: String?) -> BackendRequestContext {
        BackendRequestContext(
            turnID: turnID,
            rootTurnID: rootTurnID,
            requestRole: requestRole,
            requestKind: requestKind,
            promptMode: promptMode,
            historyCount: historyCount,
            toolCountExposed: toolCountExposed,
            itemCount: itemCount,
            requestOutcome: requestOutcome
        )
    }
}

enum BackendRequestTracing {
    @TaskLocal static var current: BackendRequestContext?
}

struct BackendRegistrationStatus: Decodable {
    let registered: Bool
    let testerLabel: String?
    let registeredAt: String?
}

enum BackendServiceError: LocalizedError {
    case invalidInviteCode
    case unauthorized
    case malformedResponse
    case server(message: String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .invalidInviteCode:
            return "That invite code wasn't recognized."
        case .unauthorized:
            return "This beta build isn't registered for backend access."
        case .malformedResponse:
            return "The backend returned an unexpected response."
        case .server(let message):
            return message
        case .unavailable:
            return "The backend is unavailable right now."
        }
    }
}

enum ClientEventType: String, Sendable {
    case onboardingRegistrationFailed = "onboarding_registration_failed"
    case appLaunchSetupFailed = "app_launch_setup_failed"
    case appLaunchResetPerformed = "app_launch_reset_performed"
    case notificationHandlingFailed = "notification_handling_failed"
    case deleteMessageFailed = "delete_message_failed"
    case manageCacheFailed = "manage_cache_failed"
    case updateRoutineFailed = "update_routine_failed"
    case correctionFailed = "correction_failed"
    case clearTodayFailed = "clear_today_failed"
    case registrationStatusCheckFailed = "registration_status_check_failed"
    case foodPipelineSummary = "food_pipeline_summary"
    case foodPipelineError = "food_pipeline_error"
    case correctionPathChosen = "correction_path_chosen"
    case toolSafetyWarning = "tool_safety_warning"
    case uiMainThreadBlocked = "ui_main_thread_blocked"

    var crashlyticsCode: Int {
        switch self {
        case .onboardingRegistrationFailed:     return 1
        case .appLaunchSetupFailed:             return 2
        case .appLaunchResetPerformed:          return 3
        case .notificationHandlingFailed:       return 4
        case .deleteMessageFailed:              return 5
        case .manageCacheFailed:                return 6
        case .updateRoutineFailed:              return 7
        case .correctionFailed:                 return 8
        case .clearTodayFailed:                 return 9
        case .registrationStatusCheckFailed:    return 10
        case .foodPipelineSummary:              return 11
        case .foodPipelineError:                return 12
        case .correctionPathChosen:             return 13
        case .toolSafetyWarning:                return 14
        case .uiMainThreadBlocked:              return 15
        }
    }
}

enum BackendService {
    private static let decoder = JSONDecoder()

#if DEBUG
    static var _testClientEventSink: (@Sendable (_ type: ClientEventType, _ metadata: [String: String]) async -> Void)?
#endif

    static func registrationURL() -> URL {
        Config.backendBaseURL
            .appendingPathComponent("api")
            .appendingPathComponent("v1")
            .appendingPathComponent("register")
    }

    static func clientEventsURL() -> URL {
        Config.backendBaseURL
            .appendingPathComponent("api")
            .appendingPathComponent("v1")
            .appendingPathComponent("client-events")
    }

    static func prepareRequest(url: URL, method: String = "GET", contentType: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(Config.userID, forHTTPHeaderField: "X-User-ID")
        request.setValue(Config.appVersion, forHTTPHeaderField: "X-App-Version")
        request.setValue(Config.buildNumber, forHTTPHeaderField: "X-Build-Number")
        request.setValue(Config.platform, forHTTPHeaderField: "X-Platform")
        if let context = BackendRequestTracing.current {
            request.setValue(context.turnID, forHTTPHeaderField: "X-Turn-ID")
            if let parentTurnID = context.parentTurnID {
                request.setValue(parentTurnID, forHTTPHeaderField: "X-Parent-Turn-ID")
            }
            request.setValue(context.requestRole.rawValue, forHTTPHeaderField: "X-Request-Role")
            if let requestKind = context.requestKind {
                request.setValue(requestKind, forHTTPHeaderField: "X-Request-Kind")
            }
            if let promptMode = context.promptMode {
                request.setValue(promptMode, forHTTPHeaderField: "X-Prompt-Mode")
            }
            if let historyCount = context.historyCount {
                request.setValue(String(historyCount), forHTTPHeaderField: "X-History-Count")
            }
            if let toolCountExposed = context.toolCountExposed {
                request.setValue(String(toolCountExposed), forHTTPHeaderField: "X-Tool-Count-Exposed")
            }
            if let itemCount = context.itemCount {
                request.setValue(String(itemCount), forHTTPHeaderField: "X-Item-Count")
            }
            if let requestOutcome = context.requestOutcome {
                request.setValue(requestOutcome, forHTTPHeaderField: "X-Request-Outcome")
            }
        }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    static func register(inviteCode: String) async throws -> BackendRegistrationStatus {
        var request = prepareRequest(url: registrationURL(), method: "POST", contentType: "application/json")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["inviteCode": inviteCode])
        let status = try await decodeRegistrationStatus(request)
        if let label = status.testerLabel, !label.isEmpty {
            Config.testerLabel = label
        }
        return status
    }

    static func fetchRegistrationStatus() async throws -> BackendRegistrationStatus {
        let request = prepareRequest(url: registrationURL(), method: "GET")
        let status = try await decodeRegistrationStatus(request)
        if let label = status.testerLabel, !label.isEmpty {
            Config.testerLabel = label
        }
        return status
    }

    static func sendClientEvent(_ type: ClientEventType, metadata: [String: String] = [:]) async {
        var request = prepareRequest(url: clientEventsURL(), method: "POST", contentType: "application/json")
        var eventMetadata = metadata
        if let context = BackendRequestTracing.current {
            eventMetadata["turn_id"] = context.rootTurnID
            eventMetadata["request_role"] = context.requestRole.rawValue
            if let requestKind = context.requestKind {
                eventMetadata["request_kind"] = requestKind
            }
            if let promptMode = context.promptMode {
                eventMetadata["prompt_mode"] = promptMode
            }
            if let historyCount = context.historyCount {
                eventMetadata["history_count"] = String(historyCount)
            }
            if let toolCountExposed = context.toolCountExposed {
                eventMetadata["tool_count_exposed"] = String(toolCountExposed)
            }
            if let itemCount = context.itemCount {
                eventMetadata["item_count"] = String(itemCount)
            }
            if let requestOutcome = context.requestOutcome {
                eventMetadata["request_outcome"] = requestOutcome
            }
        }
        let sanitizedMetadata = sanitize(eventMetadata)
#if DEBUG
        if let sink = _testClientEventSink {
            await sink(type, sanitizedMetadata)
            return
        }
#endif
        let payload: [String: Any] = [
            "eventType": type.rawValue,
            "metadata": sanitizedMetadata,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: request)

        let userInfo = sanitizedMetadata.merging(["eventType": type.rawValue]) { $1 }
        let error = NSError(
            domain: "com.example.NutritionCoachApp",
            code: type.crashlyticsCode,
            userInfo: userInfo
        )
        Crashlytics.crashlytics().record(error: error)
    }

    private static func decodeRegistrationStatus(_ request: URLRequest) async throws -> BackendRegistrationStatus {
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200:
            guard let status = try? decoder.decode(BackendRegistrationStatus.self, from: data) else {
                throw BackendServiceError.malformedResponse
            }
            return status
        case 401, 403:
            if request.httpMethod == "POST" {
                throw BackendServiceError.invalidInviteCode
            }
            throw BackendServiceError.unauthorized
        default:
            let message = parseMessage(from: data) ?? "Backend registration failed."
            throw BackendServiceError.server(message: message)
        }
    }

    static func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BackendServiceError.malformedResponse }
            return (data, http)
        } catch let error as BackendServiceError {
            throw error
        } catch let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost || error.code == .timedOut {
            throw BackendServiceError.unavailable
        } catch {
            throw BackendServiceError.unavailable
        }
    }

    static func parseMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let message = json["message"] as? String { return message }
        if let error = json["error"] as? String { return error }
        return nil
    }

    private static func sanitize(_ metadata: [String: String]) -> [String: String] {
        var sanitized: [String: String] = [:]
        for (key, value) in metadata {
            let trimmedKey = String(key.prefix(64))
            let compactValue = value
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            sanitized[trimmedKey] = String(compactValue.prefix(200))
        }
        return sanitized
    }
}
