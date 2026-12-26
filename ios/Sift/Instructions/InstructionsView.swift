import SwiftUI
import SiftCore

struct InstructionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $model.instructionsDraft)
                        .frame(minHeight: 220)
                        .disabled(!model.isConfigured)
                } header: {
                    Text("Curator instructions")
                } footer: {
                    Text("Plain-text topics, tone, and safety rules used when new posts are curated.")
                }

                Section {
                    Toggle("Refresh after save", isOn: $model.triggerRefreshOnSave)
                        .disabled(!model.isConfigured)
                } footer: {
                    if model.isCoolingDown, let label = model.cooldownLabel {
                        Text("\(label). Saving still keeps your instructions if a refresh cannot start.")
                    } else {
                        Text("Asks the curator to fetch and approve new posts after the save.")
                    }
                }

                if let status = model.instructionsStatus {
                    Section {
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }

                if case .failed(let message) = model.instructionsState, model.instructionsStatus == nil {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                    }
                }

                if model.isSignedIn {
                    Section {
                        Button("Sign Out", role: .destructive) {
                            Task { await model.signOut() }
                        }
                    }
                }
            }
            .navigationTitle("Instructions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await model.saveInstructions() }
                    }
                    .disabled(!model.isConfigured || model.instructionsState == .loading)
                }
            }
            .overlay {
                if model.instructionsState == .loading && model.instructions == nil {
                    ProgressView()
                }
            }
            .task {
                if model.isConfigured {
                    await model.loadInstructions()
                }
            }
        }
    }
}
