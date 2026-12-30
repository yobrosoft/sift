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
final class PendingPostsAppModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testBackgroundCheckBuffersNewPostsWithoutMutatingVisibleFeed() async throws {
        var feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: feedIDs).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.feedState, .loaded)

        feedIDs = ["fresh", "existing"]
        await model.checkForNewPostsInBackground()

        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertNil(model.bannerError)
    }

    func testBackgroundCheckSwallowsErrorsWithoutSettingBanner() async throws {
        var failFeed = false
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                if failFeed {
                    return .init(
                        status: 500,
                        headers: ["Content-Type": "application/json"],
                        body: Data(#"{"error":"boom"}"#.utf8)
                    )
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["existing"]).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        failFeed = true

        await model.checkForNewPostsInBackground()

        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertNil(model.bannerError)
    }

    func testApplyPendingPostsMergesNewestFirstAndClearsBuffer() async throws {
        var feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: feedIDs, curatedAt: feedIDs == ["existing"]
                        ? "2026-12-26T02:20:00Z"
                        : "2026-12-27T02:20:00Z").utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)

        feedIDs = ["fresh", "existing"]
        await model.checkForNewPostsInBackground()
        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])

        model.applyPendingPosts()

        XCTAssertEqual(model.posts.map(\.id), ["fresh", "existing"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.feedState, .loaded)
    }

    func testPullToRefreshAppliesPendingPostsIntoFeedAndClearsBuffer() async throws {
        let feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: feedIDs).utf8)
                )
            }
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
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadInstructions()
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        model.pendingPosts = [
            Self.makePost(
                id: "pending-local",
                curatedAt: Date(timeIntervalSince1970: 1_798_400_000)
            )
        ]
        XCTAssertEqual(model.pendingPosts.map(\.id), ["pending-local"])
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        await model.refreshFeedFromPull()

        XCTAssertEqual(model.posts.map(\.id), ["pending-local", "existing"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.visiblePosts.map(\.id), ["pending-local", "existing"])
        XCTAssertEqual(model.feedState, .loaded)
    }

    func testPullToRefreshDoesNotApplyPendingPostsAfterSignOut() async throws {
        let holdFeed = DispatchSemaphore(value: 0)
        let feedStarted = expectation(description: "pull feed request started")
        var holdNextFeed = false
        MockURLProtocol.onRequestStarted = { request in
            if holdNextFeed, request.url?.path == "/v1/feed" {
                feedStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                if holdNextFeed {
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(Self.feedJSON(ids: ["existing"]).utf8),
                        hold: holdFeed
                    )
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["existing"]).utf8)
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.loadInstructions()
        model.pendingPosts = [
            Self.makePost(
                id: "pending-local",
                curatedAt: Date(timeIntervalSince1970: 1_798_400_000)
            )
        ]

        holdNextFeed = true
        let pull = Task { await model.refreshFeedFromPull() }
        await fulfillment(of: [feedStarted], timeout: 2)
        await model.signOut()
        holdFeed.signal()
        await pull.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.feedState, .idle)
    }

    func testApplyPendingPostsEnforcesTwoHundredPostCap() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        model.feedState = .loaded
        model.posts = (0..<190).map { index in
            Self.makePost(
                id: "visible-\(index)",
                curatedAt: Date(timeIntervalSince1970: 1_798_200_000 + TimeInterval(index))
            )
        }
        model.pendingPosts = (0..<20).map { index in
            Self.makePost(
                id: "pending-\(index)",
                curatedAt: Date(timeIntervalSince1970: 1_798_300_000 + TimeInterval(index))
            )
        }

        model.applyPendingPosts()

        XCTAssertEqual(model.posts.count, 200)
        XCTAssertEqual(model.posts.first?.id, "pending-19")
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertFalse(model.posts.contains(where: { $0.id == "visible-0" }))
    }

    func testResetLoadReconcilesPendingPostsAlreadyOnTheFeed() async throws {
        var feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: feedIDs).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        feedIDs = ["fresh", "existing"]
        await model.checkForNewPostsInBackground()
        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])

        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
    }

    func testSignOutClearsPendingPosts() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["existing"]).utf8)
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.pendingPosts = [Self.makePost(id: "fresh", curatedAt: Date())]

        await model.signOut()

        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertFalse(model.isSignedIn)
    }

    func testBackgroundRefreshLoopWaitsForIntervalAndPausesWhenInactive() async throws {
        var feedRequests = 0
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                feedRequests += 1
                let ids = feedRequests == 1 ? ["existing"] : ["fresh", "existing"]
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ids).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock, backgroundRefreshInterval: 420)
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(feedRequests, 1)

        model.setScenePhaseActive(true)
        await waitForPendingSleep(clock)
        XCTAssertEqual(feedRequests, 1)
        XCTAssertTrue(model.pendingPosts.isEmpty)

        clock.advance(by: 420)
        await waitUntil { !model.pendingPosts.isEmpty }
        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        model.setScenePhaseActive(false)
        let requestsAfterPause = feedRequests
        await Task.yield()
        XCTAssertEqual(feedRequests, requestsAfterPause)

        model.setScenePhaseActive(true)
        await waitForPendingSleep(clock)
        XCTAssertEqual(feedRequests, requestsAfterPause)
    }

    func testBackgroundCheckDiscardsPriorUserPostsAfterAccountSwitch() async throws {
        let holdFeed = DispatchSemaphore(value: 0)
        let feedStarted = expectation(description: "background feed request started")
        var holdNextFeed = false
        MockURLProtocol.onRequestStarted = { request in
            if holdNextFeed, request.url?.path == "/v1/feed" {
                feedStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                if holdNextFeed {
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(Self.feedJSON(ids: ["prior-user-post"]).utf8),
                        hold: holdFeed
                    )
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["existing"]).utf8)
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, userID: "joel")
        await model.loadFeed(reset: true)

        holdNextFeed = true
        let check = Task { await model.checkForNewPostsInBackground() }
        await fulfillment(of: [feedStarted], timeout: 2)
        holdNextFeed = false

        await model.signOut()
        try await signIn(model, userID: "other")
        await model.loadFeed(reset: true)
        holdFeed.signal()
        let applied = await check.value
        XCTAssertTrue(applied)

        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertFalse(model.pendingPosts.contains(where: { $0.id == "prior-user-post" }))
    }

    func testPendingPostsForActiveFilterScopesPillCount() async throws {
        let model = makeModel()
        try await signIn(model)
        model.pendingPosts = [
            Self.makePost(id: "jack-new", platform: .jack, curatedAt: Date()),
            Self.makePost(id: "hn-new", platform: .hackernews, curatedAt: Date()),
            Self.makePost(id: "web-new", platform: .web, curatedAt: Date()),
        ]

        model.setFeedFilter(.all)
        XCTAssertEqual(model.pendingPostsForActiveFilter.map(\.id), ["jack-new", "hn-new", "web-new"])
        XCTAssertEqual(PendingFeedQueue.pillLabel(forCount: model.pendingPostsForActiveFilter.count), "3 new posts")

        model.setFeedFilter(.platform(.jack))
        XCTAssertEqual(model.pendingPostsForActiveFilter.map(\.id), ["jack-new"])
        XCTAssertEqual(PendingFeedQueue.pillLabel(forCount: model.pendingPostsForActiveFilter.count), "1 new post")

        model.setFeedFilter(.platform(.youtube))
        XCTAssertTrue(model.pendingPostsForActiveFilter.isEmpty)
    }

    func testBackgroundRefreshLoopDoesNotSpinWhenCheckIsAlreadyInFlight() async throws {
        let holdFeed = DispatchSemaphore(value: 0)
        let heldFeedStarted = expectation(description: "held background feed started")
        var feedRequests = 0
        var holdNextFeed = false
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed" {
                feedRequests += 1
                if holdNextFeed {
                    heldFeedStarted.fulfill()
                }
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                if holdNextFeed {
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(Self.feedJSON(ids: ["fresh", "existing"]).utf8),
                        hold: holdFeed
                    )
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(ids: ["existing"]).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock, backgroundRefreshInterval: 420)
        try await signIn(model)
        await model.loadFeed(reset: true)
        await model.checkForNewPostsInBackground()
        let requestsAfterWarmup = feedRequests

        holdNextFeed = true
        let inFlight = Task { await model.checkForNewPostsInBackground() }
        await fulfillment(of: [heldFeedStarted], timeout: 2)

        model.setScenePhaseActive(true)
        clock.advance(by: 420)
        await waitForPendingSleep(clock)
        XCTAssertEqual(feedRequests, requestsAfterWarmup + 1)

        holdFeed.signal()
        let finished = await inFlight.value
        XCTAssertTrue(finished)
        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])
        XCTAssertEqual(feedRequests, requestsAfterWarmup + 1)
    }

    private func makeModel(
        refreshClock: any RefreshClock = ControllableRefreshClock(),
        backgroundRefreshInterval: TimeInterval = 420
    ) -> AppModel {
        let secrets = InMemorySecretStore()
        return AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: refreshClock,
            backgroundRefreshInterval: backgroundRefreshInterval
        )
    }

    private func signIn(_ model: AppModel, userID: String = "joel") async throws {
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token",
            userID: userID
        )
    }

    private func waitForPendingSleep(_ clock: ControllableRefreshClock) async {
        await waitUntil { clock.pendingSleepCount > 0 }
        XCTAssertGreaterThan(clock.pendingSleepCount, 0)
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

    private static func makePost(
        id: String,
        platform: Platform = .web,
        curatedAt: Date
    ) -> Post {
        Post(
            id: id,
            platform: platform,
            url: URL(string: "https://example.com/\(id)")!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            publishedAt: curatedAt,
            curatedAt: curatedAt
        )
    }

    private static func feedJSON(
        ids: [String],
        curatedAt: String = "2026-12-26T02:20:00Z"
    ) -> String {
        let posts = ids.map { id in
            """
            {
              "id": "\(id)",
              "platform": "web",
              "url": "https://example.com/\(id)",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "\(curatedAt)"
            }
            """
        }.joined(separator: ",")
        return """
        {
          "posts": [
            \(posts)
          ],
          "next_cursor": null
        }
        """
    }
}
