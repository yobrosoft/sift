import SwiftUI
import SiftCore

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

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
                let activeSources = model.feedSources.filter { !$0.isArchived }
                let archivedSources = model.feedSources.filter(\.isArchived)
                if !activeSources.isEmpty {
                    Section {
                        ForEach(activeSources) { source in
                            sourceRow(source)
                        }
                        .onDelete { offsets in
                            let ids = offsets.compactMap { index in
                                activeSources.indices.contains(index) ? activeSources[index].id : nil
                            }
                            for id in ids {
                                model.deleteSource(id: id)
                            }
                        }
                    } header: {
                        Text("Saved")
                    }
                }
                if !archivedSources.isEmpty {
                    Section {
                        ForEach(archivedSources) { source in
                            sourceRow(source)
                        }
                        .onDelete { offsets in
                            let ids = offsets.compactMap { index in
                                archivedSources.indices.contains(index) ? archivedSources[index].id : nil
                            }
                            for id in ids {
                                model.deleteSource(id: id)
                            }
                        }
                    } header: {
                        Text("Archived")
                    } footer: {
                        Text("Low-engagement generated sources are archived automatically. Turn a source back on to restore it to Saved.")
                    }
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
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(model.xBearerTokenConfigured ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                    )
                    .foregroundStyle(model.xBearerTokenConfigured ? Color.green : Color.orange)
                    .accessibilityLabel(model.xBearerTokenConfigured ? "Configured" : "Not configured")
            }

            HStack {
                Toggle("Pause X", isOn: pauseBinding)
                if model.xSpendSettings.paused {
                    pausedBadge
                }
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

            Picker("Daily post-read cap", selection: dailyCapBinding) {
                Text("Off").tag(Optional<Int>.none)
                ForEach(XSpendSettings.allowedDailyPostReadCaps, id: \.self) { cap in
                    Text("\(cap) posts/day").tag(Optional(cap))
                }
            }

            Text(model.xDailyPostReadSummary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(model.xDailyPostReadSummary)

            Picker("Posts per batch", selection: postsPerBatchBinding) {
                ForEach(XSpendSettings.allowedPostsPerBatch, id: \.self) { value in
                    Text("\(value)").tag(value)
                }
            }

            Picker("Batches per refresh", selection: batchesPerRefreshBinding) {
                ForEach(XSpendSettings.allowedBatchesPerRefresh, id: \.self) { value in
                    Text("\(value)").tag(value)
                }
            }

            Picker("Max auto-promoted X sources", selection: maxGeneratedXBinding) {
                Text("Off").tag(0)
                ForEach(XSpendSettings.allowedMaxGeneratedXSources.filter { $0 > 0 }, id: \.self) { value in
                    Text("\(value)").tag(value)
                }
            }

            Toggle("Include reply parents", isOn: includeReplyParentsBinding)
            Toggle("Include media", isOn: includeMediaBinding)

            if let notice = model.xSourceNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityLabel(notice)
            }
        } header: {
            Text("X API")
        } footer: {
            Text("X runs on its own conservative cadence, separate from the 7-minute feed poll, to keep pay-per-read spend predictable. Pause X stops every X API call, including manual refresh. Daily caps reset at UTC midnight. The Bearer Token stays in the Keychain on this device and is never shown again.")
        }
    }

    private var cadenceBinding: Binding<XRefreshCadence> {
        Binding(
            get: { model.xRefreshCadence },
            set: { model.setXRefreshCadence($0) }
        )
    }

    private var pauseBinding: Binding<Bool> {
        Binding(
            get: { model.xSpendSettings.paused },
            set: { model.setXFetchPaused($0) }
        )
    }

    private var dailyCapBinding: Binding<Int?> {
        Binding(
            get: { model.xSpendSettings.dailyPostReadCap },
            set: { model.setXDailyPostReadCap($0) }
        )
    }

    private var postsPerBatchBinding: Binding<Int> {
        Binding(
            get: { model.xSpendSettings.postsPerBatch },
            set: { model.setXPostsPerBatch($0) }
        )
    }

    private var batchesPerRefreshBinding: Binding<Int> {
        Binding(
            get: { model.xSpendSettings.batchesPerRefresh },
            set: { model.setXBatchesPerRefresh($0) }
        )
    }

    private var maxGeneratedXBinding: Binding<Int> {
        Binding(
            get: { model.xSpendSettings.maxGeneratedXSources },
            set: { model.setXMaxGeneratedXSources($0) }
        )
    }

    private var includeReplyParentsBinding: Binding<Bool> {
        Binding(
            get: { model.xSpendSettings.includeReplyParents },
            set: { model.setXIncludeReplyParents($0) }
        )
    }

    private var includeMediaBinding: Binding<Bool> {
        Binding(
            get: { model.xSpendSettings.includeMedia },
            set: { model.setXIncludeMedia($0) }
        )
    }

    private var pausedBadge: some View {
        Text("Paused")
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(pausedBadgeFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(pausedBadgeForeground.opacity(0.55), lineWidth: 1)
            )
            .foregroundStyle(pausedBadgeForeground)
            .accessibilityLabel("Paused")
    }

    private var pausedBadgeFill: Color {
        colorScheme == .dark
            ? Color.orange.opacity(0.32)
            : Color.orange.opacity(0.22)
    }

    private var pausedBadgeForeground: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.78, blue: 0.38)
            : Color(red: 0.62, green: 0.28, blue: 0.0)
    }

    private func sourceRow(_ source: FeedSource) -> some View {
        HStack(spacing: 12) {
            PlatformBadge(platform: source.kind.platform)
            Text(source.identifier)
                .lineLimit(1)
                .layoutPriority(1)
            if source.isGenerated {
                generatedBadge
            }
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: enabledBinding(for: source))
                .labelsHidden()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(sourceAccessibilityLabel(source))
    }

    private var generatedBadge: some View {
        Text("Generated")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.accentColor.opacity(0.20))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
            )
            .foregroundStyle(Color.accentColor)
            .accessibilityHidden(true)
    }

    private func sourceAccessibilityLabel(_ source: FeedSource) -> String {
        var parts = [source.kind.displayName, source.identifier]
        if source.isGenerated {
            parts.append("Generated")
        }
        if source.isArchived {
            parts.append("Archived")
        }
        parts.append(source.isEnabled ? "Enabled" : "Disabled")
        return parts.joined(separator: ", ")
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
        if let failure = model.saveXBearerTokenFailureMessage(xBearerTokenDraft) {
            xTokenError = failure
            return
        }
        xBearerTokenDraft = ""
        xTokenSavedMessage = "Token saved."
    }
}
