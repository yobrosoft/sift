import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var editorFocused: Bool

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("What should Sift curate for you?")
                    .font(.title2.weight(.semibold))

                Text("Describe the topics, sources, and tone you want in your feed. You can change this later.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $model.onboardingDraft)
                        .focused($editorFocused)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if model.onboardingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("For example: Swift and iOS engineering, climate research, and thoughtful product design. Skip outrage bait.")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }

                if let error = model.onboardingError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await model.saveOnboardingPreferences() }
                } label: {
                    if model.isSavingOnboarding {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Save & Continue")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isSavingOnboarding || trimmedDraft.isEmpty)
            }
            .padding(20)
            .navigationTitle("Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sign Out", role: .destructive) {
                        Task { await model.signOut() }
                    }
                    .disabled(model.isSavingOnboarding)
                }
            }
            .onAppear {
                editorFocused = true
            }
        }
    }

    private var trimmedDraft: String {
        model.onboardingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
