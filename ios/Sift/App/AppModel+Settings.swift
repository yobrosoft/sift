import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    var enabledSourceCount: Int {
        feedSources.filter(\.isEnabled).count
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
        let source = try settingsStore.addSource(kind: kind, identifier: identifier, forUserID: userID)
        feedSources = settingsStore.feedSources(forUserID: userID)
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
        do {
            try settingsStore.deleteSource(id: id, forUserID: userID)
            feedSources = settingsStore.feedSources(forUserID: userID)
            refreshXSourceNoticeForCurrentConfiguration()
        } catch {
            bannerError = error.localizedDescription
        }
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
