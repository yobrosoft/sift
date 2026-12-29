import SwiftUI
import SiftCore

struct SourcesView: View {
    @Environment(AppModel.self) private var model

    @State private var kind: SourceKind = .x
    @State private var identifier = ""
    @State private var addError: String?
    @State private var xBearerTokenDraft = ""
    @State private var xTokenError: String?
    @State private var xTokenSavedMessage: String?

    var body: some View {
        List {
            xAPISection

            Section {
                Picker("Source", selection: $kind) {
                    ForEach(SourceKind.allCases, id: \.self) { sourceKind in
                        Text(sourceKind.displayName).tag(sourceKind)
                    }
                }
                TextField(kind.inputPlaceholder, text: $identifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: identifier) { _, _ in
                        addError = nil
                    }
                    .onChange(of: kind) { _, _ in
                        addError = nil
                    }
                if let addError {
                    Text(addError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button("Add") {
                    addSource()
                }
                .disabled(identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Add Source")
            } footer: {
                Text("Handles and topics are saved on this device. Tokens and keys are never stored here.")
            }

            if model.feedSources.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Sources",
                        systemImage: "dot.radiowaves.left.and.right",
                        description: Text("Add an X handle, Hacker News feed, or YouTube channel to follow.")
                    )
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(model.feedSources) { source in
                        sourceRow(source)
                    }
                    .onDelete { offsets in
                        let ids = offsets.compactMap { index in
                            model.feedSources.indices.contains(index) ? model.feedSources[index].id : nil
                        }
                        for id in ids {
                            model.deleteSource(id: id)
                        }
                    }
                } header: {
                    Text("Saved")
                }
            }
        }
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.reloadXCredentialState()
        }
        .onDisappear {
            xBearerTokenDraft = ""
            xTokenError = nil
            xTokenSavedMessage = nil
        }
    }

    private var xAPISection: some View {
        Section {
            HStack {
                Text("X API Bearer Token")
                Spacer()
                Text(model.xBearerTokenConfigured ? "Configured" : "Not configured")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(model.xBearerTokenConfigured ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                    )
                    .foregroundStyle(model.xBearerTokenConfigured ? Color.green : Color.orange)
                    .accessibilityLabel(model.xBearerTokenConfigured ? "Configured" : "Not configured")
            }

            SecureField("Bearer Token", text: $xBearerTokenDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .onChange(of: xBearerTokenDraft) { _, _ in
                    xTokenError = nil
                    xTokenSavedMessage = nil
                }

            if let xTokenError {
                Text(xTokenError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let xTokenSavedMessage {
                Text(xTokenSavedMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button(model.xBearerTokenConfigured ? "Update" : "Save") {
                saveXBearerToken()
            }
            .disabled(xBearerTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if model.xBearerTokenConfigured {
                Button("Clear", role: .destructive) {
                    model.clearXBearerToken()
                    xBearerTokenDraft = ""
                    xTokenError = nil
                    xTokenSavedMessage = "Token cleared."
                }
            }

            Picker("X refresh cadence", selection: cadenceBinding) {
                ForEach(XRefreshCadence.allCases, id: \.rawValue) { cadence in
                    Text(cadence.title).tag(cadence)
                }
            }

            if let notice = model.xSourceNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityLabel(notice)
            }
        } header: {
            Text("X API")
        } footer: {
            Text("X runs on its own conservative cadence, separate from the 7-minute feed poll, to keep pay-per-read spend predictable. The Bearer Token stays in the Keychain on this device and is never shown again.")
        }
    }

    private var cadenceBinding: Binding<XRefreshCadence> {
        Binding(
            get: { model.xRefreshCadence },
            set: { model.setXRefreshCadence($0) }
        )
    }

    private func sourceRow(_ source: FeedSource) -> some View {
        HStack(spacing: 12) {
            PlatformBadge(platform: source.kind.platform)
            Text(source.identifier)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: enabledBinding(for: source))
                .labelsHidden()
        }
        .accessibilityElement(children: .combine)
    }

    private func enabledBinding(for source: FeedSource) -> Binding<Bool> {
        Binding(
            get: {
                model.feedSources.first(where: { $0.id == source.id })?.isEnabled ?? source.isEnabled
            },
            set: { newValue in
                let current = model.feedSources.first(where: { $0.id == source.id })?.isEnabled ?? source.isEnabled
                if newValue != current {
                    model.toggleSource(id: source.id)
                }
            }
        )
    }

    private func addSource() {
        addError = nil
        do {
            _ = try model.addSource(kind: kind, identifier: identifier)
            identifier = ""
        } catch {
            addError = error.localizedDescription
        }
    }

    private func saveXBearerToken() {
        xTokenError = nil
        xTokenSavedMessage = nil
        guard model.saveXBearerToken(xBearerTokenDraft) else {
            xTokenError = xBearerTokenSaveFailureMessage(for: xBearerTokenDraft)
            return
        }
        xBearerTokenDraft = ""
        xTokenSavedMessage = "Token saved."
    }

    private func xBearerTokenSaveFailureMessage(for raw: String) -> String {
        if !model.isSignedIn || model.feedSourcesUserID == nil {
            return XBearerTokenSaveError.notSignedIn.localizedDescription
        }
        guard let token = XBearerToken.normalized(raw) else {
            return XBearerTokenSaveError.empty.localizedDescription
        }
        if token.count > XSourceNotice.maxBearerTokenLength {
            return XBearerTokenSaveError.tooLong.localizedDescription
        }
        return "Could not save the X API Bearer Token."
    }
}
