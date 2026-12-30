import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class PageLeadFetchCoordinatorTests: XCTestCase {
    func testCacheHitSkipsDuplicateHTMLFetchForSameCanonicalURL() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML)
        let firstURL = URL(string: "https://blog.example.com/posts/hello?utm_source=sift")!
        let aliasURL = URL(string: "https://blog.example.com/posts/hello")!

        let first = try await coordinator.pageLeads(for: firstURL) { url in
            try await probe.fetch(url)
        }
        let second = try await coordinator.pageLeads(for: aliasURL) { url in
            try await probe.fetch(url)
        }

        XCTAssertEqual(first.discoveredFeedURL?.absoluteString, "https://blog.example.com/feed.xml")
        XCTAssertEqual(second, first)
        let fetchCount = await probe.fetchCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(coordinator.cacheCount, 1)
    }

    func testLRUEvictsOldestCanonicalURLWhenCapacityIsExceeded() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML)

        for index in 0..<PageLeadFetchLimits.maxCacheEntries {
            let url = URL(string: "https://example.com/page-\(index)")!
            _ = try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        XCTAssertEqual(coordinator.cacheCount, PageLeadFetchLimits.maxCacheEntries)
        let fetchesAfterFill = await probe.fetchCount
        XCTAssertEqual(fetchesAfterFill, PageLeadFetchLimits.maxCacheEntries)

        let overflow = URL(string: "https://example.com/page-overflow")!
        _ = try await coordinator.pageLeads(for: overflow) { pageURL in
            try await probe.fetch(pageURL)
        }
        XCTAssertEqual(coordinator.cacheCount, PageLeadFetchLimits.maxCacheEntries)

        let evicted = URL(string: "https://example.com/page-0")!
        XCTAssertNil(coordinator.cachedPageLeads(for: evicted))
        _ = try await coordinator.pageLeads(for: evicted) { pageURL in
            try await probe.fetch(pageURL)
        }
        let fetchesAfterEviction = await probe.fetchCount
        XCTAssertEqual(fetchesAfterEviction, PageLeadFetchLimits.maxCacheEntries + 2)
    }

    func testInFlightCoalescingPerformsSingleHTMLFetch() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let url = URL(string: "https://blog.example.com/posts/shared")!

        async let first = coordinator.pageLeads(for: url) { pageURL in
            try await probe.fetch(pageURL)
        }
        await probe.waitUntilStarted(count: 1)
        let startedAfterFirst = await probe.startedCount
        XCTAssertEqual(startedAfterFirst, 1)

        async let second = coordinator.pageLeads(for: url) { pageURL in
            try await probe.fetch(pageURL)
        }
        try await Task.sleep(for: .milliseconds(40))
        let startedWhileHeld = await probe.startedCount
        XCTAssertEqual(startedWhileHeld, 1)

        await probe.releaseAll()
        let results = try await [first, second]
        XCTAssertEqual(results[0], results[1])
        let fetchCount = await probe.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testConcurrencyCapAllowsAtMostTwoSimultaneousFetches() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let urls = (0..<4).map { URL(string: "https://example.com/concurrent-\($0)")! }

        let tasks = urls.map { url in
            Task {
                try await coordinator.pageLeads(for: url) { pageURL in
                    try await probe.fetch(pageURL)
                }
            }
        }

        await probe.waitUntilStarted(count: 2)
        let startedAfterCap = await probe.startedCount
        XCTAssertEqual(startedAfterCap, 2)
        try await Task.sleep(for: .milliseconds(40))
        let startedWhileHeld = await probe.startedCount
        let maxConcurrent = await probe.maxConcurrent
        XCTAssertEqual(startedWhileHeld, 2)
        XCTAssertEqual(maxConcurrent, 2)
        XCTAssertLessThanOrEqual(coordinator.activeFetchCount, 2)

        await probe.releaseAll()
        for task in tasks {
            _ = try await task.value
        }
        let fetchCount = await probe.fetchCount
        let finalMaxConcurrent = await probe.maxConcurrent
        XCTAssertEqual(fetchCount, 4)
        XCTAssertEqual(finalMaxConcurrent, 2)
    }

    func testQueueFullRejectsFetchesBeyondWaitQueueCapacity() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let activeAndQueued = PageLeadFetchLimits.maxConcurrentFetches + PageLeadFetchLimits.maxQueuedFetches
        let urls = (0..<(activeAndQueued + 1)).map { URL(string: "https://example.com/queue-\($0)")! }

        let held = urls.prefix(activeAndQueued).map { url in
            Task {
                try await coordinator.pageLeads(for: url) { pageURL in
                    try await probe.fetch(pageURL)
                }
            }
        }

        await probe.waitUntilStarted(count: PageLeadFetchLimits.maxConcurrentFetches)
        await waitUntilQueued(coordinator, count: PageLeadFetchLimits.maxQueuedFetches)
        XCTAssertEqual(coordinator.queuedFetchCount, PageLeadFetchLimits.maxQueuedFetches)

        do {
            _ = try await coordinator.pageLeads(for: urls[activeAndQueued]) { pageURL in
                try await probe.fetch(pageURL)
            }
            XCTFail("expected queueFull")
        } catch let error as PageLeadFetchError {
            XCTAssertEqual(error, .queueFull)
        }

        await probe.releaseAll()
        for task in held {
            _ = try await task.value
        }
        XCTAssertEqual(coordinator.queuedFetchCount, 0)
    }

    func testCancellingQueuedWaiterReleasesWaitQueueSlot() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let activeURLs = (0..<PageLeadFetchLimits.maxConcurrentFetches).map {
            URL(string: "https://example.com/active-\($0)")!
        }
        let queuedURL = URL(string: "https://example.com/queued")!

        let active = activeURLs.map { url in
            Task {
                try await coordinator.pageLeads(for: url) { pageURL in
                    try await probe.fetch(pageURL)
                }
            }
        }
        await probe.waitUntilStarted(count: PageLeadFetchLimits.maxConcurrentFetches)

        let queued = Task {
            try await coordinator.pageLeads(for: queuedURL) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        await waitUntilQueued(coordinator, count: 1)
        XCTAssertEqual(coordinator.queuedFetchCount, 1)

        queued.cancel()
        await waitUntilQueued(coordinator, count: 0)
        XCTAssertEqual(coordinator.queuedFetchCount, 0)

        do {
            _ = try await queued.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected.
        }

        await probe.releaseAll()
        for task in active {
            _ = try await task.value
        }
        XCTAssertEqual(coordinator.activeFetchCount, 0)
        XCTAssertEqual(coordinator.queuedFetchCount, 0)

        let followUp = try await coordinator.pageLeads(for: URL(string: "https://example.com/after-cancel")!) { pageURL in
            try await probe.fetch(pageURL)
        }
        XCTAssertEqual(followUp.discoveredFeedURL?.absoluteString, "https://blog.example.com/feed.xml")
    }

    func testCancellingOneCoalescedCallerLeavesSharedFetchForRemainingWaiter() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let url = URL(string: "https://blog.example.com/posts/shared-cancel")!

        let first = Task {
            try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        await probe.waitUntilStarted(count: 1)

        let second = Task {
            try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        let startedWhileHeld = await probe.startedCount
        XCTAssertEqual(startedWhileHeld, 1)

        first.cancel()
        try await Task.sleep(for: .milliseconds(40))
        let startedAfterFirstCancel = await probe.startedCount
        XCTAssertEqual(startedAfterFirstCancel, 1)
        XCTAssertEqual(coordinator.inFlightCount, 1)

        await probe.releaseAll()
        let remaining = try await second.value
        XCTAssertEqual(remaining.discoveredFeedURL?.absoluteString, "https://blog.example.com/feed.xml")
        do {
            _ = try await first.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
        let fetchCount = await probe.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testCancellingAllCoalescedCallersCancelsUnderlyingFetch() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let url = URL(string: "https://blog.example.com/posts/shared-cancel-all")!

        let first = Task {
            try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        await probe.waitUntilStarted(count: 1)
        let second = Task {
            try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        try await Task.sleep(for: .milliseconds(40))

        first.cancel()
        second.cancel()
        await probe.releaseAll()

        for task in [first, second] {
            do {
                _ = try await task.value
                XCTFail("expected cancellation")
            } catch is CancellationError {
                // Expected.
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        await waitUntilInFlightCleared(coordinator)
        XCTAssertEqual(coordinator.inFlightCount, 0)
        XCTAssertEqual(coordinator.cacheCount, 0)
    }

    func testLRUHitPromotesEntrySoItIsNotEvictedNext() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML)

        for index in 0..<PageLeadFetchLimits.maxCacheEntries {
            let url = URL(string: "https://example.com/lru-\(index)")!
            _ = try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }

        let promoted = URL(string: "https://example.com/lru-0")!
        _ = try await coordinator.pageLeads(for: promoted) { pageURL in
            try await probe.fetch(pageURL)
        }
        let fetchesAfterPromotion = await probe.fetchCount
        XCTAssertEqual(fetchesAfterPromotion, PageLeadFetchLimits.maxCacheEntries)

        let overflow = URL(string: "https://example.com/lru-overflow")!
        _ = try await coordinator.pageLeads(for: overflow) { pageURL in
            try await probe.fetch(pageURL)
        }

        XCTAssertNotNil(coordinator.cachedPageLeads(for: promoted))
        XCTAssertNil(coordinator.cachedPageLeads(for: URL(string: "https://example.com/lru-1")!))
        let fetchesAfterEviction = await probe.fetchCount
        XCTAssertEqual(fetchesAfterEviction, PageLeadFetchLimits.maxCacheEntries + 1)
    }

    func testCancelAllClearsCacheAndCancelsInFlightFetches() async throws {
        let coordinator = PageLeadFetchCoordinator()
        let probe = HTMLFetchProbe(html: Self.rssHTML, hold: true)
        let url = URL(string: "https://example.com/cancel-me")!

        let task = Task {
            try await coordinator.pageLeads(for: url) { pageURL in
                try await probe.fetch(pageURL)
            }
        }
        await probe.waitUntilStarted(count: 1)
        let startedBeforeCancel = await probe.startedCount
        XCTAssertEqual(startedBeforeCancel, 1)
        coordinator.cancelAll()
        await probe.releaseAll()

        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        XCTAssertEqual(coordinator.cacheCount, 0)
        XCTAssertNil(coordinator.cachedPageLeads(for: url))
    }

    @MainActor
    func testResetLoadedContentClearsPageLeadCacheAndBlocksPostSignOutWrites() async throws {
        let html = Self.rssHTML
        let fetcher = HoldingExpansionLeadFetcher(html: html)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        let post = Post(
            id: "article-1",
            platform: .web,
            url: URL(string: "https://blog.example.com/posts/hello")!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Hello",
            publishedAt: Date(),
            curatedAt: Date()
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await fetcher.waitUntilStarted(count: 1)
        let startedFetches = await fetcher.startedFetchCount
        XCTAssertEqual(startedFetches, 1)
        XCTAssertEqual(model.pageLeadCacheCountForTesting, 0)

        model.isSignedIn = false
        model.authGeneration += 1
        model.resetLoadedContent()
        await fetcher.releaseAll()
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(model.pageLeadCacheCountForTesting, 0)
        XCTAssertTrue(model.expansionLeadsForTesting.isEmpty)
        XCTAssertFalse(model.expansionLeadsForTesting.contains(where: { $0.id.hasPrefix("rss:") }))
    }

    @MainActor
    func testRepeatedEngagementReusesCachedPageLeadsWithoutSecondHTMLFetch() async throws {
        let fetcher = HoldingExpansionLeadFetcher(html: Self.rssHTML, hold: false)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        let post = Post(
            id: "article-2",
            platform: .web,
            url: URL(string: "https://blog.example.com/posts/cached")!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Cached",
            publishedAt: Date(),
            curatedAt: Date()
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await waitUntil {
            model.pageLeadCacheCountForTesting == 1
                && model.expansionLeadsForTesting.contains(where: { $0.kind == .rssFeed })
        }
        let firstFetches = await fetcher.htmlFetchCount
        XCTAssertEqual(firstFetches, 1)
        XCTAssertTrue(model.expansionLeadsForTesting.contains(where: { $0.kind == .rssFeed }))

        model.recordEngagementForTesting(post, kind: .boost)
        await waitUntil { model.engagementEventsForTesting.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        let secondFetches = await fetcher.htmlFetchCount
        XCTAssertEqual(secondFetches, 1)
        XCTAssertEqual(model.pageLeadCacheCountForTesting, 1)
    }

    @MainActor
    func testYouTubeHandleAliasResolutionIsBoundedCoalescedAndCached() async throws {
        let fetcher = HoldingExpansionLeadFetcher(html: Self.youtubeHandleHTML, hold: true)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            youtubeHandleChannelIDStore: InMemoryYouTubeHandleChannelIDStore(),
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        let first = Post(
            id: "yt-handle-1",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/@mkbhd")!,
            authorName: "MKBHD",
            authorHandle: "@mkbhd",
            summary: "Channel",
            publishedAt: Date(),
            curatedAt: Date()
        )
        let second = Post(
            id: "yt-handle-2",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/@mkbhd")!,
            authorName: "MKBHD",
            authorHandle: "@mkbhd",
            summary: "Channel again",
            publishedAt: Date(),
            curatedAt: Date()
        )

        model.recordEngagementForTesting(first, kind: .openedLink)
        await fetcher.waitUntilStarted(count: 1)
        model.recordEngagementForTesting(second, kind: .boost)
        try await Task.sleep(for: .milliseconds(40))
        let startedWhileHeld = await fetcher.startedFetchCount
        XCTAssertEqual(startedWhileHeld, 1)
        XCTAssertLessThanOrEqual(model.pageLeadFetchCoordinator.activeFetchCount, 2)

        await fetcher.releaseAll()
        await waitUntil { model.pageLeadCacheCountForTesting == 1 }
        let fetchesAfterCoalesce = await fetcher.htmlFetchCount
        XCTAssertEqual(fetchesAfterCoalesce, 1)

        model.recordEngagementForTesting(first, kind: .dwell)
        await waitUntil { model.engagementEventsForTesting.count == 3 }
        try await Task.sleep(for: .milliseconds(50))
        let fetchesAfterCacheHit = await fetcher.htmlFetchCount
        XCTAssertEqual(fetchesAfterCacheHit, 1)
        XCTAssertEqual(model.pageLeadCacheCountForTesting, 1)
    }

    @MainActor
    func testYouTubeHandleFetchesHonorCoordinatorConcurrencyCap() async throws {
        let fetcher = HoldingExpansionLeadFetcher(html: Self.youtubeHandleHTML, hold: true)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            youtubeHandleChannelIDStore: InMemoryYouTubeHandleChannelIDStore(),
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        for index in 0..<3 {
            let post = Post(
                id: "yt-cap-\(index)",
                platform: .youtube,
                url: URL(string: "https://www.youtube.com/@channel\(index)")!,
                authorName: "Channel \(index)",
                authorHandle: "@channel\(index)",
                summary: "Channel",
                publishedAt: Date(),
                curatedAt: Date()
            )
            model.recordEngagementForTesting(post, kind: .openedLink)
        }

        await fetcher.waitUntilStarted(count: 2)
        try await Task.sleep(for: .milliseconds(40))
        let startedWhileHeld = await fetcher.startedFetchCount
        XCTAssertEqual(startedWhileHeld, 2)
        XCTAssertLessThanOrEqual(model.pageLeadFetchCoordinator.activeFetchCount, 2)

        await fetcher.releaseAll()
        await waitUntil { model.pageLeadCacheCountForTesting == 3 }
        let fetches = await fetcher.htmlFetchCount
        XCTAssertEqual(fetches, 3)
    }

    @MainActor
    func testWarmYouTubeHandleCacheResolvesAliasWithZeroNetworkCalls() async throws {
        let handleStore = InMemoryYouTubeHandleChannelIDStore()
        handleStore.store(channelID: "UCBJycsmduvYEL83R_U4JriQ", forHandle: "@mkbhd")
        let fetcher = HoldingExpansionLeadFetcher(html: Self.youtubeHandleHTML, hold: false)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            youtubeHandleChannelIDStore: handleStore,
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        let post = Post(
            id: "yt-warm",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/@mkbhd")!,
            authorName: "MKBHD",
            authorHandle: "@mkbhd",
            summary: "Channel",
            publishedAt: Date(),
            curatedAt: Date()
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await waitUntil { model.engagementEventsForTesting.count == 1 }
        try await Task.sleep(for: .milliseconds(50))

        let fetches = await fetcher.htmlFetchCount
        XCTAssertEqual(fetches, 0)
        XCTAssertEqual(model.pageLeadCacheCountForTesting, 0)
        XCTAssertTrue(model.expansionLeadsForTesting.contains(where: { $0.id == "youtube:UCBJycsmduvYEL83R_U4JriQ" || $0.id == "youtube:@mkbhd" }))
    }

    @MainActor
    func testYouTubeHandleCacheMissPopulatesPersistentStoreThroughCoordinator() async throws {
        let handleStore = InMemoryYouTubeHandleChannelIDStore()
        let fetcher = HoldingExpansionLeadFetcher(html: Self.youtubeHandleHTMLWithFeed, hold: false)
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            youtubeHandleChannelIDStore: handleStore,
            leadFetcher: fetcher
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"

        let post = Post(
            id: "yt-miss",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/@mkbhd")!,
            authorName: "MKBHD",
            authorHandle: "@mkbhd",
            summary: "Channel",
            publishedAt: Date(),
            curatedAt: Date()
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await waitUntil { handleStore.channelID(forHandle: "@mkbhd") == "UCBJycsmduvYEL83R_U4JriQ" }
        let fetches = await fetcher.htmlFetchCount
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), "UCBJycsmduvYEL83R_U4JriQ")
        XCTAssertFalse(model.expansionLeadsForTesting.contains(where: { $0.kind == .rssFeed }))
        XCTAssertFalse(model.expansionLeadsForTesting.contains(where: { $0.id.hasPrefix("rss:") }))
    }

    private func waitUntilQueued(
        _ coordinator: PageLeadFetchCoordinator,
        count: Int,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while coordinator.queuedFetchCount != count, Date() < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.queuedFetchCount, count)
    }

    private func waitUntilInFlightCleared(
        _ coordinator: PageLeadFetchCoordinator,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while coordinator.inFlightCount != 0, Date() < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.inFlightCount, 0)
    }

    private static let rssHTML = """
    <html><head>
    <link rel="alternate" type="application/rss+xml" href="https://blog.example.com/feed.xml">
    </head></html>
    """

    private static let youtubeHandleHTML = """
    <html><head>
    <link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">
    <link rel="canonical" href="https://www.youtube.com/@mkbhd">
    <meta itemprop="channelId" content="UCBJycsmduvYEL83R_U4JriQ">
    </head></html>
    """

    private static let youtubeHandleHTMLWithFeed = """
    <html><head>
    <link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">
    <link rel="canonical" href="https://www.youtube.com/@mkbhd">
    <meta itemprop="channelId" content="UCBJycsmduvYEL83R_U4JriQ">
    <link rel="alternate" type="application/atom+xml" href="https://www.youtube.com/feeds/videos.xml?channel_id=UCBJycsmduvYEL83R_U4JriQ">
    </head></html>
    """
}

private actor HTMLFetchProbe {
    private let html: String
    private var hold: Bool
    private(set) var fetchCount = 0
    private(set) var startedCount = 0
    private(set) var currentConcurrent = 0
    private(set) var maxConcurrent = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(html: String, hold: Bool = false) {
        self.html = html
        self.hold = hold
    }

    func fetch(_ url: URL) async throws -> String {
        _ = url
        startedCount += 1
        currentConcurrent += 1
        maxConcurrent = max(maxConcurrent, currentConcurrent)
        if hold {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        currentConcurrent -= 1
        fetchCount += 1
        try Task.checkCancellation()
        return html
    }

    func waitUntilStarted(count: Int) async {
        let deadline = Date().addingTimeInterval(2)
        while startedCount < count, Date() < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func releaseAll() {
        hold = false
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private actor HoldingExpansionLeadFetcher: ExpansionLeadFetching {
    private let html: String
    private var hold: Bool
    private(set) var htmlFetchCount = 0
    private(set) var startedFetchCount = 0
    private var startedCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(html: String, hold: Bool = true) {
        self.html = html
        self.hold = hold
    }

    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        _ = lead
        _ = limit
        return []
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        startedCount += 1
        startedFetchCount += 1
        htmlFetchCount += 1
        if hold {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        try Task.checkCancellation()
        return html
    }

    func waitUntilStarted(count: Int) async {
        let deadline = Date().addingTimeInterval(2)
        while startedCount < count, Date() < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func releaseAll() {
        hold = false
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
