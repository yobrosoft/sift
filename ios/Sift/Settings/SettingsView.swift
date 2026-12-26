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
                Section {
                    TextField("https://sift.example.com", text: $baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Backend")
                } footer: {
                    Text("The backend URL is stored on this device. Refresh tokens stay in the iOS Keychain.")
                }

                if model.isSignedIn {
                    Section {
                        Button("Sign Out", role: .destructive) {
                            Task { await model.signOut() }
                        }
                    } footer: {
                        Text("Signs out on this device even if the backend cannot be reached.")
                    }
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

    private func save() {
        errorMessage = nil
        savedMessage = nil
        Task {
            do {
                if !baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = try SiftAPIConfiguration.parse(baseURLString: baseURLString)
                }
                try await model.saveSettings(baseURLString: baseURLString)
                savedMessage = "Saved."
                await model.bootstrap()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
