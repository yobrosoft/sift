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
/// since-ids after sign-out.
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

/// Drops stale since-id writes after sign-out.
struct GenerationGatedXFetchStateStore: XFetchStateStoring {
    let inner: any XFetchStateStoring
    let gate: XFetchPersistenceGate
    let generation: Int

    func load(userID: String) -> XFetchPersistedState {
        inner.load(userID: userID)
    }

    func save(_ state: XFetchPersistedState, userID: String) {
        guard gate.allowsWrites(generation: generation, userID: userID) else { return }
        inner.save(state, userID: userID)
    }

    func clear(userID: String) {
        inner.clear(userID: userID)
    }
}

@MainActor
extension AppModel {
    var hasEnabledXSources: Bool {
        feedSources.contains { $0.isSchedulable && $0.kind == .x }
    }

    func reloadXCredentialState() {
        guard let userID = feedSourcesUserID else {
            xBearerTokenConfigured = false
            xRefreshCadence = .default
            xSpendSettings = .default
            xTodayPostReadCount = 0
            xSourceNotice = nil
            return
        }
        xRefreshCadence = settingsStore.xRefreshCadence(forUserID: userID)
        xSpendSettings = settingsStore.xSpendSettings(forUserID: userID)
        xTodayPostReadCount = xFetchStateStore.load(userID: userID).resolvedDailyPostReadCount(now: wallClockNow())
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

    func setXFetchPaused(_ paused: Bool) {
        updateXSpendSettings { $0.paused = paused }
    }

    func setXDailyPostReadCap(_ cap: Int?) {
        updateXSpendSettings { $0.dailyPostReadCap = XSpendSettings.resolvedDailyPostReadCap(cap) }
    }

    func setXPostsPerBatch(_ value: Int) {
        updateXSpendSettings { $0.postsPerBatch = XSpendSettings.clampedPostsPerBatch(value) }
    }

    func setXBatchesPerRefresh(_ value: Int) {
        updateXSpendSettings { $0.batchesPerRefresh = XSpendSettings.clampedBatchesPerRefresh(value) }
    }

    func setXMaxGeneratedXSources(_ value: Int) {
        updateXSpendSettings { $0.maxGeneratedXSources = XSpendSettings.clampedMaxGeneratedXSources(value) }
    }

    func setXIncludeReplyParents(_ enabled: Bool) {
        updateXSpendSettings { $0.includeReplyParents = enabled }
    }

    func setXIncludeMedia(_ enabled: Bool) {
        updateXSpendSettings { $0.includeMedia = enabled }
    }

    var xDailyPostReadSummary: String {
        let count = xTodayPostReadCount
        if let cap = xSpendSettings.dailyPostReadCap {
            return "Today (UTC): \(count) / \(cap) posts read"
        }
        return "Today (UTC): \(count) posts read"
    }

    private func updateXSpendSettings(_ mutate: (inout XSpendSettings) -> Void) {
        guard let userID = feedSourcesUserID else { return }
        var next = settingsStore.xSpendSettings(forUserID: userID)
        mutate(&next)
        settingsStore.saveXSpendSettings(next, forUserID: userID)
        xSpendSettings = settingsStore.xSpendSettings(forUserID: userID)
        xTodayPostReadCount = xFetchStateStore.load(userID: userID).resolvedDailyPostReadCount(now: wallClockNow())
        invalidateCachedOnDeviceFetcher()
        xFetchPersistenceGate.activate(userID: userID)
    }

    func xDailyCapReached(now: Date? = nil) -> Bool {
        guard let cap = xSpendSettings.dailyPostReadCap else { return false }
        let resolvedNow = now ?? wallClockNow()
        let count: Int
        if let userID = feedSourcesUserID {
            count = xFetchStateStore.load(userID: userID).resolvedDailyPostReadCount(now: resolvedNow)
        } else {
            count = xTodayPostReadCount
        }
        return count >= cap
    }

    func sourcesForOnDeviceFetch(trigger: XRefreshTrigger) -> [FeedSource] {
        let now = wallClockNow()
        if let userID = feedSourcesUserID {
            if let maintained = try? settingsStore.maintainFeedSources(forUserID: userID, now: now) {
                feedSources = maintained
            }
        }
        let scheduled = SourceScheduler.scheduleRefresh(sources: feedSources)
        var selected = scheduled.filter { $0.kind == .hackernews || $0.kind == .youtube }
        let xSources = scheduled.filter { $0.kind == .x }
        guard !xSources.isEmpty else { return selected }
        guard xBearerTokenConfigured else { return selected }
        guard !xSpendSettings.paused else { return selected }
        guard !xDailyCapReached(now: now) else { return selected }
        let lastRefresh = feedSourcesUserID.flatMap { settingsStore.lastXRefreshAt(forUserID: $0) }
        guard xRefreshCadence.allowsFetch(
            manual: trigger == .manual,
            lastRefreshAt: lastRefresh,
            now: now
        ) else {
            return selected
        }
        selected.append(contentsOf: xSources)
        return selected
    }

    func markFetchedSources(
        _ sources: [FeedSource],
        at date: Date? = nil,
        validatorsBySourceID: [UUID: SourceHTTPValidators] = [:]
    ) {
        guard let userID = feedSourcesUserID else { return }
        let ids = Set(sources.map(\.id))
        try? settingsStore.applySuccessfulFetches(
            ids: ids,
            validatorsBySourceID: validatorsBySourceID,
            at: date ?? wallClockNow(),
            forUserID: userID
        )
        feedSources = settingsStore.feedSources(forUserID: userID)
    }

    func clearPersistedHTTPValidators() {
        if let userID = feedSourcesUserID ?? lastKnownUserID {
            try? settingsStore.clearSourceHTTPValidators(forUserID: userID)
            var snapshot = settingsStore.engagementSnapshot(forUserID: userID)
            var ledger = LeadLedger(
                leads: snapshot.leads,
                dismissedIDs: Set(snapshot.dismissedLeadIDs),
                youtubeChannelAliases: snapshot.youtubeChannelAliases
            )
            ledger.clearHTTPValidators()
            snapshot.leads = ledger.leads
            try? settingsStore.saveEngagementSnapshot(snapshot, forUserID: userID)
        }
        for index in feedSources.indices {
            feedSources[index].clearHTTPValidators()
        }
        leadLedger.clearHTTPValidators()
    }

    func resolvedFeedSourceFetcher() -> any FeedSourceFetching {
        if let injectedFeedSourceFetcher {
            return injectedFeedSourceFetcher
        }
        guard let userID = feedSourcesUserID, !userID.isEmpty else {
            return FeedSourceFetcher(youtubeHandleChannelIDStore: youtubeHandleChannelIDStore)
        }
        if cachedOnDeviceFetcherUserID == userID,
           let cachedOnDeviceFetcher,
           let cachedXFetcher = XOnDeviceFetchCache.fetcher(forUserID: userID) {
            return XBatchingFeedSourceFetcher(inner: cachedOnDeviceFetcher, xFetcher: cachedXFetcher)
        }
        let gatedStore = GenerationGatedXFetchStateStore(
            inner: xFetchStateStore,
            gate: xFetchPersistenceGate,
            generation: xFetchPersistenceGate.currentGeneration
        )
        let session = sourceSession ?? SourceHTTPSession.make()
        let created = FeedSourceFetcher(
            session: session,
            youtubeHandleChannelIDStore: youtubeHandleChannelIDStore
        )
        let spend = settingsStore.xSpendSettings(forUserID: userID)
        let xFetcher = XSourceFetcher(
            session: sourceSession ?? XHTTPSession.make(),
            tokenProvider: SecretStoreXBearerTokenProvider(store: secrets, userID: userID),
            userID: userID,
            stateStore: gatedStore,
            maxResults: spend.postsPerBatch,
            maxBatchesPerRefresh: spend.batchesPerRefresh,
            dailyPostReadCap: spend.dailyPostReadCap,
            includeReplyParents: spend.includeReplyParents,
            includeMedia: spend.includeMedia,
            now: wallClockNow
        )
        cachedOnDeviceFetcher = created
        cachedOnDeviceFetcherUserID = userID
        XOnDeviceFetchCache.store(xFetcher, userID: userID)
        return XBatchingFeedSourceFetcher(inner: created, xFetcher: xFetcher)
    }

    func applyXFetchOutcome(
        requestedSources: [FeedSource],
        result: FeedSourceFetchResult,
        auth: Int,
        userID: String?
    ) {
        guard auth == authGeneration, userID == feedSourcesUserID, isSignedIn else { return }
        if let userID {
            xTodayPostReadCount = xFetchStateStore.load(userID: userID).resolvedDailyPostReadCount(now: wallClockNow())
        }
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
            xFetchStateStore.clear(userID: userID)
            settingsStore.saveLastXRefreshAt(nil, forUserID: userID)
        }
        xBearerTokenConfigured = false
        xRefreshCadence = .default
        xSpendSettings = .default
        xTodayPostReadCount = 0
        xSourceNotice = nil
    }

    func invalidateCachedOnDeviceFetcher() {
        xFetchPersistenceGate.invalidate()
        cachedOnDeviceFetcher = nil
        cachedOnDeviceFetcherUserID = nil
        XOnDeviceFetchCache.clear()
    }

    func hasStoredXBearerToken(forUserID userID: String) -> Bool {
        (try? secrets.xBearerToken(forUserID: userID)) != nil
    }
}

/// Holds the per-user X fetcher so `AppModel.cachedOnDeviceFetcher` can stay a `FeedSourceFetcher`.
@MainActor
enum XOnDeviceFetchCache {
    private static var userID: String?
    private static var xFetcher: XSourceFetcher?

    static func fetcher(forUserID userID: String) -> XSourceFetcher? {
        guard self.userID == userID else { return nil }
        return xFetcher
    }

    static func store(_ fetcher: XSourceFetcher, userID: String) {
        self.userID = userID
        self.xFetcher = fetcher
    }

    static func clear() {
        userID = nil
        xFetcher = nil
    }
}

/// Fetches Hacker News / YouTube through `FeedSourceFetcher` and batches X sources into ≤4 OR queries.
struct XBatchingFeedSourceFetcher: FeedSourceFetching, Sendable {
    let inner: FeedSourceFetcher
    let xFetcher: XSourceFetcher

    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int
    ) async throws -> FeedSourceFetchResult {
        try await fetchCandidates(from: sources, limit: limit, onBatch: nil)
    }

    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int,
        onBatch: (@Sendable (FeedSourceFetchResult) async -> Void)?
    ) async throws -> FeedSourceFetchResult {
        let enabled = sources.filter(\.isSchedulable)
        let xSources = enabled.filter { $0.kind == .x }
        let otherSources = enabled.filter { $0.kind != .x }

        async let otherTask: FeedSourceFetchResult = {
            guard !otherSources.isEmpty else {
                return FeedSourceFetchResult(candidates: [], errors: [])
            }
            return try await inner.fetchCandidates(
                from: otherSources,
                limit: limit,
                onBatch: onBatch
            )
        }()

        let xResult: FeedSourceFetchResult
        if xSources.isEmpty {
            xResult = FeedSourceFetchResult(candidates: [], errors: [])
        } else {
            xResult = try await xFetcher.fetchCandidates(from: xSources, limit: limit)
            if let onBatch, !xSources.isEmpty {
                var xBatch = xResult
                xBatch.fetchedSourceIDs = xResult.fetchedSourceIDs
                await onBatch(xBatch)
            }
        }
        let otherResult = try await otherTask

        var candidatesBySource: [UUID: [CandidatePost]] = [:]
        for candidate in otherResult.candidates + xResult.candidates {
            guard let sourceID = candidate.sourceID else { continue }
            candidatesBySource[sourceID, default: []].append(candidate)
        }
        var errorsBySource: [UUID: SourceFetchFailure] = [:]
        for failure in otherResult.errors + xResult.errors {
            errorsBySource[failure.sourceID] = failure
        }

        var candidates: [CandidatePost] = []
        var errors: [SourceFetchFailure] = []
        var fetchedIDs: [UUID] = otherResult.fetchedSourceIDs
        for source in enabled {
            if let failure = errorsBySource[source.id] {
                errors.append(failure)
            }
            if let grouped = candidatesBySource[source.id] {
                candidates.append(contentsOf: grouped)
            }
            if source.kind == .x, xResult.fetchedSourceIDs.contains(source.id) {
                fetchedIDs.append(source.id)
            }
        }

        return FeedSourceFetchResult(
            candidates: Self.deduplicated(candidates),
            errors: errors,
            validatorsBySourceID: otherResult.validatorsBySourceID,
            fetchedSourceIDs: fetchedIDs
        )
    }

    static func deduplicated(_ candidates: [CandidatePost]) -> [CandidatePost] {
        var indexByKey: [String: Int] = [:]
        var unique: [CandidatePost] = []
        unique.reserveCapacity(candidates.count)

        for candidate in candidates {
            let key = CanonicalURL.key(for: candidate.url) ?? candidate.url.absoluteString
            if indexByKey[key] != nil {
                continue
            }
            indexByKey[key] = unique.count
            unique.append(candidate)
        }
        return unique
    }
}
