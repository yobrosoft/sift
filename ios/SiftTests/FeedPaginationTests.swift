import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
final class FeedPaginationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testEmptyFirstPageWithCursorAdvancesToVisiblePosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            if cursor == "scan-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["visible"], nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: [], nextCursor: "scan-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["visible"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.hasMorePages)
        XCTAssertEqual(model.feedState, .loaded)
    }

    func testEmptyLoadMorePageWithCursorKeepsPagingAndAppendsLaterPosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            switch cursor {
            case "scan-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: [], nextCursor: "scan-3").utf8)
                )
            case "scan-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["later"], nextCursor: nil).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["first"], nextCursor: "scan-2").utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["first"])
        XCTAssertEqual(model.nextCursor, "scan-2")
        XCTAssertTrue(model.hasMorePages)

        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["first", "later"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.hasMorePages)
    }

    func testShortPageWithNonEmptyCursorKeepsPagingEnabled() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            if cursor == "scan-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["only-one"], nextCursor: "scan-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["only-one"])
        XCTAssertEqual(model.nextCursor, "scan-2")
        XCTAssertTrue(model.hasMorePages)

        await model.loadMoreIfNeeded(current: model.posts[0])
        XCTAssertEqual(model.posts.map(\.id), ["only-one", "page-2"])
        XCTAssertFalse(model.hasMorePages)
    }

    func testEmptyPagesStopAfterBoundAndLeaveCursorActive() async throws {
        var requests = 0
        MockURLProtocol.setHandler { request in
            requests += 1
            let cursor = Self.cursor(from: request) ?? "start"
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: [], nextCursor: "\(cursor)-next").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.hasMorePages)
        XCTAssertTrue(model.feedPagingPaused)
        XCTAssertFalse(model.shouldAutoAdvanceFeed)
        XCTAssertNotNil(model.nextCursor)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertEqual(requests, FeedPagination.maxEmptyPageAdvances + 1)
    }

    func testJackFilterAdvancesUntilMatchingPostAppearsOnLaterPage() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["hn-2"], platform: "hackernews", nextCursor: "page-3").utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["jack-3"], platform: "jack", nextCursor: nil).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["hn-1"], platform: "hackernews", nextCursor: "page-2").utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["hn-1"])

        model.setFeedFilter(.platform(.jack))
        XCTAssertTrue(model.visiblePosts.isEmpty)

        await model.ensureVisiblePostsForActiveFilter()

        XCTAssertEqual(model.visiblePosts.map(\.id), ["jack-3"])
        XCTAssertEqual(model.posts.map(\.id), ["hn-1", "hn-2", "jack-3"])
        XCTAssertFalse(model.hasMorePages)
        XCTAssertFalse(model.feedPagingPaused)
    }

    func testJackFilterKeepsAdvancingWhenNextPageHasOnlyNonMatchingPosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["hn-2"], platform: "hackernews", nextCursor: "page-3").utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["jack-3"], platform: "jack", nextCursor: nil).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["jack-1"], platform: "jack", nextCursor: "page-2").utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.setFeedFilter(.platform(.jack))
        XCTAssertEqual(model.visiblePosts.map(\.id), ["jack-1"])

        await model.loadMoreIfNeeded(current: model.visiblePosts[0])

        XCTAssertEqual(model.visiblePosts.map(\.id), ["jack-1", "jack-3"])
        XCTAssertEqual(model.posts.map(\.id), ["jack-1", "hn-2", "jack-3"])
        XCTAssertFalse(model.hasMorePages)
    }

    func testFilteredPaginationStopsAtCapWhenNoMatchingPostsAppear() async throws {
        var requests = 0
        MockURLProtocol.setHandler { request in
            requests += 1
            let cursor = Self.cursor(from: request)
            let next = cursor == nil ? "page-2" : "\(cursor!)-next"
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["hn-\(requests)"], platform: "hackernews", nextCursor: next).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.setFeedFilter(.platform(.jack))
        XCTAssertTrue(model.visiblePosts.isEmpty)

        let requestsAfterFirstPage = requests
        await model.ensureVisiblePostsForActiveFilter()

        XCTAssertTrue(model.visiblePosts.isEmpty)
        XCTAssertTrue(model.hasMorePages)
        XCTAssertTrue(model.feedPagingPaused)
        XCTAssertEqual(requests - requestsAfterFirstPage, FeedPagination.maxEmptyPageAdvances)
    }

    func testSwitchingBackToAllResumesPaginationAfterFilteredCap() async throws {
        var requests = 0
        MockURLProtocol.setHandler { request in
            requests += 1
            let cursor = Self.cursor(from: request)
            let next = cursor == nil ? "page-2" : "\(cursor!)-next"
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["hn-\(requests)"], platform: "hackernews", nextCursor: next).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.setFeedFilter(.platform(.jack))
        await model.ensureVisiblePostsForActiveFilter()
        XCTAssertTrue(model.feedPagingPaused)
        XCTAssertTrue(model.visiblePosts.isEmpty)

        model.setFeedFilter(.all)
        XCTAssertFalse(model.feedPagingPaused)
        XCTAssertFalse(model.visiblePosts.isEmpty)

        let countBefore = model.posts.count
        await model.loadMoreIfNeeded(current: model.visiblePosts.last!)
        XCTAssertGreaterThan(model.posts.count, countBefore)
        XCTAssertEqual(model.visiblePosts.count, model.posts.count)
    }

    func testEnsureVisiblePostsDoesNotPauseWhileLoadIsInFlight() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "filtered page request started")
        MockURLProtocol.onRequestStarted = { request in
            if Self.cursor(from: request) == "page-2" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                hold.wait()
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["jack-2"], platform: "jack", nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["hn-1"], platform: "hackernews", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.setFeedFilter(.platform(.jack))

        let first = Task { await model.ensureVisiblePostsForActiveFilter() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoadingMore)

        await model.ensureVisiblePostsForActiveFilter()
        XCTAssertFalse(model.feedPagingPaused)

        hold.signal()
        await first.value
        XCTAssertEqual(model.visiblePosts.map(\.id), ["jack-2"])
        XCTAssertFalse(model.feedPagingPaused)
    }

    func testCancelledLoadMoreClearsLoadingFlagAndAllowsLaterPagination() async throws {
        #if canImport(Darwin)
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "load-more request started")
        started.assertForOverFulfill = false
        MockURLProtocol.onRequestStarted = { request in
            if Self.cursor(from: request) == "page-2" {
                started.fulfill()
            }
        }
        #endif
        var page2Attempts = 0
        MockURLProtocol.setHandler { request in
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                page2Attempts += 1
                if page2Attempts == 1 {
                    #if canImport(Darwin)
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: "page-3").utf8),
                        hold: hold
                    )
                    #else
                    throw URLError(.cancelled)
                    #endif
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: "page-3").utf8)
                )
            }
            if cursor == "page-3" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-3"], nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["page-1"], nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["page-1"])

        let loadMore = Task { await model.loadFeed(reset: false) }
        #if canImport(Darwin)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoadingMore)
        loadMore.cancel()
        hold.signal()
        #endif
        await waitUntil { !model.isLoadingMore }
        _ = await loadMore.result

        XCTAssertFalse(model.isLoadingMore)
        XCTAssertNil(model.bannerError)

        if model.nextCursor != nil {
            await model.loadFeed(reset: false)
        }
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertGreaterThan(model.posts.count, 1)
    }

    func testPullToRefreshReloadsFeedAndRequestsCurationWhenUnlocked() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            if request.url?.path == "/v1/instructions" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["jack-cached"], platform: "jack", nextCursor: nil).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadInstructions()
        await model.refreshFeedFromPull()
        await waitUntil { MockURLProtocol.requestCount(path: "/v1/refresh") == 1 }

        XCTAssertEqual(model.posts.map(\.id), ["jack-cached"])
        XCTAssertEqual(model.posts.first?.platform, .jack)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertTrue(model.isRefreshLocked)
    }

    func testPullToRefreshDoesNotStartASecondRefreshWhileLocked() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            if request.url?.path == "/v1/instructions" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: ["existing"], nextCursor: nil).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadInstructions()
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)

        await model.refreshFeedFromPull()

        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertTrue(model.isRefreshLocked)
    }

    private func makeModel() -> AppModel {
        let secrets = InMemorySecretStore()
        return AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: ControllableRefreshClock()
        )
    }

    private func signIn(_ model: AppModel) async throws {
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token"
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            await Task.yield()
        }
        XCTAssertTrue(condition())
    }

    private static func cursor(from request: URLRequest) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "cursor" })?
            .value
    }

    private static func feedJSON(
        ids: [String],
        platform: String = "web",
        nextCursor: String?
    ) -> String {
        let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
        let posts = ids.map { id in
            """
            {
              "id": "\(id)",
              "platform": "\(platform)",
              "url": "https://example.com/\(id)",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
            """
        }.joined(separator: ",")
        return """
        {
          "posts": [
            \(posts)
          ],
          "next_cursor": \(cursor)
        }
        """
    }

    func testRefreshPollPreservesLoadedPagesAndNextCursor() async throws {
        var page1IDs = ["page-1"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = Self.cursor(from: request)
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: "page-3").utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-3"], nextCursor: nil).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: page1IDs, nextCursor: "page-2").utf8)
                )
            }
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["page-1", "page-2"])
        XCTAssertEqual(model.nextCursor, "page-3")
        XCTAssertTrue(model.hasMorePages)

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["page-1", "page-2"])

        page1IDs = ["fresh", "page-1"]
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["fresh", "page-1", "page-2"])
        XCTAssertEqual(model.posts.filter { $0.id == "page-2" }.count, 1)
        XCTAssertEqual(model.nextCursor, "page-3")
        XCTAssertTrue(model.hasMorePages)
        XCTAssertEqual(model.feedState, .loaded)

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.map(\.id), ["fresh", "page-1", "page-2", "page-3"])
        XCTAssertNil(model.nextCursor)
    }

    func testRefreshPollOnFirstPageStillUpdatesPostsAndNextCursor() async throws {
        var page1IDs = ["existing"]
        var page1Cursor: String? = "page-2"
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: page1IDs, nextCursor: page1Cursor).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.nextCursor, "page-2")

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)

        page1IDs = ["fresh", "existing"]
        page1Cursor = nil
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["fresh", "existing"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.hasMorePages)
        XCTAssertEqual(model.feedState, .loaded)
    }

    func testRefreshPollPreservesPageTwoAfterDismissingDownToOnePage() async throws {
        let page1IDs = (1...20).map { "p1-\($0)" }
        var polledPage1IDs = page1IDs
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["p2-1", "p2-2", "p2-3"], nextCursor: "page-3").utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: polledPage1IDs, nextCursor: "page-2").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.count, 23)
        XCTAssertEqual(model.nextCursor, "page-3")

        let dismissIDs = ["p1-1", "p1-2", "p1-3", "p1-4"]
        for id in dismissIDs {
            let post = try XCTUnwrap(model.posts.first(where: { $0.id == id }))
            model.dismissPost(post)
        }
        XCTAssertEqual(model.posts.count, 19)
        XCTAssertLessThanOrEqual(model.posts.count, SiftAPIClient.defaultFeedLimit)
        XCTAssertEqual(model.posts.suffix(3).map(\.id), ["p2-1", "p2-2", "p2-3"])

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)

        polledPage1IDs = ["fresh"] + page1IDs.filter { !dismissIDs.contains($0) }
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertTrue(model.posts.contains(where: { $0.id == "fresh" }))
        XCTAssertEqual(model.posts.filter { $0.id.hasPrefix("p2-") }.map(\.id), ["p2-1", "p2-2", "p2-3"])
        XCTAssertEqual(model.nextCursor, "page-3")
        XCTAssertTrue(model.hasMorePages)
        XCTAssertTrue(model.hasLoadedAdditionalFeedPages)
    }

    func testRefreshPollFallsBackWhenFreshPageOneDoesNotOverlapLoadedPosts() async throws {
        var page1IDs = ["page-1"]
        var page1Cursor: String? = "page-2"
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: page1IDs, nextCursor: page1Cursor).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["page-1", "page-2"])
        XCTAssertNil(model.nextCursor)
        XCTAssertTrue(model.hasLoadedAdditionalFeedPages)

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)

        let burstIDs = (1...20).map { "burst-\($0)" }
        page1IDs = burstIDs
        page1Cursor = "burst-2"
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), burstIDs)
        XCTAssertFalse(model.posts.contains(where: { $0.id == "page-1" || $0.id == "page-2" }))
        XCTAssertEqual(model.nextCursor, "burst-2")
        XCTAssertTrue(model.hasMorePages)
        XCTAssertFalse(model.hasLoadedAdditionalFeedPages)
    }

    func testRefreshPollPreservesFullFirstPageAndExhaustedCursor() async throws {
        let page1IDs = (1...20).map { "p1-\($0)" }
        var polledPage1IDs = page1IDs
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["p2-1", "p2-2"], nextCursor: nil).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: polledPage1IDs, nextCursor: "page-2").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), page1IDs)
        XCTAssertEqual(model.posts.count, SiftAPIClient.defaultFeedLimit)

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.map(\.id), page1IDs + ["p2-1", "p2-2"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.hasMorePages)

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)

        polledPage1IDs = ["fresh"] + Array(page1IDs.dropLast())
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.first?.id, "fresh")
        XCTAssertTrue(model.posts.contains(where: { $0.id == "p2-1" }))
        XCTAssertTrue(model.posts.contains(where: { $0.id == "p2-2" }))
        XCTAssertEqual(model.posts.filter { $0.id == "p2-1" }.count, 1)
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.hasMorePages)
        XCTAssertTrue(model.hasLoadedAdditionalFeedPages)
    }

    func testRefreshPollPreservesPageTwoAfterDismissingAllOfPageOne() async throws {
        var page1IDs = ["page-1"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = Self.cursor(from: request)
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["page-2"], nextCursor: "page-3").utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(ids: page1IDs, nextCursor: "page-2").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: clock
        )
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["page-1", "page-2"])
        XCTAssertEqual(model.nextCursor, "page-3")

        let pageOne = try XCTUnwrap(model.posts.first(where: { $0.id == "page-1" }))
        model.dismissPost(pageOne)
        XCTAssertEqual(model.posts.map(\.id), ["page-2"])
        XCTAssertEqual(model.nextCursor, "page-3")

        await model.requestRefresh(reloadFeed: false)
        XCTAssertTrue(model.isRefreshLocked)

        page1IDs = ["fresh", "page-1"]
        await waitUntil { clock.pendingSleepCount > 0 }
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertTrue(model.posts.contains(where: { $0.id == "page-2" }))
        XCTAssertEqual(model.posts.filter { $0.id == "page-2" }.count, 1)
        XCTAssertEqual(model.nextCursor, "page-3")
        XCTAssertTrue(model.hasMorePages)
        XCTAssertTrue(model.hasLoadedAdditionalFeedPages)
    }
}
