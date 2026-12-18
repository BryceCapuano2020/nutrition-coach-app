import SwiftUI
import UIKit

struct APISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var backendStatus = "Checking backend..."
    @State private var backendDetail = ""
    @State private var chatModel = Config.chatModel
    @State private var subModel = Config.subModel
    #if DEBUG
    @State private var installIDOverride = Config.debugInstallIDOverride ?? ""
    #endif

    var body: some View {
        Form {
            Section("Beta Access") {
                LabeledContent("Backend Status", value: backendStatus)
                if !backendDetail.isEmpty {
                    Text(backendDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !Config.testerLabel.isEmpty {
                    LabeledContent("Tester Label", value: Config.testerLabel)
                }
                Button("Refresh Status") {
                    Task { await refreshStatus() }
                }
            }

            Section("App") {
                LabeledContent("Install ID", value: Config.userID)
                Button("Copy Install ID") {
                    UIPasteboard.general.string = Config.userID
                }
                LabeledContent("Version", value: "\(Config.appVersion) (\(Config.buildNumber))")
                LabeledContent("Platform", value: Config.platform.uppercased())
                Button("Copy Diagnostics") {
                    UIPasteboard.general.string = """
                    install_id=\(Config.userID)
                    tester_label=\(Config.testerLabel.isEmpty ? "unassigned" : Config.testerLabel)
                    version=\(Config.appVersion)
                    build=\(Config.buildNumber)
                    platform=\(Config.platform)
                    backend_status=\(backendStatus)
                    """
                }
            }

            Section("Privacy") {
                Text("This beta build uses app-managed credentials. Diagnostics include install/build metadata and sanitized error events, not raw meal or chat content.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            #if DEBUG
            Section("Debug") {
                Button("Reset Onboarding") {
                    Config.hasCompletedOnboarding = false
                }
                .foregroundStyle(.orange)
            }

            Section("Debug Model Overrides") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Install ID Override").font(.caption).foregroundColor(.secondary)
                    TextField("Paste approved install ID", text: $installIDOverride)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Text("When set, the app sends this ID to the backend instead of the local generated one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chat Model").font(.caption).foregroundColor(.secondary)
                    TextField("", text: $chatModel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sub Model").font(.caption).foregroundColor(.secondary)
                    TextField("", text: $subModel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            #endif
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if DEBUG
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    Config.setDebugInstallIDOverride(installIDOverride)
                    Config.setDebugModels(chat: chatModel, sub: subModel)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
            #endif
        }
        .task { await refreshStatus() }
    }

    private func refreshStatus() async {
        do {
            let status = try await BackendService.fetchRegistrationStatus()
            backendStatus = status.registered ? "Connected" : "Not registered"
            if let registeredAt = status.registeredAt {
                backendDetail = "Registered at \(registeredAt)"
            } else if let testerLabel = status.testerLabel, !testerLabel.isEmpty {
                backendDetail = "Assigned to \(testerLabel)"
            } else {
                backendDetail = ""
            }
        } catch {
            backendStatus = "Unavailable"
            backendDetail = (error as? LocalizedError)?.errorDescription ?? "Could not reach the backend."
            await BackendService.sendClientEvent(
                .registrationStatusCheckFailed,
                metadata: ["error": String(describing: error)]
            )
        }
    }
}
