import Foundation

enum Config {
    static let backendBaseURL = URL(string: "https://your-worker.example.workers.dev")!
    static let defaultChatModel = "google/gemini-3-flash-preview"
    static let defaultSubModel = "google/gemini-2.5-flash-lite"
    static let defaultNutritionModel = "google/gemini-3-flash-preview"
    #if DEBUG
    private static let debugInstallIDOverrideKey = "debug_install_id_override"
    #endif

    static var chatModel: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "debug_coach_model") ?? defaultChatModel
        #else
        defaultChatModel
        #endif
    }

    static var subModel: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "debug_sub_model") ?? defaultSubModel
        #else
        defaultSubModel
        #endif
    }

    static var nutritionModel: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "debug_nutrition_model") ?? defaultNutritionModel
        #else
        defaultNutritionModel
        #endif
    }

    #if DEBUG
    static func setDebugModels(chat: String, sub: String, nutrition: String? = nil) {
        UserDefaults.standard.set(chat, forKey: "debug_coach_model")
        UserDefaults.standard.set(sub, forKey: "debug_sub_model")
        if let nutrition { UserDefaults.standard.set(nutrition, forKey: "debug_nutrition_model") }
    }
    #endif

    static var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "has_completed_onboarding") }
        set { UserDefaults.standard.set(newValue, forKey: "has_completed_onboarding") }
    }

    private static var persistedUserID: String {
        if let id = UserDefaults.standard.string(forKey: "userID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "userID")
        return id
    }

    static var userID: String {
        #if DEBUG
        if let override = debugInstallIDOverride {
            return override
        }
        #endif
        return persistedUserID
    }

    static var testerLabel: String {
        get { UserDefaults.standard.string(forKey: "tester_label") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "tester_label") }
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static let platform = "ios"

    #if DEBUG
    static var debugInstallIDOverride: String? {
        let trimmed = (UserDefaults.standard.string(forKey: debugInstallIDOverrideKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func setDebugInstallIDOverride(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: debugInstallIDOverrideKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: debugInstallIDOverrideKey)
        }
    }
    #endif
}
