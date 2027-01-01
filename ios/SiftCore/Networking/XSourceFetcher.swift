import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Refuses every HTTP redirect so `Authorization: Bearer` cannot follow to another origin or `http://`.
public final class XRedirectDenyingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum XHTTPSession {
    public static func make() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = SourceFetchLimits.requestTimeout
        configuration.timeoutIntervalForResource = SourceFetchLimits.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        return URLSession(
            configuration: configuration,
            delegate: XRedirectDenyingDelegate(),
            delegateQueue: nil
        )
    }
}

/// On-device X recent-search fetcher with Keychain bearer auth and `since_id` tracking.
public actor XSourceFetcher: SourceFetching {
    static let rotationCursorKey = "\u{1E}sift.x.rotationCursor"

    private let session: URLSession
    private let tokenProvider: any XBearerTokenProviding
    private let userID: String
    private let stateStore: any XFetchStateStoring
    private let defaultMaxResults: Int
    private let maxBatchesPerRefresh: Int
    private let dailyPostReadCap: Int?
    private let includeReplyParents: Bool
    private let includeMedia: Bool
    private let now: @Sendable () -> Date

    private var sinceIDs: [String: String]
    private var lastCheckedAt: [String: String]
    private var dailyPostReadCount: Int
    private var dailyPostReadDay: String?
    private var rotationCursor: Int
    private var exclusiveBusy = false
    private var exclusiveWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        session: URLSession = XHTTPSession.make(),
        tokenProvider: (any XBearerTokenProviding)? = nil,
        userID: String,
        stateStore: any XFetchStateStoring = UserDefaultsXFetchStateStore(),
        maxResults: Int = XFetchLimits.defaultMaxResults,
        maxBatchesPerRefresh: Int = XFetchLimits.maxBatchesPerRefresh,
        dailyPostReadCap: Int? = nil,
        includeReplyParents: Bool = true,
        includeMedia: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.tokenProvider = tokenProvider ?? SecretStoreXBearerTokenProvider(userID: userID)
        self.userID = userID
        self.stateStore = stateStore
        self.defaultMaxResults = XFetchLimits.clampedMaxResults(maxResults)
        self.maxBatchesPerRefresh = XFetchLimits.clampedBatchesPerRefresh(maxBatchesPerRefresh)
        if let dailyPostReadCap, dailyPostReadCap > 0 {
            self.dailyPostReadCap = dailyPostReadCap
        } else {
            self.dailyPostReadCap = nil
        }
        self.includeReplyParents = includeReplyParents
        self.includeMedia = includeMedia
        self.now = now
        let loaded = stateStore.load(userID: userID).bounded()
        var loadedSinceIDs = loaded.sinceIDs
        let storedCursor = loadedSinceIDs.removeValue(forKey: Self.rotationCursorKey)
        self.sinceIDs = loadedSinceIDs
        self.lastCheckedAt = loaded.lastCheckedAt
        self.dailyPostReadCount = loaded.dailyPostReadCount
        self.dailyPostReadDay = loaded.dailyPostReadDay
        self.rotationCursor = Int(storedCursor ?? "") ?? 0
        if self.rotationCursor < 0 {
            self.rotationCursor = 0
        }
    }

    public func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        let posts = try await fetchPosts(for: source, limit: limit)
        return posts.map { Self.candidate(from: $0, sourceID: source.id) }
    }

    /// Fetches recent posts and maps tweets plus author expansions into Sift `Post` values.
    public func fetchPosts(for source: FeedSource, limit: Int) async throws -> [Post] {
        guard source.kind == .x else {
            throw XSourceFetchError.unsupportedSource(source.kind)
        }

        let requested = limit <= 0 ? defaultMaxResults : limit
        let outcome = try await performRefresh(sources: [source], limit: requested, applyRefreshCap: false)
        if let error = outcome.failures[source.id] {
            throw error
        }
        return outcome.posts[source.id] ?? []
    }

    /// Packs `sources` into OR queries, fetches at most `maxBatchesPerRefresh` batches, and attributes posts.
    public func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        let requested = limit <= 0 ? defaultMaxResults : limit
        let xSources = sources.filter { $0.kind == .x }
        let outcome: XRefreshOutcome
        do {
            outcome = try await performRefresh(sources: xSources, limit: requested, applyRefreshCap: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as XSourceFetchError {
            return FeedSourceFetchResult(
                candidates: [],
                errors: xSources.map { source in
                    SourceFetchFailure(
                        sourceID: source.id,
                        kind: source.kind,
                        identifier: source.identifier,
                        error: error.asSourceFetchError
                    )
                }
            )
        } catch {
            if SourceHTTPClient.isCancellation(error) {
                throw CancellationError()
            }
            return FeedSourceFetchResult(
                candidates: [],
                errors: xSources.map { source in
                    SourceFetchFailure(
                        sourceID: source.id,
                        kind: source.kind,
                        identifier: source.identifier,
                        error: XSourceFetchError.transport.asSourceFetchError
                    )
                }
            )
        }

        var candidates: [CandidatePost] = []
        var errors: [SourceFetchFailure] = []
        for source in xSources {
            if let error = outcome.failures[source.id] {
                errors.append(
                    SourceFetchFailure(
                        sourceID: source.id,
                        kind: source.kind,
                        identifier: source.identifier,
                        error: error.asSourceFetchError
                    )
                )
                continue
            }
            let posts = outcome.posts[source.id] ?? []
            candidates.append(contentsOf: posts.map { Self.candidate(from: $0, sourceID: source.id) })
        }
        return FeedSourceFetchResult(
            candidates: candidates,
            errors: errors,
            fetchedSourceIDs: outcome.fetchedSourceIDs
        )
    }

    public func sinceID(for identifier: String) throws -> String? {
        _ = try XQueryBuilder.query(from: identifier)
        return watermark(for: identifier)
    }

    public func rotationCursorValue() -> Int {
        rotationCursor
    }

    private func performRefresh(
        sources: [FeedSource],
        limit: Int,
        applyRefreshCap: Bool
    ) async throws -> XRefreshOutcome {
        await beginExclusive()
        defer { endExclusive() }

        var outcome = XRefreshOutcome()
        var prepared: [XPreparedSource] = []
        prepared.reserveCapacity(sources.count)
        var seenKeys: Set<String> = []

        for source in sources {
            guard source.kind == .x else {
                outcome.failures[source.id] = .unsupportedSource(source.kind)
                continue
            }
            do {
                guard let clause = try XQueryBuilder.clause(from: source.identifier),
                      let key = XQueryBuilder.watermarkKey(for: source.identifier) else {
                    throw XSourceFetchError.invalidQuery
                }
                if !seenKeys.insert(key).inserted {
                    outcome.posts[source.id] = []
                    continue
                }
                prepared.append(
                    XPreparedSource(
                        source: source,
                        key: key,
                        clause: clause,
                        handle: XQueryBuilder.normalizedHandle(from: source.identifier),
                        topic: XQueryBuilder.topicText(from: source.identifier)
                    )
                )
            } catch let error as XSourceFetchError {
                outcome.failures[source.id] = error
            }
        }

        if prepared.isEmpty {
            if sources.count == 1, let only = sources.first, let error = outcome.failures[only.id] {
                throw error
            }
            return outcome
        }

        if dailyCapReached() {
            return outcome
        }

        let token = try resolvedToken()
        let packed = try packColdAndWarm(prepared)
        let selected: [XPreparedBatch]
        let rotationStart: Int
        if applyRefreshCap {
            let selection = rotatedBatchWindow(packed)
            selected = selection.batches
            rotationStart = selection.start
        } else {
            selected = packed
            rotationStart = 0
        }

        var remainingFatal: XSourceFetchError?
        var attemptedBatches = 0
        for batch in selected {
            if dailyCapReached() {
                break
            }
            if let remainingFatal {
                for item in batch.sources {
                    outcome.failures[item.source.id] = remainingFatal
                }
                continue
            }
            do {
                let fetched = try await fetchPreparedBatch(batch, limit: limit, token: token)
                recordDailyPostReads(from: fetched.payload)
                attribute(fetched, batch: batch, into: &outcome)
                for item in batch.sources {
                    outcome.fetchedSourceIDs.append(item.source.id)
                }
                attemptedBatches += 1
                if applyRefreshCap {
                    advanceRotationCursor(start: rotationStart, attempted: attemptedBatches, batchCount: packed.count)
                }
                persistState()
            } catch is CancellationError {
                attemptedBatches += 1
                if applyRefreshCap {
                    advanceRotationCursor(start: rotationStart, attempted: attemptedBatches, batchCount: packed.count)
                }
                persistState()
                throw CancellationError()
            } catch let error as XSourceFetchError {
                for item in batch.sources {
                    outcome.failures[item.source.id] = error
                }
                attemptedBatches += 1
                if applyRefreshCap {
                    advanceRotationCursor(start: rotationStart, attempted: attemptedBatches, batchCount: packed.count)
                }
                persistState()
                switch error {
                case .missingToken, .unauthorized, .forbidden, .rateLimited:
                    remainingFatal = error
                default:
                    break
                }
            } catch {
                if SourceHTTPClient.isCancellation(error) {
                    attemptedBatches += 1
                    if applyRefreshCap {
                        advanceRotationCursor(start: rotationStart, attempted: attemptedBatches, batchCount: packed.count)
                    }
                    persistState()
                    throw CancellationError()
                }
                for item in batch.sources {
                    outcome.failures[item.source.id] = .transport
                }
                attemptedBatches += 1
                if applyRefreshCap {
                    advanceRotationCursor(start: rotationStart, attempted: attemptedBatches, batchCount: packed.count)
                }
                persistState()
            }
        }

        persistState()
        if sources.count == 1, let only = sources.first, let error = outcome.failures[only.id] {
            throw error
        }
        return outcome
    }

    private func packColdAndWarm(_ sources: [XPreparedSource]) throws -> [XPreparedBatch] {
        let cold = sources.filter { watermark(for: $0.source.identifier) == nil }
        let warm = sources.filter { watermark(for: $0.source.identifier) != nil }
        let split = splitLaggingWarm(warm)
        return try pack(cold) + pack(split.current) + pack(split.lagging)
    }

    /// Keeps a warm source whose snowflake watermark is more than 24h behind the
    /// freshest warm peer out of that peer's OR-batch so `since_id` stays current.
    private func splitLaggingWarm(
        _ sources: [XPreparedSource]
    ) -> (current: [XPreparedSource], lagging: [XPreparedSource]) {
        var freshest: String?
        for source in sources {
            guard let value = watermark(for: source.source.identifier) else { continue }
            if let current = freshest {
                if Self.isNewerID(value, than: current) {
                    freshest = value
                }
            } else {
                freshest = value
            }
        }
        guard let freshest, let freshestMs = Self.snowflakeTimestampMilliseconds(freshest) else {
            return (sources, [])
        }
        let lagLimitMs = Int64(XFetchLimits.laggingWatermarkInterval * 1_000)
        var current: [XPreparedSource] = []
        var lagging: [XPreparedSource] = []
        current.reserveCapacity(sources.count)
        for source in sources {
            guard let value = watermark(for: source.source.identifier),
                  let timestampMs = Self.snowflakeTimestampMilliseconds(value)
            else {
                current.append(source)
                continue
            }
            if freshestMs - timestampMs > lagLimitMs {
                lagging.append(source)
            } else {
                current.append(source)
            }
        }
        return (current, lagging)
    }

    private func pack(_ sources: [XPreparedSource]) throws -> [XPreparedBatch] {
        guard !sources.isEmpty else { return [] }
        let packed = try XQueryBuilder.packedBatches(from: sources.map(\.source.identifier))
        var byKey: [String: XPreparedSource] = [:]
        for source in sources {
            byKey[source.key] = source
        }
        return packed.compactMap { batch in
            let members = batch.identifiers.compactMap { identifier -> XPreparedSource? in
                guard let key = XQueryBuilder.watermarkKey(for: identifier) else { return nil }
                return byKey[key]
            }
            guard !members.isEmpty else { return nil }
            return XPreparedBatch(query: batch.query, sources: members)
        }
    }

    private func rotatedBatchWindow(_ batches: [XPreparedBatch]) -> (batches: [XPreparedBatch], start: Int) {
        guard !batches.isEmpty else {
            rotationCursor = 0
            return ([], 0)
        }
        let count = batches.count
        let start = ((rotationCursor % count) + count) % count
        let take = min(maxBatchesPerRefresh, count)
        var selected: [XPreparedBatch] = []
        selected.reserveCapacity(take)
        for offset in 0..<take {
            selected.append(batches[(start + offset) % count])
        }
        return (selected, start)
    }

    private func advanceRotationCursor(start: Int, attempted: Int, batchCount: Int) {
        guard batchCount > 0 else {
            rotationCursor = 0
            return
        }
        rotationCursor = (start + max(attempted, 0)) % batchCount
    }

    private func fetchPreparedBatch(
        _ batch: XPreparedBatch,
        limit: Int,
        token: String
    ) async throws -> XFetchedBatch {
        try await fetchPreparedBatch(batch, limit: limit, token: token, allowSinceIDRetry: true)
    }

    private func fetchPreparedBatch(
        _ batch: XPreparedBatch,
        limit: Int,
        token: String,
        allowSinceIDRetry: Bool
    ) async throws -> XFetchedBatch {
        guard batch.query.count <= XFetchLimits.maxQueryLength else {
            throw XSourceFetchError.oversizedQuery
        }

        _ = limit
        let maxResults = defaultMaxResults
        // The single stale-`since_id` retry omits `since_id` so a second stale watermark cannot 400 again.
        let sinceID = allowSinceIDRetry ? lowestSinceID(in: batch) : nil
        let startTime = sinceID == nil
            ? coldStartTime(for: batch, forceLookback: !allowSinceIDRetry)
            : nil

        do {
            let payload = try await performSearch(
                query: batch.query,
                maxResults: maxResults,
                sinceID: sinceID,
                startTime: startTime,
                token: token
            )
            let curatedAt = now()
            let posts = Self.posts(
                from: payload,
                curatedAt: curatedAt,
                limit: maxResults
            )
            return XFetchedBatch(posts: posts, payload: payload, maxResults: maxResults, sinceIDSent: sinceID)
        } catch let error as XSourceFetchError {
            if allowSinceIDRetry, case .httpStatus(400) = error, let sinceID {
                for item in batch.sources where watermark(for: item.source.identifier).map({ Self.compareNumericID($0, sinceID) == .orderedSame }) == true {
                    clearWatermark(for: item)
                }
                persistState()
                return try await fetchPreparedBatch(
                    batch,
                    limit: limit,
                    token: token,
                    allowSinceIDRetry: false
                )
            }
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if SourceHTTPClient.isCancellation(error) {
                throw CancellationError()
            }
            throw XSourceFetchError.transport
        }
    }

    private func attribute(
        _ fetched: XFetchedBatch,
        batch: XPreparedBatch,
        into outcome: inout XRefreshOutcome
    ) {
        var assigned: [UUID: [Post]] = [:]
        for item in batch.sources {
            assigned[item.source.id] = []
        }

        for post in fetched.posts {
            let matches = matchingSources(for: post, in: batch)
            for item in matches {
                assigned[item.source.id, default: []].append(post)
            }
        }

        let batchSinceID = fetched.sinceIDSent
        for item in batch.sources {
            let existing = watermark(for: item.source.identifier)
            let attributed = assigned[item.source.id] ?? []
            let fresh: [Post]
            if let existing, batchSinceID == nil || Self.isOlderID(batchSinceID ?? existing, than: existing) {
                fresh = attributed.filter { post in
                    Self.isNumericID(post.id) && Self.isNewerID(post.id, than: existing)
                }
            } else {
                fresh = attributed
            }
            outcome.posts[item.source.id] = fresh
            advanceWatermark(
                for: item,
                posts: fresh,
                payload: fetched.payload,
                batchCount: batch.sources.count,
                maxResults: fetched.maxResults
            )
            let truncated = Self.isTruncated(fetched.payload, maxResults: fetched.maxResults)
            if !fresh.isEmpty || !truncated {
                recordLastCheckedAt(for: item)
            }
        }

        if fetched.sinceIDSent != nil,
           !Self.isTruncated(fetched.payload, maxResults: fetched.maxResults),
           let newest = Self.advancedSinceID(from: fetched.payload) {
            for item in batch.sources {
                advanceQuietWarmMember(item, to: newest)
            }
        }
    }

    private func matchingSources(for post: Post, in batch: XPreparedBatch) -> [XPreparedSource] {
        if batch.sources.count == 1 {
            return batch.sources
        }

        let handle = XQueryBuilder.sanitizedHandle(post.authorHandle)?.lowercased()
        if let handle {
            let handleMatches = batch.sources.filter { $0.handle == handle }
            if !handleMatches.isEmpty {
                return handleMatches
            }
        }

        let haystack = "\(post.body ?? "") \(post.title ?? "") \(post.summary)".lowercased()
        let topicMatches = batch.sources.filter { item in
            guard item.handle == nil, let topic = item.topic?.lowercased(), !topic.isEmpty else {
                return false
            }
            return haystack.contains(topic)
        }
        if !topicMatches.isEmpty {
            return topicMatches
        }

        // Unmatched posts may still belong to a topic clause. Never credit them to a handle source.
        return batch.sources.filter { $0.handle == nil }
    }

    private func lowestSinceID(in batch: XPreparedBatch) -> String? {
        var lowest: String?
        for item in batch.sources {
            guard let value = watermark(for: item.source.identifier), Self.isNumericID(value) else {
                continue
            }
            if let current = lowest {
                if Self.isOlderID(value, than: current) {
                    lowest = value
                }
            } else {
                lowest = value
            }
        }
        return lowest
    }

    private func watermark(for identifier: String) -> String? {
        if let key = XQueryBuilder.watermarkKey(for: identifier), let value = sinceIDs[key], Self.isNumericID(value) {
            return value
        }
        if let query = try? XQueryBuilder.query(from: identifier) {
            if let value = sinceIDs[query], Self.isNumericID(value) {
                return value
            }
            let lowered = query.lowercased()
            if let value = sinceIDs[lowered], Self.isNumericID(value) {
                return value
            }
        }
        return nil
    }

    private func advanceWatermark(
        for item: XPreparedSource,
        posts: [Post],
        payload: XRecentSearchResponse,
        batchCount: Int,
        maxResults: Int
    ) {
        var newest: String?
        for post in posts where Self.isNumericID(post.id) {
            if let current = newest {
                if Self.isNewerID(post.id, than: current) {
                    newest = post.id
                }
            } else {
                newest = post.id
            }
        }
        let truncated = Self.isTruncated(payload, maxResults: maxResults)
        if (!truncated || batchCount == 1), let advanced = Self.advancedSinceID(from: payload) {
            if let current = newest {
                if Self.isNewerID(advanced, than: current) {
                    newest = advanced
                }
            } else {
                newest = advanced
            }
        }
        guard let newest else { return }
        if let existing = watermark(for: item.source.identifier) {
            if Self.isNewerID(newest, than: existing) {
                sinceIDs[item.key] = newest
            } else {
                sinceIDs[item.key] = existing
            }
        } else {
            sinceIDs[item.key] = newest
        }
        if let query = try? XQueryBuilder.query(from: item.source.identifier) {
            sinceIDs.removeValue(forKey: query)
            sinceIDs.removeValue(forKey: query.lowercased())
        }
    }

    private func clearWatermark(for item: XPreparedSource) {
        sinceIDs.removeValue(forKey: item.key)
        if let query = try? XQueryBuilder.query(from: item.source.identifier) {
            sinceIDs.removeValue(forKey: query)
            sinceIDs.removeValue(forKey: query.lowercased())
        }
    }

    private func advanceQuietWarmMember(_ item: XPreparedSource, to newest: String) {
        guard Self.isNumericID(newest) else { return }
        if let existing = watermark(for: item.source.identifier) {
            if Self.isNewerID(newest, than: existing) {
                sinceIDs[item.key] = newest
            }
        } else {
            sinceIDs[item.key] = newest
        }
    }

    private func recordLastCheckedAt(for item: XPreparedSource) {
        lastCheckedAt[item.key] = RFC3339.string(from: now())
    }

    private func lastCheckedDate(for item: XPreparedSource) -> Date? {
        if let raw = lastCheckedAt[item.key], let date = RFC3339.parse(raw) {
            return date
        }
        if let query = try? XQueryBuilder.query(from: item.source.identifier) {
            if let raw = lastCheckedAt[query], let date = RFC3339.parse(raw) {
                return date
            }
            if let raw = lastCheckedAt[query.lowercased()], let date = RFC3339.parse(raw) {
                return date
            }
        }
        return nil
    }

    /// RFC3339 UTC `start_time` for cold fetches. 400 retries always use `now - 24h`.
    private func coldStartTime(for batch: XPreparedBatch, forceLookback: Bool) -> String {
        let current = now()
        let floor = current.addingTimeInterval(-XFetchLimits.coldLookback)
        var start = floor
        if !forceLookback {
            var oldestChecked: Date?
            var missingCheckedAt = false
            for item in batch.sources {
                if let checked = lastCheckedDate(for: item) {
                    if let existing = oldestChecked {
                        if checked < existing {
                            oldestChecked = checked
                        }
                    } else {
                        oldestChecked = checked
                    }
                } else {
                    missingCheckedAt = true
                    break
                }
            }
            if !missingCheckedAt, let oldestChecked {
                start = max(floor, oldestChecked)
            }
        }
        let latestAllowed = current.addingTimeInterval(-XFetchLimits.startTimeSkewGuard)
        if start > latestAllowed {
            start = latestAllowed
        }
        if start >= current {
            start = latestAllowed
        }
        return RFC3339.string(from: start)
    }

    private func beginExclusive() async {
        if !exclusiveBusy {
            exclusiveBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            exclusiveWaiters.append(continuation)
        }
    }

    private func endExclusive() {
        if exclusiveWaiters.isEmpty {
            exclusiveBusy = false
        } else {
            let next = exclusiveWaiters.removeFirst()
            next.resume()
        }
    }

    private func performSearch(
        query: String,
        maxResults: Int,
        sinceID: String?,
        startTime: String?,
        token: String
    ) async throws -> XRecentSearchResponse {
        let url = try Self.searchURL(
            query: query,
            maxResults: maxResults,
            sinceID: sinceID,
            startTime: startTime,
            includeReplyParents: includeReplyParents,
            includeMedia: includeMedia
        )

        let data: Data
        do {
            data = try await SourceHTTPClient.get(
                session: session,
                url: url,
                accept: "application/json",
                maxBytes: SourceFetchLimits.maxJSONBytes,
                extraHeaders: ["Authorization": "Bearer \(token)"]
            )
        } catch let error as SourceFetchError {
            throw Self.mapHTTPError(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if SourceHTTPClient.isCancellation(error) {
                throw CancellationError()
            }
            throw XSourceFetchError.transport
        }

        do {
            return try JSONDecoder().decode(XRecentSearchResponse.self, from: data)
        } catch {
            throw XSourceFetchError.decoding
        }
    }

    private func resolvedToken() throws -> String {
        let raw: String?
        do {
            raw = try tokenProvider.bearerToken()
        } catch {
            throw XSourceFetchError.missingToken
        }
        guard let token = XBearerToken.normalized(raw) else {
            throw XSourceFetchError.missingToken
        }
        return token
    }

    private func persistState() {
        var persisted = sinceIDs
        persisted.removeValue(forKey: Self.rotationCursorKey)
        let watermarkCap = max(XFetchLimits.maxPersistedSinceIDs - 1, 0)
        var state = XFetchPersistedState(
            sinceIDs: persisted,
            lastCheckedAt: lastCheckedAt,
            dailyPostReadCount: dailyPostReadCount,
            dailyPostReadDay: dailyPostReadDay
        ).bounded(maxSinceIDs: watermarkCap)
        state.sinceIDs[Self.rotationCursorKey] = String(max(rotationCursor, 0))
        sinceIDs = state.sinceIDs
        sinceIDs.removeValue(forKey: Self.rotationCursorKey)
        lastCheckedAt = state.lastCheckedAt
        dailyPostReadCount = state.dailyPostReadCount
        dailyPostReadDay = state.dailyPostReadDay
        stateStore.save(state, userID: userID)
    }

    public func todayPostReadCount() -> Int {
        let state = XFetchPersistedState(
            dailyPostReadCount: dailyPostReadCount,
            dailyPostReadDay: dailyPostReadDay
        )
        return state.resolvedDailyPostReadCount(now: now())
    }

    private func dailyCapReached() -> Bool {
        guard let cap = dailyPostReadCap else { return false }
        return todayPostReadCount() >= cap
    }

    private func recordDailyPostReads(from payload: XRecentSearchResponse) {
        var state = XFetchPersistedState(
            dailyPostReadCount: dailyPostReadCount,
            dailyPostReadDay: dailyPostReadDay
        )
        state.addDailyPostReads(payload.data?.count ?? 0, now: now())
        dailyPostReadCount = state.dailyPostReadCount
        dailyPostReadDay = state.dailyPostReadDay
    }

    static func searchURL(
        query: String,
        maxResults: Int,
        sinceID: String?,
        startTime: String? = nil,
        includeReplyParents: Bool = true,
        includeMedia: Bool = true
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = XFetchLimits.searchHost
        components.path = XFetchLimits.searchPath
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "max_results", value: String(maxResults)),
            URLQueryItem(
                name: "tweet.fields",
                value: XFetchLimits.resolvedTweetFields(
                    includeReplyParents: includeReplyParents,
                    includeMedia: includeMedia
                )
            ),
            URLQueryItem(
                name: "expansions",
                value: XFetchLimits.resolvedExpansions(
                    includeReplyParents: includeReplyParents,
                    includeMedia: includeMedia
                )
            ),
            URLQueryItem(name: "user.fields", value: XFetchLimits.userFields),
        ]
        if includeMedia {
            items.append(URLQueryItem(name: "media.fields", value: XFetchLimits.mediaFields))
        }
        if let sinceID, isNumericID(sinceID) {
            items.append(URLQueryItem(name: "since_id", value: sinceID))
        } else if let startTime, !startTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "start_time", value: startTime))
        }
        components.queryItems = items
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw XSourceFetchError.invalidURL
        }
        return url
    }

    static func mapHTTPError(_ error: SourceFetchError) -> XSourceFetchError {
        switch error {
        case .httpStatus(401):
            return .unauthorized
        case .httpStatus(403):
            return .forbidden
        case .httpStatus(429):
            return .rateLimited
        case .httpStatus(let status):
            return .httpStatus(status)
        case .oversizedResponse:
            return .oversizedResponse
        case .decoding:
            return .decoding
        case .invalidURL:
            return .invalidURL
        case .nonHTTPResponse:
            return .nonHTTPResponse
        case .transport:
            return .transport
        default:
            return .transport
        }
    }

    static func posts(from payload: XRecentSearchResponse, curatedAt: Date, limit: Int) -> [Post] {
        var usersByID: [String: XUser] = [:]
        for user in payload.includes?.users ?? [] {
            let id = user.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            usersByID[id] = user
        }

        var mediaByKey: [String: XMedia] = [:]
        for media in payload.includes?.media ?? [] {
            let key = media.mediaKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty else { continue }
            mediaByKey[key] = media
        }

        var tweetsByID: [String: XTweet] = [:]
        for tweet in (payload.data ?? []) + (payload.includes?.tweets ?? []) {
            let id = tweet.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isNumericID(id) else { continue }
            tweetsByID[id] = tweet
        }

        var includedTweetsByID: [String: XTweet] = [:]
        for tweet in payload.includes?.tweets ?? [] {
            let id = tweet.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isNumericID(id) else { continue }
            includedTweetsByID[id] = tweet
        }

        var posts: [Post] = []
        posts.reserveCapacity(min(payload.data?.count ?? 0, max(limit, 0)))
        for tweet in payload.data ?? [] {
            guard posts.count < limit || limit <= 0 else { break }
            guard let post = post(
                from: tweet,
                usersByID: usersByID,
                mediaByKey: mediaByKey,
                tweetsByID: tweetsByID,
                includedTweetsByID: includedTweetsByID,
                curatedAt: curatedAt
            ) else {
                continue
            }
            posts.append(post)
        }
        return posts
    }

    static func post(
        from tweet: XTweet,
        usersByID: [String: XUser],
        mediaByKey: [String: XMedia] = [:],
        tweetsByID: [String: XTweet] = [:],
        includedTweetsByID: [String: XTweet] = [:],
        curatedAt: Date
    ) -> Post? {
        let tweetID = tweet.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNumericID(tweetID) else { return nil }

        let text = preferredText(from: tweet)
        guard !text.isEmpty else { return nil }

        let user = tweet.authorID.flatMap { usersByID[$0] }
        let username = user?.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = user?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let handle = username.isEmpty ? "" : Post.formattedHandle(username)
        let authorName: String
        if !name.isEmpty {
            authorName = name
        } else if !username.isEmpty {
            authorName = username
        } else {
            authorName = "X"
        }

        guard let url = statusURL(tweetID: tweetID, username: username) else {
            return nil
        }

        let publishedAt = tweet.createdAt.flatMap(RFC3339.parse) ?? curatedAt
        let summary = HTMLText.plainExcerpt(from: text, limit: SourceFetchLimits.excerptLength) ?? text
        let resolved = resolvedMedia(for: tweet, mediaByKey: mediaByKey, tweetsByID: tweetsByID)
        let replyTo = replyContext(
            for: tweet,
            usersByID: usersByID,
            includedTweetsByID: includedTweetsByID
        )

        return Post(
            id: tweetID,
            platform: .x,
            url: url,
            authorName: authorName,
            authorHandle: handle,
            title: summary,
            summary: summary,
            body: text,
            thumbnailURL: resolved.thumbnailURL,
            mediaURLs: resolved.urls,
            publishedAt: publishedAt,
            curatedAt: curatedAt,
            replyTo: replyTo
        )
    }

    /// Prefers non-empty `note_tweet.text` so long posts are not truncated to the 280-character `text`.
    static func preferredText(from tweet: XTweet) -> String {
        let note = tweet.noteTweet?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !note.isEmpty {
            return note
        }
        return tweet.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func mediaURLs(for tweet: XTweet, mediaByKey: [String: XMedia]) -> [URL] {
        resolvedMedia(for: tweet, mediaByKey: mediaByKey, tweetsByID: [:]).urls
    }

    /// Direct attachments first, then a single-hop quoted tweet, then link-card preview images.
    static func resolvedMedia(
        for tweet: XTweet,
        mediaByKey: [String: XMedia],
        tweetsByID: [String: XTweet]
    ) -> (urls: [URL], thumbnailURL: URL?) {
        var items = attachedMedia(for: tweet, mediaByKey: mediaByKey)
        if items.isEmpty, let quoted = quotedTweet(for: tweet, tweetsByID: tweetsByID) {
            items = attachedMedia(for: quoted, mediaByKey: mediaByKey)
        }
        if items.isEmpty {
            items = linkCardMedia(for: tweet)
        }
        let urls = items.map(\.url)
        return (urls, items.first?.thumbnailURL)
    }

    static func attachedMedia(for tweet: XTweet, mediaByKey: [String: XMedia]) -> [XResolvedMedia] {
        var items: [XResolvedMedia] = []
        var seen: Set<String> = []
        for rawKey in tweet.attachments?.mediaKeys ?? [] {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, let media = mediaByKey[key] else { continue }
            guard let item = resolvedItem(for: media) else { continue }
            guard seen.insert(item.url.absoluteString).inserted else { continue }
            items.append(item)
            if items.count >= XFetchLimits.maxMediaURLsPerPost {
                break
            }
        }
        return items
    }

    /// Looks up the first `quoted` reference. Does not follow nested quotes.
    static func quotedTweet(for tweet: XTweet, tweetsByID: [String: XTweet]) -> XTweet? {
        for referenced in tweet.referencedTweets ?? [] {
            let type = referenced.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard type == "quoted" else { continue }
            let id = referenced.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard isNumericID(id), let quoted = tweetsByID[id] else { continue }
            return quoted
        }
        return nil
    }

    /// Parent context for a reply. Missing or empty `includes.tweets` entries yield `nil`.
    static func replyContext(
        for tweet: XTweet,
        usersByID: [String: XUser],
        includedTweetsByID: [String: XTweet]
    ) -> ReplyContext? {
        guard let parentID = repliedToID(for: tweet),
              let parent = includedTweetsByID[parentID] else {
            return nil
        }
        let text = boundedParentText(from: parent)
        guard !text.isEmpty else { return nil }

        let user = parent.authorID.flatMap { usersByID[$0] }
        let username = user?.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = user?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let handle = username.isEmpty ? "" : Post.formattedHandle(username)
        let authorName: String
        if !name.isEmpty {
            authorName = name
        } else if !username.isEmpty {
            authorName = username
        } else {
            authorName = "X"
        }

        return ReplyContext(
            authorName: authorName,
            authorHandle: handle,
            text: text,
            url: canonicalStatusURL(tweetID: parentID)
        )
    }

    static func repliedToID(for tweet: XTweet) -> String? {
        for referenced in tweet.referencedTweets ?? [] {
            let type = referenced.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard type == "replied_to" else { continue }
            let id = referenced.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard isNumericID(id) else { continue }
            return id
        }
        return nil
    }

    /// Prefers non-empty `note_tweet.text`, then clips to the candidate body limit.
    static func boundedParentText(from tweet: XTweet) -> String {
        let preferred = preferredText(from: tweet)
        guard !preferred.isEmpty else { return "" }
        return HTMLText.plainExcerpt(from: preferred, limit: DecisionEngineLimits.maxBodyLength) ?? preferred
    }

    static func canonicalStatusURL(tweetID: String) -> String? {
        let trimmed = tweetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNumericID(trimmed) else { return nil }
        return "https://x.com/i/status/\(trimmed)"
    }

    static func linkCardMedia(for tweet: XTweet) -> [XResolvedMedia] {
        var items: [XResolvedMedia] = []
        var seen: Set<String> = []
        for entity in tweet.entities?.urls ?? [] {
            guard let url = preferredLinkCardImage(from: entity.images ?? []) else { continue }
            guard seen.insert(url.absoluteString).inserted else { continue }
            items.append(XResolvedMedia(url: url, thumbnailURL: url))
            if items.count >= XFetchLimits.maxMediaURLsPerPost {
                break
            }
        }
        return items
    }

    /// X returns size variants of the same preview on one `entities.urls` entry.
    /// Prefer the largest positive `width * height`; otherwise the first valid HTTPS image.
    static func preferredLinkCardImage(from images: [XURLImage]) -> URL? {
        var firstValid: URL?
        var bestSized: (url: URL, area: Int)?
        for image in images {
            guard let url = httpsMediaURL(from: image.url) else { continue }
            if firstValid == nil {
                firstValid = url
            }
            guard let area = linkCardImageArea(image) else { continue }
            if let current = bestSized {
                if area > current.area {
                    bestSized = (url, area)
                }
            } else {
                bestSized = (url, area)
            }
        }
        return bestSized?.url ?? firstValid
    }

    static func linkCardImageArea(_ image: XURLImage) -> Int? {
        guard let width = image.width, let height = image.height, width > 0, height > 0 else {
            return nil
        }
        let (area, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow else { return nil }
        return area
    }

    static func resolvedItem(for media: XMedia) -> XResolvedMedia? {
        guard let url = displayURL(for: media).flatMap(WebURL.httpURL(from:)) else { return nil }
        guard url.scheme?.lowercased() == "https" else { return nil }
        return XResolvedMedia(url: url, thumbnailURL: thumbnailURL(for: media, displayURL: url))
    }

    static func displayURL(for media: XMedia) -> URL? {
        let type = media.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch type {
        case "video", "animated_gif":
            return selectedPlayableVideoURL(for: media)
                ?? httpsMediaURL(from: media.previewImageURL)
                ?? httpsMediaURL(from: media.url)
        default:
            return httpsMediaURL(from: media.url) ?? httpsMediaURL(from: media.previewImageURL)
        }
    }

    static func thumbnailURL(for media: XMedia, displayURL: URL) -> URL? {
        let type = media.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch type {
        case "video", "animated_gif":
            if let preview = httpsMediaURL(from: media.previewImageURL) {
                return preview
            }
            return MediaClassifier.isDirectVideoURL(displayURL) ? nil : displayURL
        default:
            return displayURL
        }
    }

    /// Picks an HTTPS `video/mp4` variant: highest bitrate at or below the mobile cap, else the lowest above it.
    /// Variants with `bit_rate` of `0` or `nil` (typical for `animated_gif`) are treated as unrated and still eligible.
    static func selectedPlayableVideoURL(for media: XMedia) -> URL? {
        var rated: [(url: URL, bitRate: Int)] = []
        var unrated: [URL] = []
        for variant in media.variants ?? [] {
            let contentType = variant.contentType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard contentType == "video/mp4" else { continue }
            guard let url = httpsMediaURL(from: variant.url) else { continue }
            if let bitRate = variant.bitRate, bitRate > 0 {
                rated.append((url, bitRate))
            } else {
                unrated.append(url)
            }
        }

        if !rated.isEmpty {
            let atOrBelowCap = rated.filter { $0.bitRate <= XFetchLimits.maxMobileVideoBitRate }
            if let best = atOrBelowCap.max(by: { $0.bitRate < $1.bitRate }) {
                return best.url
            }
            return rated.min(by: { $0.bitRate < $1.bitRate })?.url
        }
        return unrated.last
    }

    static func httpsMediaURL(from raw: String?) -> URL? {
        guard let url = WebURL.httpURL(from: raw ?? "") else { return nil }
        guard url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    static func candidate(from post: Post, sourceID: UUID) -> CandidatePost {
        let author: String?
        if !post.authorName.isEmpty, post.authorName != "X" {
            author = post.authorName
        } else if !post.authorHandle.isEmpty {
            author = post.authorHandle
        } else {
            author = nil
        }
        return CandidatePost(
            platform: .x,
            title: post.displayTitle,
            url: post.url,
            author: author,
            authorHandle: post.authorHandle,
            body: post.body,
            thumbnailURL: candidateThumbnailURL(from: post),
            mediaURLs: post.mediaURLs.map(\.absoluteString),
            publishedAt: post.publishedAt,
            sourceID: sourceID,
            replyTo: post.replyTo
        )
    }

    /// Candidate thumbnails stay image URLs. A playable `.mp4` is never used as a poster fallback.
    static func candidateThumbnailURL(from post: Post) -> URL? {
        if let thumbnail = post.thumbnailURL, !MediaClassifier.isDirectVideoURL(thumbnail) {
            return thumbnail
        }
        return post.mediaURLs.first { !MediaClassifier.isDirectVideoURL($0) }
    }

    static func statusURL(tweetID: String, username: String) -> URL? {
        if let handle = sanitizedPathHandle(username) {
            return WebURL.httpURL(from: "https://x.com/\(handle)/status/\(tweetID)")
        }
        return WebURL.httpURL(from: "https://x.com/i/status/\(tweetID)")
    }

    static func sanitizedPathHandle(_ raw: String) -> String? {
        XQueryBuilder.sanitizedHandle(raw)
    }

    static func advancedSinceID(from payload: XRecentSearchResponse) -> String? {
        if let newest = payload.meta?.newestID?.trimmingCharacters(in: .whitespacesAndNewlines),
           isNumericID(newest) {
            return newest
        }
        var newest: String?
        for id in (payload.data ?? []).map(\.id) where isNumericID(id) {
            if let current = newest {
                if isNewerID(id, than: current) {
                    newest = id
                }
            } else {
                newest = id
            }
        }
        return newest
    }

    static func isNumericID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        return trimmed.allSatisfy(\.isNumber)
    }

    static func isNewerID(_ lhs: String, than rhs: String) -> Bool {
        compareNumericID(lhs, rhs) == .orderedDescending
    }

    static func isOlderID(_ lhs: String, than rhs: String) -> Bool {
        compareNumericID(lhs, rhs) == .orderedAscending
    }

    /// Numeric comparison of decimal snowflake IDs. Longer digit strings win; equal lengths compare lexicographically.
    static func compareNumericID(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = normalizedNumericID(lhs)
        let right = normalizedNumericID(rhs)
        if left.count != right.count {
            return left.count > right.count ? .orderedDescending : .orderedAscending
        }
        if left == right {
            return .orderedSame
        }
        return left > right ? .orderedDescending : .orderedAscending
    }

    static func normalizedNumericID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = String(trimmed.drop(while: { $0 == "0" }))
        return stripped.isEmpty ? "0" : stripped
    }

    /// Milliseconds since Unix epoch encoded in a Twitter snowflake ID.
    /// Recent search is truncated when the page is full or X returned a continuation token.
    static func isTruncated(_ payload: XRecentSearchResponse, maxResults: Int) -> Bool {
        let resultCount = payload.meta?.resultCount ?? payload.data?.count ?? 0
        if resultCount >= maxResults {
            return true
        }
        let nextToken = payload.meta?.nextToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !nextToken.isEmpty
    }

    static func snowflakeTimestampMilliseconds(_ raw: String) -> Int64? {
        let normalized = normalizedNumericID(raw)
        guard let value = UInt64(normalized) else { return nil }
        let shifted = value >> 22
        guard shifted <= UInt64(Int64.max) else { return nil }
        let (sum, overflow) = Int64(shifted).addingReportingOverflow(XFetchLimits.snowflakeEpochMilliseconds)
        guard !overflow else { return nil }
        return sum
    }
}

private struct XPreparedSource: Sendable {
    var source: FeedSource
    var key: String
    var clause: String
    var handle: String?
    var topic: String?
}

private struct XPreparedBatch: Sendable {
    var query: String
    var sources: [XPreparedSource]
}

private struct XFetchedBatch: Sendable {
    var posts: [Post]
    var payload: XRecentSearchResponse
    var maxResults: Int
    var sinceIDSent: String?
}

private struct XRefreshOutcome: Sendable {
    var posts: [UUID: [Post]] = [:]
    var failures: [UUID: XSourceFetchError] = [:]
    var fetchedSourceIDs: [UUID] = []
}

struct XRecentSearchResponse: Decodable, Sendable {
    var data: [XTweet]?
    var includes: XIncludes?
    var meta: XSearchMeta?
}

struct XIncludes: Decodable, Sendable {
    var users: [XUser]?
    var media: [XMedia]?
    var tweets: [XTweet]?
}

struct XUser: Decodable, Sendable {
    var id: String
    var username: String?
    var name: String?
}

struct XResolvedMedia: Equatable, Sendable {
    var url: URL
    var thumbnailURL: URL?
}

struct XMedia: Decodable, Sendable {
    var mediaKey: String?
    var type: String?
    var url: String?
    var previewImageURL: String?
    var variants: [XMediaVariant]?

    enum CodingKeys: String, CodingKey {
        case mediaKey = "media_key"
        case type
        case url
        case previewImageURL = "preview_image_url"
        case variants
    }
}

struct XMediaVariant: Decodable, Sendable {
    var bitRate: Int?
    var contentType: String?
    var url: String?

    enum CodingKeys: String, CodingKey {
        case bitRate = "bit_rate"
        case contentType = "content_type"
        case url
    }
}

struct XNoteTweet: Decodable, Sendable {
    var text: String?
}

struct XAttachments: Decodable, Sendable {
    var mediaKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case mediaKeys = "media_keys"
    }
}

struct XReferencedTweet: Decodable, Sendable {
    var type: String?
    var id: String?
}

struct XEntities: Decodable, Sendable {
    var urls: [XURLEntity]?
}

struct XURLEntity: Decodable, Sendable {
    var images: [XURLImage]?
}

struct XURLImage: Decodable, Sendable {
    var url: String?
    var width: Int?
    var height: Int?
}

struct XTweet: Decodable, Sendable {
    var id: String
    var text: String?
    var createdAt: String?
    var authorID: String?
    var noteTweet: XNoteTweet?
    var attachments: XAttachments?
    var referencedTweets: [XReferencedTweet]?
    var entities: XEntities?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case createdAt = "created_at"
        case authorID = "author_id"
        case noteTweet = "note_tweet"
        case attachments
        case referencedTweets = "referenced_tweets"
        case entities
    }
}

struct XSearchMeta: Decodable, Sendable {
    var newestID: String?
    var oldestID: String?
    var resultCount: Int?
    var nextToken: String?

    enum CodingKeys: String, CodingKey {
        case newestID = "newest_id"
        case oldestID = "oldest_id"
        case resultCount = "result_count"
        case nextToken = "next_token"
    }
}
