import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    var enabledSourceCount: Int {
        feedSources.filter(\.isSchedulable).count
    }

    var sourceCountLabel: String {
        "\(enabledSourceCount)/\(feedSources.count)"
    }

    func setDecisionModelMode(_ mode: DecisionModelMode) {
        if mode != decisionModelMode {
            cancelOnDeviceRefresh(clearStatus: true)
        }
        settingsStore.saveDecisionModelMode(mode)
        decisionModelMode = mode
    }

    @discardableResult
    func addSource(kind: SourceKind, identifier: String) throws -> FeedSource {
        guard let userID = feedSourcesUserID else {
            throw FeedSourceError.notSignedIn
        }
        if isDuplicateSource(kind: kind, identifier: identifier) {
            throw FeedSourceError.duplicate
        }
        let source = try settingsStore.addSource(
            kind: kind,
            identifier: identifier,
            forUserID: userID,
            youtubeAliases: youtubeAliasMap()
        )
        feedSources = settingsStore.feedSources(forUserID: userID)
        reviveLeadForManualSource(source)
        refreshXSourceNoticeForCurrentConfiguration()
        return source
    }

    func toggleSource(id: UUID) {
        guard let userID = feedSourcesUserID else {
            bannerError = FeedSourceError.notSignedIn.localizedDescription
            return
        }
        do {
            try settingsStore.toggleSource(id: id, forUserID: userID)
            feedSources = settingsStore.feedSources(forUserID: userID)
            refreshXSourceNoticeForCurrentConfiguration()
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func deleteSource(id: UUID) {
        guard let userID = feedSourcesUserID else {
            bannerError = FeedSourceError.notSignedIn.localizedDescription
            return
        }
        let removed = feedSources.first(where: { $0.id == id })
        do {
            try settingsStore.deleteSource(id: id, forUserID: userID)
            feedSources = settingsStore.feedSources(forUserID: userID)
            if let removed {
                recordSourceRemoval(removed)
                invalidateYouTubeHandleCache(for: removed)
            }
            refreshXSourceNoticeForCurrentConfiguration()
        } catch {
            bannerError = error.localizedDescription
        }
    }

    /// Drops a cached `@handle -> UC…` mapping after a YouTube source is edited or removed.
    func invalidateYouTubeHandleCache(for source: FeedSource) {
        guard source.kind == .youtube else { return }
        youtubeHandleChannelIDStore.invalidate(handle: source.identifier)
    }

    /// Replaces a saved source identifier and invalidates any stale YouTube handle cache entry.
    @discardableResult
    func updateSource(id: UUID, identifier: String) throws -> FeedSource {
        guard let userID = feedSourcesUserID else {
            throw FeedSourceError.notSignedIn
        }
        guard let existing = feedSources.first(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        let updated = try settingsStore.updateSource(id: id, identifier: identifier, forUserID: userID)
        feedSources = settingsStore.feedSources(forUserID: userID)
        if existing.kind == .youtube,
           FeedSource.normalizedIdentifier(for: existing.identifier)
            != FeedSource.normalizedIdentifier(for: updated.identifier) {
            invalidateYouTubeHandleCache(for: existing)
        }
        refreshXSourceNoticeForCurrentConfiguration()
        return updated
    }

    var isUsingCustomServerURL: Bool {
        !SiftAPIConfiguration.isDefaultBaseURL(settings.baseURLString)
    }

    func saveSettings(baseURLString: String) async throws {
        let resolved = SiftAPIConfiguration.resolvedBaseURLString(baseURLString)
        _ = try SiftAPIConfiguration.parse(baseURLString: resolved)
        let previous = SiftAPIConfiguration.normalizedBaseURLString(settings.baseURLString)
        let next = SiftAPIConfiguration.normalizedBaseURLString(resolved)
        let urlChanged = previous != next
        if urlChanged {
            await configureAuthSession()
            await authSession.logout()
            applySignedOutState(message: nil)
            settingsGeneration += 1
            feedGeneration += 1
            resetLoadedContent()
        }
        try settingsStore.save(AppSettings(baseURLString: resolved))
        settings = try settingsStore.load()
        await configureAuthSession()
    }

    func resetServerURLToDefault() async {
        do {
            try await saveSettings(baseURLString: "")
            signInError = nil
            sessionMessage = nil
        } catch {
            signInError = error.localizedDescription
        }
    }
}
