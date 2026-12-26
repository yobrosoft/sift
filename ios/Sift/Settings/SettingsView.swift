import SwiftUI
import SiftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var baseURLString = ""
    @State private var apiKey = ""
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
                    SecureField("API key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Backend")
                } footer: {
                    Text("The API key is stored in the iOS Keychain. The backend URL is stored on this device.")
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
                apiKey = model.settings.apiKey
            }
        }
    }

    private func save() {
        errorMessage = nil
        savedMessage = nil
        do {
            if !baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try SiftAPIConfiguration.parse(baseURLString: baseURLString, apiKey: apiKey)
            }
            try model.saveSettings(baseURLString: baseURLString, apiKey: apiKey)
            savedMessage = "Saved."
            Task { await model.bootstrap() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
