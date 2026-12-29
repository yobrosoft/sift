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
                    Picker("Decision Model", selection: decisionModelBinding) {
                        ForEach(DecisionModelMode.allCases, id: \.rawValue) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } header: {
                    Text("Decision Model")
                } footer: {
                    decisionModelFooter
                }

                Section {
                    Picker("Fetch mix", selection: schedulerPresetBinding) {
                        ForEach(SchedulerPreset.allCases, id: \.rawValue) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .disabled(!model.isSignedIn)
                } header: {
                    Text("Discovery Mix")
                } footer: {
                    Text(model.schedulerPreset.subtitle + ". Lead scores decay with a 3-day half-life and stay on this device.")
                }

                Section {
                    NavigationLink {
                        SourcesView()
                    } label: {
                        HStack {
                            Text("Sources")
                            Spacer()
                            Text(model.sourceCountLabel)
                                .foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        InstructionsView()
                    } label: {
                        Text("Instructions")
                    }
                } footer: {
                    Text("Enabled sources over the total saved. Add X, Hacker News, and YouTube handles or topics. Instructions tell the curator what to keep.")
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

                if model.isSignedIn {
                    Section {
                        Button("Sign Out", role: .destructive) {
                            Task { await model.signOut() }
                        }
                    } footer: {
                        Text("Signs out on this device even if the backend cannot be reached.")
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

    private var decisionModelBinding: Binding<DecisionModelMode> {
        Binding(
            get: { model.decisionModelMode },
            set: { model.setDecisionModelMode($0) }
        )
    }

    private var schedulerPresetBinding: Binding<SchedulerPreset> {
        Binding(
            get: { model.schedulerPreset },
            set: { model.setSchedulerPreset($0) }
        )
    }

    @ViewBuilder
    private var decisionModelFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.decisionModelMode.subtitle)
            if let reason = DecisionModelAvailability.current().unavailableReason {
                Text(reason)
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
