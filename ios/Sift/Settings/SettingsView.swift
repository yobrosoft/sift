import SwiftUI
import SiftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var baseURLString = ""
    @State private var errorMessage: String?
    @State private var savedMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if model.isSignedIn {
                    Section {
                        Button("Sign Out", role: .destructive) {
                            Task { await model.signOut() }
                        }
                    } footer: {
                        Text("Signs out on this device even if the backend cannot be reached.")
                    }
                }

                Section {
                    TextField(SiftAPIConfiguration.defaultBaseURLString, text: $baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Reset to Default") {
                        resetToDefault()
                    }
                    .disabled(isUsingDefaultURL)
                } header: {
                    Text("Server")
                } footer: {
                    Text("Optional override for development and testing. Leave this as the default unless you are pointing Sift at another backend.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                if let savedMessage {
                    Section {
                        Text(savedMessage)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .onAppear {
                baseURLString = model.settings.baseURLString
            }
        }
    }

    private var isUsingDefaultURL: Bool {
        SiftAPIConfiguration.isDefaultBaseURL(baseURLString)
            || baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        errorMessage = nil
        savedMessage = nil
        Task {
            do {
                let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    _ = try SiftAPIConfiguration.parse(baseURLString: trimmed)
                }
                try await model.saveSettings(baseURLString: baseURLString)
                baseURLString = model.settings.baseURLString
                savedMessage = "Saved."
                await model.bootstrap()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resetToDefault() {
        errorMessage = nil
        savedMessage = nil
        baseURLString = SiftAPIConfiguration.defaultBaseURLString
        Task {
            do {
                try await model.saveSettings(baseURLString: "")
                baseURLString = model.settings.baseURLString
                savedMessage = "Using the default server."
                await model.bootstrap()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
