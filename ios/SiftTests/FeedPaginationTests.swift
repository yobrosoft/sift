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

        XCTAssertEqual(model.posts.map(\.id), ["jack-cached"])
        XCTAssertEqual(model.posts.first?.platform, .jack)
        XCTAssertGreaterThanOrEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 1)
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
}
