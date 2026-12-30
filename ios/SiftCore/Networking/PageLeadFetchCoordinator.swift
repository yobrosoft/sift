import Foundation

public enum PageLeadFetchLimits {
    /// Concurrent HTML downloads for lead expansion.
    public static let maxConcurrentFetches = 2
    /// Canonical-URL LRU capacity for extracted page leads.
    public static let maxCacheEntries = 64
    /// Waiters blocked on the concurrency cap. Extra requests fail instead of growing without bound.
    public static let maxQueuedFetches = 8
}

public enum PageLeadFetchError: Error, Equatable, Sendable {
    case queueFull
}

/// HTML-derived expansion leads for one canonical page URL.
public struct CachedPageLeads: Equatable, Sendable {
    public var discoveredFeedURL: URL?
    public var youtubeChannel: String?
    public var youtubeHandle: String?
    public var youtubeChannelID: String?

    public init(
        discoveredFeedURL: URL? = nil,
        youtubeChannel: String? = nil,
        youtubeHandle: String? = nil,
        youtubeChannelID: String? = nil
    ) {
        self.discoveredFeedURL = discoveredFeedURL
        self.youtubeChannel = youtubeChannel
        self.youtubeHandle = youtubeHandle
        self.youtubeChannelID = youtubeChannelID
    }

    public static func extract(fromHTML html: String, pageURL: URL) -> CachedPageLeads {
        let identity = LeadExtractor.youtubeIdentity(fromHTML: html)
        return CachedPageLeads(
            discoveredFeedURL: discoveredFeedURL(in: html, pageURL: pageURL),
            youtubeChannel: LeadExtractor.youtubeChannel(fromHTML: html),
            youtubeHandle: identity.handle,
            youtubeChannelID: identity.channelID
        )
    }

    /// YouTube channel pages advertise `feeds/videos.xml`; that feed is the channel lead, not a separate RSS lead.
    private static func discoveredFeedURL(in html: String, pageURL: URL) -> URL? {
        if LeadExtractor.youtubeChannel(from: pageURL) != nil {
            return nil
        }
        guard let feed = LeadExtractor.discoverFeedURL(in: html, pageURL: pageURL) else {
            return nil
        }
        if isYouTubeChannelFeed(feed) {
            return nil
        }
        return feed
    }

    private static func isYouTubeChannelFeed(_ url: URL) -> Bool {
        guard ExpansionLeadFetcher.isYouTubeHTMLURL(url) else { return false }
        return url.path.lowercased().contains("/feeds/videos.xml")
    }

    public var youtubeIdentity: YouTubeChannelIdentity {
        YouTubeChannelIdentity(handle: youtubeHandle, channelID: youtubeChannelID)
    }
}

/// Coalesces, caches, and caps page-lead HTML fetches keyed by canonical URL.
public final class PageLeadFetchCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: CachedPageLeads] = [:]
    private var lruOrder: [String] = []
    private var inFlight: [String: InFlightPageLeadFetch] = [:]
    private var activeFetches = 0
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var waiterOrder: [UUID] = []
    private var generation = 0

    public init() {}

    public var cacheCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }

    public var inFlightCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlight.count
    }

    public var activeFetchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeFetches
    }

    public var queuedFetchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiterOrder.count
    }

    public static func cacheKey(for url: URL) -> String {
        if let key = CanonicalURL.key(for: url) {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return url.absoluteString
    }

    public func cachedPageLeads(for url: URL) -> CachedPageLeads? {
        lookupCache(Self.cacheKey(for: url))
    }

    public func pageLeads(
        for url: URL,
        fetchHTML: @escaping @Sendable (URL) async throws -> String
    ) async throws -> CachedPageLeads {
        try Task.checkCancellation()
        let key = Self.cacheKey(for: url)
        let startedGeneration = currentGeneration()

        if let cached = lookupCache(key) {
            return cached
        }
        if let existing = joinInFlight(for: key) {
            return try await awaitSharedFetch(
                existing,
                key: key,
                generation: startedGeneration
            )
        }

        try await acquireSlot()
        var holdingSlot = true
        defer {
            if holdingSlot {
                releaseSlot()
            }
        }

        try Task.checkCancellation()
        try throwIfStale(startedGeneration)

        if let cached = lookupCache(key) {
            return cached
        }
        if let existing = joinInFlight(for: key) {
            holdingSlot = false
            releaseSlot()
            return try await awaitSharedFetch(
                existing,
                key: key,
                generation: startedGeneration
            )
        }

        let fetchID = UUID()
        let task = Task<CachedPageLeads, Error> {
            try Task.checkCancellation()
            let html = try await fetchHTML(url)
            try Task.checkCancellation()
            return CachedPageLeads.extract(fromHTML: html, pageURL: url)
        }
        let fetch = InFlightPageLeadFetch(id: fetchID, task: task, waiterCount: 1)
        storeInFlight(fetch, for: key)
        return try await awaitSharedFetch(
            fetch,
            key: key,
            generation: startedGeneration
        )
    }

    /// Cancels in-flight work, drains the wait queue, and drops cached page leads.
    public func cancelAll() {
        lock.lock()
        generation += 1
        let running = inFlight.values.map(\.task)
        inFlight.removeAll()
        cache.removeAll()
        lruOrder.removeAll()
        let pendingWaiters = waiters
        waiters.removeAll()
        waiterOrder.removeAll()
        lock.unlock()

        running.forEach { $0.cancel() }
        for continuation in pendingWaiters.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    public func clearCache() {
        lock.lock()
        cache.removeAll()
        lruOrder.removeAll()
        lock.unlock()
    }

    private func awaitSharedFetch(
        _ fetch: InFlightPageLeadFetch,
        key: String,
        generation startedGeneration: Int
    ) async throws -> CachedPageLeads {
        let lease = WaiterLease()
        do {
            let result = try await withTaskCancellationHandler {
                try await fetch.task.value
            } onCancel: {
                lease.releaseOnce {
                    self.releaseWaiter(for: key, fetchID: fetch.id, cancelled: true)
                }
            }
            try Task.checkCancellation()
            try throwIfStale(startedGeneration)
            storeCache(result, for: key, generation: startedGeneration)
            lease.releaseOnce {
                self.releaseWaiter(for: key, fetchID: fetch.id, cancelled: false)
            }
            return result
        } catch {
            lease.releaseOnce {
                self.releaseWaiter(for: key, fetchID: fetch.id, cancelled: true)
            }
            throw error
        }
    }

    private func currentGeneration() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    private func throwIfStale(_ startedGeneration: Int) throws {
        lock.lock()
        let current = generation
        lock.unlock()
        if current != startedGeneration {
            throw CancellationError()
        }
    }

    private func lookupCache(_ key: String) -> CachedPageLeads? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = cache[key] else { return nil }
        if let index = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: index)
        }
        lruOrder.append(key)
        return value
    }

    private func storeCache(_ value: CachedPageLeads, for key: String, generation startedGeneration: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == startedGeneration else { return }
        cache[key] = value
        if let index = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: index)
        }
        lruOrder.append(key)
        while lruOrder.count > PageLeadFetchLimits.maxCacheEntries {
            let oldest = lruOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func joinInFlight(for key: String) -> InFlightPageLeadFetch? {
        lock.lock()
        defer { lock.unlock() }
        guard var fetch = inFlight[key] else { return nil }
        fetch.waiterCount += 1
        inFlight[key] = fetch
        return fetch
    }

    private func storeInFlight(_ fetch: InFlightPageLeadFetch, for key: String) {
        lock.lock()
        inFlight[key] = fetch
        lock.unlock()
    }

    private func releaseWaiter(for key: String, fetchID: UUID, cancelled: Bool) {
        lock.lock()
        guard var fetch = inFlight[key], fetch.id == fetchID else {
            lock.unlock()
            return
        }
        fetch.waiterCount = max(0, fetch.waiterCount - 1)
        let shouldCancel = cancelled && fetch.waiterCount == 0
        if fetch.waiterCount == 0 {
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = fetch
        }
        let task = fetch.task
        lock.unlock()
        if shouldCancel {
            task.cancel()
        }
    }

    private func acquireSlot() async throws {
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if activeFetches < PageLeadFetchLimits.maxConcurrentFetches, waiterOrder.isEmpty {
                    activeFetches += 1
                    lock.unlock()
                    continuation.resume()
                    return
                }
                if waiterOrder.count >= PageLeadFetchLimits.maxQueuedFetches {
                    lock.unlock()
                    continuation.resume(throwing: PageLeadFetchError.queueFull)
                    return
                }
                waiters[waiterID] = continuation
                waiterOrder.append(waiterID)
                lock.unlock()
            }
        } onCancel: {
            self.cancelWaiter(waiterID)
        }
        do {
            try Task.checkCancellation()
        } catch {
            releaseSlot()
            throw error
        }
    }

    private func cancelWaiter(_ waiterID: UUID) {
        lock.lock()
        guard let continuation = waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }
        waiterOrder.removeAll { $0 == waiterID }
        lock.unlock()
        continuation.resume(throwing: CancellationError())
    }

    private func releaseSlot() {
        lock.lock()
        if let nextID = waiterOrder.first {
            waiterOrder.removeFirst()
            let continuation = waiters.removeValue(forKey: nextID)
            lock.unlock()
            continuation?.resume()
            return
        }
        activeFetches = max(0, activeFetches - 1)
        lock.unlock()
    }
}

private struct InFlightPageLeadFetch {
    var id: UUID
    var task: Task<CachedPageLeads, Error>
    var waiterCount: Int
}

private final class WaiterLease: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func releaseOnce(_ body: () -> Void) {
        lock.lock()
        let shouldRelease = !released
        released = true
        lock.unlock()
        if shouldRelease {
            body()
        }
    }
}
