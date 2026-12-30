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
        await waitUntil { model.pageLeadCacheCountForTesting == 1 }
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

    private static let rssHTML = """
    <html><head>
    <link rel="alternate" type="application/rss+xml" href="https://blog.example.com/feed.xml">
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
