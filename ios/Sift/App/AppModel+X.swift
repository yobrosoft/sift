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
    case invalidCharacters
    case storageFailed

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Sign in to save an X API Bearer Token for this account."
        case .empty:
            return "Enter an X API Bearer Token."
        case .tooLong:
            return "Keep the X API Bearer Token under \(XSourceNotice.maxBearerTokenLength) characters."
        case .invalidCharacters:
            return "The X API Bearer Token contains invalid characters."
        case .storageFailed:
            return "Could not save the X API Bearer Token."
        }
    }
}

/// Session gate so a late `XSourceFetcher.persistState()` cannot resurrect
/// since-ids after sign-out, while still merging UTC-day spend.
final class XFetchPersistenceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var activeUserID: String?

    var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func activate(userID: String) {
        lock.lock()
        activeUserID = userID
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        generation += 1
        activeUserID = nil
        lock.unlock()
    }

    func allowsWrites(generation: Int, userID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == self.generation && activeUserID == userID
    }
}

/// Drops stale since-id writes after sign-out and keeps the higher UTC-day spend.
struct GenerationGatedXFetchStateStore: XFetchStateStoring {
    let inner: any XFetchStateStoring
    let gate: XFetchPersistenceGate
    let generation: Int

    func load(userID: String) -> XFetchPersistedState {
        inner.load(userID: userID)
    }

    func save(_ state: XFetchPersistedState, userID: String) {
        if gate.allowsWrites(generation: generation, userID: userID) {
            inner.save(state, userID: userID)
            return
        }
        mergeBudgetOnly(state, userID: userID)
    }

    func clear(userID: String) {
        inner.clear(userID: userID)
    }

    private func mergeBudgetOnly(_ state: XFetchPersistedState, userID: String) {
        let existing = inner.load(userID: userID)
        guard let day = state.budgetDay ?? existing.budgetDay else { return }
        let existingSpend = existing.budgetDay == day ? existing.postsReadToday : 0
        let incomingSpend = state.budgetDay == day ? state.postsReadToday : 0
        let merged = XFetchPersistedState(
            sinceIDs: existing.sinceIDs,
            budgetDay: day,
            postsReadToday: max(existingSpend, incomingSpend, 0)
        )
        inner.save(merged, userID: userID)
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

    /// Persists a normalized X Bearer Token. Returns `true` only when the Keychain write succeeds.
    @discardableResult
    func saveXBearerToken(_ raw: String) -> Bool {
        saveXBearerTokenFailureMessage(raw) == nil
    }

    /// Saves the token and returns a user-facing error on failure. Success returns `nil`.
    func saveXBearerTokenFailureMessage(_ raw: String) -> String? {
        do {
            try persistXBearerToken(raw)
            return nil
        } catch let error as XBearerTokenSaveError {
            return error.localizedDescription
        } catch {
            return XBearerTokenSaveError.storageFailed.localizedDescription
        }
    }

    private func persistXBearerToken(_ raw: String) throws {
        guard let userID = feedSourcesUserID else {
            throw XBearerTokenSaveError.notSignedIn
        }
        guard let token = XBearerToken.stripped(raw) else {
            throw XBearerTokenSaveError.empty
        }
        guard !XBearerToken.containsControlCharacters(token) else {
            throw XBearerTokenSaveError.invalidCharacters
        }
        guard token.count <= XSourceNotice.maxBearerTokenLength else {
            throw XBearerTokenSaveError.tooLong
        }
        do {
            try secrets.setXBearerToken(token, forUserID: userID)
        } catch {
            throw XBearerTokenSaveError.storageFailed
        }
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
        if cachedOnDeviceFetcherUserID == userID, let cachedOnDeviceFetcher {
            return cachedOnDeviceFetcher
        }
        let gatedStore = GenerationGatedXFetchStateStore(
            inner: xFetchStateStore,
            gate: xFetchPersistenceGate,
            generation: xFetchPersistenceGate.currentGeneration
        )
        let session = sourceSession ?? SourceHTTPSession.make()
        let created = FeedSourceFetcher(
            session: session,
            xSession: sourceSession ?? XHTTPSession.make(),
            xTokenProvider: SecretStoreXBearerTokenProvider(store: secrets, userID: userID),
            xUserID: userID,
            xStateStore: gatedStore,
            xDailyPostReadCap: xDailyPostReadCap,
            now: wallClockNow
        )
        cachedOnDeviceFetcher = created
        cachedOnDeviceFetcherUserID = userID
        return created
    }

    func applyXFetchOutcome(
        requestedSources: [FeedSource],
        result: FeedSourceFetchResult,
        auth: Int,
        userID: String?
    ) {
        guard auth == authGeneration, userID == feedSourcesUserID, isSignedIn else { return }
        let requestedXSources = requestedSources.filter { $0.kind == .x }
        if !hasEnabledXSources {
            xSourceNotice = nil
            return
        }
        if !xBearerTokenConfigured {
            xSourceNotice = XSourceNotice.missingToken
            return
        }
        guard !requestedXSources.isEmpty else {
            refreshXSourceNoticeForCurrentConfiguration()
            return
        }
        let xFailureCount = result.errors.filter { $0.kind == .x }.count
        let xSucceeded = xFailureCount < requestedXSources.count
        if xSucceeded, let userID {
            settingsStore.saveLastXRefreshAt(wallClockNow(), forUserID: userID)
        }
        if let notice = XSourceNotice.message(from: result.errors) {
            xSourceNotice = notice
        } else {
            xSourceNotice = nil
        }
    }

    func surfaceOnDeviceFetchNotice(
        result: FeedSourceFetchResult,
        requestedSources: [FeedSource]
    ) {
        let requestedX = requestedSources.contains { $0.kind == .x }
        if requestedX, result.errors.contains(where: { $0.kind == .x }), let xSourceNotice {
            bannerError = xSourceNotice
            return
        }
        if hasEnabledXSources, !xBearerTokenConfigured {
            xSourceNotice = XSourceNotice.missingToken
            bannerError = XSourceNotice.missingToken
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
        invalidateCachedOnDeviceFetcher()
        if let userID, !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? secrets.removeXBearerToken(forUserID: userID)
            retainXBudgetClearingCursors(forUserID: userID)
            settingsStore.saveLastXRefreshAt(nil, forUserID: userID)
        }
        xBearerTokenConfigured = false
        xRefreshCadence = .default
        xSourceNotice = nil
    }

    func invalidateCachedOnDeviceFetcher() {
        xFetchPersistenceGate.invalidate()
        cachedOnDeviceFetcher = nil
        cachedOnDeviceFetcherUserID = nil
    }

    func retainXBudgetClearingCursors(forUserID userID: String) {
        let loaded = xFetchStateStore.load(userID: userID)
        xFetchStateStore.save(
            XFetchPersistedState(
                sinceIDs: [:],
                budgetDay: loaded.budgetDay,
                postsReadToday: loaded.postsReadToday
            ),
            userID: userID
        )
    }

    func hasStoredXBearerToken(forUserID userID: String) -> Bool {
        (try? secrets.xBearerToken(forUserID: userID)) != nil
    }
}
