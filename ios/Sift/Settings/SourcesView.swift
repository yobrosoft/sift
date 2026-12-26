import SwiftUI
import SiftCore

struct SourcesView: View {
    @Environment(AppModel.self) private var model

    @State private var kind: SourceKind = .x
    @State private var identifier = ""
    @State private var addError: String?

    var body: some View {
        List {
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
}
