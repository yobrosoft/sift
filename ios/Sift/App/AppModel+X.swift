import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum XRefreshTrigger: Equatable, Sendable {
    case manual
    case background
}

enum XBearerTokenSaveError: Error, Equatable, LocalizedError, Sendable {
    case notSignedIn
    case empty
    case tooLong

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Sign in to save an X API Bearer Token for this account."
        case .empty:
            return "Enter an X API Bearer Token."
        case .tooLong:
            return "Keep the X API Bearer Token under \(XSourceNotice.maxBearerTokenLength) characters."
        }
    }
}

@MainActor
extension AppModel {
    var hasEnabledXSources: Bool {
        feedSources.contains { $0.isEnabled && $0.kind == .x }
    }

    func reloadXCredentialState() {
        guard let userID = feedSourcesUserID else {
            xBearerTokenConfigured = false
            xRefreshCadence = .default
            xSourceNotice = nil
            return
        }
        xRefreshCadence = settingsStore.xRefreshCadence(forUserID: userID)
        xBearerTokenConfigured = hasStoredXBearerToken(forUserID: userID)
        refreshXSourceNoticeForCurrentConfiguration()
    }

    func saveXBearerToken(_ raw: String) throws {
        guard let userID = feedSourcesUserID else {
            throw XBearerTokenSaveError.notSignedIn
        }
        guard let token = XBearerToken.normalized(raw) else {
            throw XBearerTokenSaveError.empty
        }
        guard token.count <= XSourceNotice.maxBearerTokenLength else {
            throw XBearerTokenSaveError.tooLong
        }
        try secrets.setXBearerToken(token, forUserID: userID)
        xBearerTokenConfigured = true
        refreshXSourceNoticeForCurrentConfiguration()
    }

    func clearXBearerToken() {
        guard let userID = feedSourcesUserID else {
            xBearerTokenConfigured = false
            refreshXSourceNoticeForCurrentConfiguration()
            return
        }
        try? secrets.removeXBearerToken(forUserID: userID)
        xBearerTokenConfigured = false
        refreshXSourceNoticeForCurrentConfiguration()
    }

    func setXRefreshCadence(_ cadence: XRefreshCadence) {
        guard let userID = feedSourcesUserID else { return }
        settingsStore.saveXRefreshCadence(cadence, forUserID: userID)
        xRefreshCadence = cadence
    }

    func sourcesForOnDeviceFetch(trigger: XRefreshTrigger) -> [FeedSource] {
        let enabled = feedSources.filter(\.isEnabled)
        var selected = enabled.filter { $0.kind == .hackernews || $0.kind == .youtube }
        let xSources = enabled.filter { $0.kind == .x }
        guard !xSources.isEmpty else { return selected }
        guard xBearerTokenConfigured else { return selected }
        let lastRefresh = feedSourcesUserID.flatMap { settingsStore.lastXRefreshAt(forUserID: $0) }
        guard xRefreshCadence.allowsFetch(
            manual: trigger == .manual,
            lastRefreshAt: lastRefresh,
            now: wallClockNow()
        ) else {
            return selected
        }
        selected.append(contentsOf: xSources)
        return selected
    }

    func resolvedFeedSourceFetcher() -> any FeedSourceFetching {
        if let injectedFeedSourceFetcher {
            return injectedFeedSourceFetcher
        }
        guard let userID = feedSourcesUserID, !userID.isEmpty else {
            return FeedSourceFetcher()
        }
        return FeedSourceFetcher(
            xTokenProvider: SecretStoreXBearerTokenProvider(store: secrets, userID: userID),
            xUserID: userID,
            xStateStore: xFetchStateStore,
            now: wallClockNow
        )
    }

    func applyXFetchOutcome(
        requestedSources: [FeedSource],
        result: FeedSourceFetchResult,
        auth: Int,
        userID: String?
    ) {
        guard auth == authGeneration, userID == feedSourcesUserID, isSignedIn else { return }
        let requestedX = requestedSources.contains { $0.kind == .x }
        if !hasEnabledXSources {
            xSourceNotice = nil
            return
        }
        if !xBearerTokenConfigured {
            xSourceNotice = XSourceNotice.missingToken
            return
        }
        guard requestedX else {
            refreshXSourceNoticeForCurrentConfiguration()
            return
        }
        if let userID {
            settingsStore.saveLastXRefreshAt(wallClockNow(), forUserID: userID)
        }
        if let notice = XSourceNotice.message(from: result.errors) {
            xSourceNotice = notice
        } else {
            xSourceNotice = nil
        }
    }

    func refreshXSourceNoticeForCurrentConfiguration() {
        guard isSignedIn, hasEnabledXSources else {
            xSourceNotice = nil
            return
        }
        if !xBearerTokenConfigured {
            xSourceNotice = XSourceNotice.missingToken
            return
        }
        if xSourceNotice == XSourceNotice.missingToken {
            xSourceNotice = nil
        }
    }

    func clearXCredentialsAndState(forUserID userID: String?) {
        if let userID, !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? secrets.removeXBearerToken(forUserID: userID)
            xFetchStateStore.clear(userID: userID)
            settingsStore.saveLastXRefreshAt(nil, forUserID: userID)
        }
        xBearerTokenConfigured = false
        xRefreshCadence = .default
        xSourceNotice = nil
    }

    func hasStoredXBearerToken(forUserID userID: String) -> Bool {
        (try? secrets.xBearerToken(forUserID: userID)) != nil
    }
}
