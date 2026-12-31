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
final class AppleIntelligenceRefreshTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testAppleIntelligenceRefreshSkipsBackendRefreshAndPolling() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let candidate = Self.candidate(title: "Kept story", url: "https://example.com/kept")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "A useful story.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(decideCount, 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 0)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.title), ["Kept story"])
        XCTAssertEqual(model.refreshStatus, "Updated with 1 new post via Apple Intelligence")
        XCTAssertNil(model.bannerError)
    }

    func testKeptPostsMergeDedupedByCanonicalURLAndDropStalePagination() async throws {
        let holdMore = DispatchSemaphore(value: 0)
        let moreStarted = expectation(description: "pagination request started")
        MockURLProtocol.onRequestStarted = { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                moreStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "stale-more", url: "https://example.com/stale-more").utf8),
                    hold: holdMore
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "existing", url: "https://example.com/existing", nextCursor: "page-2").utf8)
            )
        }

        let first = Self.candidate(
            title: "Fresh story",
            url: "https://example.com/fresh/?utm_source=hn",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
        let duplicate = Self.candidate(
            title: "Fresh story again",
            url: "https://example.com/fresh#comments",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_200)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [first], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: first, keep: true, summary: "Fresh summary.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.nextCursor, "page-2")

        let loadMore = Task { await model.loadFeed(reset: false) }
        await fulfillment(of: [moreStarted], timeout: 2)
        XCTAssertTrue(model.isLoadingMore)

        await model.requestRefresh()
        XCTAssertEqual(model.posts.map(\.id), [LocalPostID.make(for: first.url), "existing"])
        XCTAssertEqual(model.refreshStatus, "Updated with 1 new post via Apple Intelligence")

        holdMore.signal()
        await loadMore.value
        XCTAssertEqual(model.posts.map(\.id), [LocalPostID.make(for: first.url), "existing"])
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-more" }))
        XCTAssertFalse(model.isLoadingMore)

        await fetcher.setResult(FeedSourceFetchResult(candidates: [duplicate], errors: []))
        await engine.setDecisions([CandidateDecision(candidate: duplicate, keep: true, summary: "Should not duplicate.")])
        await model.requestRefresh()

        XCTAssertEqual(model.posts.map(\.id), [LocalPostID.make(for: first.url), "existing"])
        XCTAssertEqual(model.posts.count, 2)
        XCTAssertEqual(model.refreshStatus, "No new matching posts found.")
        let secondFetchCount = await fetcher.fetchCount
        let secondDecideCount = await engine.decideCount
        XCTAssertEqual(secondFetchCount, 2)
        XCTAssertEqual(secondDecideCount, 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
    }

    func testDoubleTapDuringOnDeviceRefreshIsANoOp() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let candidate = Self.candidate(title: "Held story", url: "https://example.com/held")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        await fetcher.setHoldUntilReleased(true)
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Held summary.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let first = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let count = await fetcher.fetchCount
            return count == 1 && model.isRefreshing
        }
        XCTAssertTrue(model.isRefreshLocked)

        await model.requestRefresh()
        let heldFetchCount = await fetcher.fetchCount
        let heldDecideCount = await engine.decideCount
        XCTAssertEqual(heldFetchCount, 1)
        XCTAssertEqual(heldDecideCount, 0)

        await fetcher.release()
        await first.value

        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(decideCount, 1)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
    }

    func testNoEnabledSourcesShowsSettingsGuidanceAndReleasesLock() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let fetcher = MockFeedSourceFetcher(result: FeedSourceFetchResult(candidates: [], errors: []))
        let engine = MockDecisionEngine(decisions: [])
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 0)
        XCTAssertEqual(decideCount, 0)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(
            model.refreshStatus,
            "Add or enable a Hacker News or YouTube source in Settings → Sources."
        )
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
    }

    func testOnlyXSourcesWithoutTokenShowsMissingTokenPromptAndReleasesLock() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let fetcher = MockFeedSourceFetcher(result: FeedSourceFetchResult(candidates: [], errors: []))
        let engine = MockDecisionEngine(decisions: [])
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .x, identifier: "@openai")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 0)
        XCTAssertEqual(decideCount, 0)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.refreshStatus, XSourceNotice.missingToken)
        XCTAssertEqual(model.xSourceNotice, XSourceNotice.missingToken)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
    }

    func testUnavailableDecisionEngineSurfacesErrorWithoutBackendFallback() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not fall back to POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let candidate = Self.candidate(title: "Story", url: "https://example.com/story")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(decisions: [])
        await engine.setError(
            DecisionEngineError.unavailable(
                reason: "Apple Intelligence is turned off on this device."
            )
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .youtube, identifier: "@mkbhd")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(decideCount, 1)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.bannerError, "Apple Intelligence is turned off on this device.")
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)

        await engine.setError(nil)
        await engine.setDecisions([CandidateDecision(candidate: candidate, keep: true, summary: "Recovered.")])
        await model.requestRefresh()
        let recoveredDecideCount = await engine.decideCount
        XCTAssertEqual(recoveredDecideCount, 2)
        XCTAssertEqual(model.posts.count, 1)
        XCTAssertNil(model.bannerError)
    }

    func testSignOutDuringOnDeviceRefreshDropsStaleResults() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let candidate = Self.candidate(title: "Stale story", url: "https://example.com/stale")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        await fetcher.setHoldUntilReleased(true)
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Should be dropped.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let count = await fetcher.fetchCount
            return count == 1 && model.isRefreshing
        }

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)
        XCTAssertTrue(model.posts.isEmpty)

        await fetcher.release()
        await refresh.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)
        XCTAssertNil(model.bannerError)
        XCTAssertTrue(model.posts.isEmpty)
        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 0)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 0)
    }

    func testLocalPostsSurvivePullToRefreshAndRelaunchThenIsolateByAccount() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "backend", url: "https://example.com/backend").utf8)
            )
        }

        let candidate = Self.candidate(title: "Local story", url: "https://example.com/local")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Local summary.")]
        )
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let model = makeModel(fetcher: fetcher, engine: engine, settingsStore: store, secrets: secrets)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()
        let localID = LocalPostID.make(for: candidate.url)
        XCTAssertEqual(model.posts.map(\.id), [localID])

        await model.loadFeed(reset: true)
        XCTAssertEqual(Set(model.posts.map(\.id)), Set([localID, "backend"]))
        XCTAssertEqual(model.posts.first?.id, localID)

        let relaunched = makeModel(
            fetcher: MockFeedSourceFetcher(result: FeedSourceFetchResult(candidates: [], errors: [])),
            engine: MockDecisionEngine(decisions: []),
            settingsStore: store,
            secrets: secrets
        )
        try await signIn(relaunched)
        await relaunched.loadFeed(reset: true)
        XCTAssertEqual(Set(relaunched.posts.map(\.id)), Set([localID, "backend"]))

        await relaunched.signOut()
        XCTAssertTrue(relaunched.posts.isEmpty)

        try await relaunched.applyAuthenticatedSessionForTesting(
            accessToken: "token-b",
            refreshToken: "refresh-b",
            userID: "other-user"
        )
        await relaunched.loadFeed(reset: true)
        XCTAssertEqual(relaunched.posts.map(\.id), ["backend"])
        XCTAssertFalse(relaunched.posts.contains(where: { $0.id == localID }))
    }

    func testLoadFeedDedupesBackendPostsAgainstLocalCanonicalURLs() async throws {
        var page = "reset"
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if page == "reset" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "existing", url: "https://example.com/existing", nextCursor: "page-2").utf8)
                )
            }
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "backend-dup", url: "https://example.com/local/?utm_source=feed").utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "backend-dup", url: "https://example.com/local#comments", nextCursor: "page-2").utf8)
            )
        }

        let candidate = Self.candidate(title: "Local story", url: "https://example.com/local")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Local summary.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        await model.requestRefresh()
        let localID = LocalPostID.make(for: candidate.url)
        XCTAssertEqual(model.posts.map(\.id), [localID, "existing"])

        page = "after"
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.count, 1)
        XCTAssertEqual(
            LocalPostID.canonicalKey(for: model.posts[0].url),
            LocalPostID.canonicalKey(for: candidate.url)
        )

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.count, 1)
        XCTAssertEqual(
            LocalPostID.canonicalKey(for: model.posts[0].url),
            LocalPostID.canonicalKey(for: candidate.url)
        )
    }

    func testLoadMoreReplacesMatchingLocalPostInPlaceAndKeepsRenderedOrder() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(
                        """
                        {
                          "posts": [
                            {
                              "id": "backend-local",
                              "platform": "web",
                              "url": "https://example.com/local/?utm_source=feed",
                              "author_name": "Ada",
                              "author_handle": "@ada",
                              "summary": "Backend copy of the local story",
                              "tags": [],
                              "published_at": "2026-12-24T12:00:00Z",
                              "curated_at": "2026-12-26T03:00:00Z"
                            },
                            {
                              "id": "page-2-newer",
                              "platform": "web",
                              "url": "https://example.com/page-2-newer",
                              "author_name": "Ada",
                              "author_handle": "@ada",
                              "summary": "Newer than page 1",
                              "tags": [],
                              "published_at": "2026-12-26T12:00:00Z",
                              "curated_at": "2026-12-26T02:20:00Z"
                            }
                          ],
                          "next_cursor": null
                        }
                        """.utf8
                    )
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "kept", url: "https://example.com/kept", nextCursor: "page-2").utf8)
            )
        }

        let candidate = Self.candidate(
            title: "Local story",
            url: "https://example.com/local",
            publishedAt: Date(timeIntervalSince1970: 1_798_100_000)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Local summary.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        await model.requestRefresh()

        let localID = LocalPostID.make(for: candidate.url)
        XCTAssertEqual(model.posts.map(\.id), [localID, "kept"])

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.map(\.id), ["backend-local", "kept", "page-2-newer"])
        XCTAssertEqual(
            LocalPostID.canonicalKey(for: model.posts[0].url),
            LocalPostID.canonicalKey(for: candidate.url)
        )
        XCTAssertFalse(model.posts.contains(where: { $0.id == localID }))
    }

    func testPullToRefreshDuringOnDeviceRefreshDoesNotUnlockOrAllowSecondRun() async throws {
        var feedID = "existing"
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: feedID, url: "https://example.com/\(feedID)").utf8)
            )
        }

        let candidate = Self.candidate(title: "Held story", url: "https://example.com/held")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        await fetcher.setHoldUntilReleased(true)
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Held summary.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        feedID = "existing"
        await model.loadFeed(reset: true)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let count = await fetcher.fetchCount
            return count == 1 && model.isRefreshing
        }

        feedID = "fresh"
        await model.loadFeed(reset: true)
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertTrue(model.isRefreshing)
        XCTAssertEqual(model.refreshStatus, "Refreshing via Apple Intelligence…")

        await model.requestRefresh()
        let fetchCount = await fetcher.fetchCount
        XCTAssertEqual(fetchCount, 1)

        await fetcher.release()
        await refresh.value

        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.posts.first?.title, "Held story")
        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 1)
    }

    func testModeSwitchCancelsInFlightOnDeviceRefresh() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let candidate = Self.candidate(title: "Cancelled story", url: "https://example.com/cancelled")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        await fetcher.setHoldUntilReleased(true)
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Should cancel.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let count = await fetcher.fetchCount
            return count == 1 && model.isRefreshing
        }

        model.setDecisionModelMode(.external)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)

        await fetcher.release()
        await refresh.value

        XCTAssertTrue(model.posts.isEmpty)
        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 0)
        XCTAssertEqual(model.decisionModelMode, .external)
    }

    func testPartialSourceFailureAppendsStatusNote() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let candidate = Self.candidate(title: "Kept story", url: "https://example.com/kept")
        let failure = SourceFetchFailure(
            sourceID: UUID(),
            kind: .youtube,
            identifier: "@broken",
            error: .httpStatus(500)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [failure])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "A useful story.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .youtube, identifier: "@broken")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        XCTAssertEqual(
            model.refreshStatus,
            "Updated with 1 new post via Apple Intelligence. Could not fetch YouTube."
        )
        XCTAssertEqual(model.posts.map(\.title), ["Kept story"])
    }

    func testOnDeviceRefreshUsesSavedInstructionsNotDraft() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let candidate = Self.candidate(title: "Kept story", url: "https://example.com/kept")
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "A useful story.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        model.instructions = InstructionsDocument(instructions: "Saved curator rules.")
        model.instructionsDraft = "Unsaved draft rules."

        await model.requestRefresh()

        let instructions = await engine.lastInstructions
        XCTAssertEqual(instructions, "Saved curator rules.")
    }

    func testRefreshPollingKeepsAndDedupesOnDeviceLocalPosts() async throws {
        var pollPage = "initial"
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            if pollPage == "polled" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(
                        feedJSON(posts: [
                            (id: "fresh", url: "https://example.com/fresh", publishedAt: "2026-12-26T12:00:00Z"),
                            (id: "backend-dup", url: "https://example.com/local-dup/?utm_source=feed", publishedAt: "2026-12-25T18:00:00Z"),
                            (id: "existing", url: "https://example.com/existing", publishedAt: "2026-12-25T12:00:00Z"),
                        ]).utf8
                    )
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "existing", url: "https://example.com/existing").utf8)
            )
        }

        let uniqueLocal = Self.candidate(
            title: "Unique local story",
            url: "https://example.com/local-unique",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000)
        )
        let duplicateLocal = Self.candidate(
            title: "Duplicate local story",
            url: "https://example.com/local-dup",
            publishedAt: Date(timeIntervalSince1970: 1_798_199_000)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [uniqueLocal, duplicateLocal], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [
                CandidateDecision(candidate: uniqueLocal, keep: true, summary: "Unique local summary."),
                CandidateDecision(candidate: duplicateLocal, keep: true, summary: "Duplicate local summary."),
            ]
        )
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let curator = makeModel(fetcher: fetcher, engine: engine, settingsStore: store, secrets: secrets)
        try await signIn(curator)
        try curator.addSource(kind: .hackernews, identifier: "Top")
        curator.setDecisionModelMode(.appleIntelligence)
        await curator.loadFeed(reset: true)
        await curator.requestRefresh()

        let uniqueLocalID = LocalPostID.make(for: uniqueLocal.url)
        let duplicateLocalID = LocalPostID.make(for: duplicateLocal.url)
        XCTAssertEqual(Set(curator.posts.map(\.id)), Set([uniqueLocalID, duplicateLocalID, "existing"]))

        let clock = ControllableRefreshClock()
        let model = makeModel(
            fetcher: MockFeedSourceFetcher(result: FeedSourceFetchResult(candidates: [], errors: [])),
            engine: MockDecisionEngine(decisions: []),
            settingsStore: store,
            secrets: secrets,
            refreshClock: clock
        )
        try await signIn(model)
        model.setDecisionModelMode(.external)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.decisionModelMode, .external)
        XCTAssertEqual(Set(model.posts.map(\.id)), Set([uniqueLocalID, duplicateLocalID, "existing"]))

        let localPosts = model.posts.filter { $0.id.hasPrefix(LocalPostID.prefix) }
        XCTAssertEqual(Set(localPosts.map(\.id)), Set([uniqueLocalID, duplicateLocalID]))

        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(Set(model.posts.map(\.id)), Set([uniqueLocalID, duplicateLocalID, "existing"]))

        pollPage = "polled"
        await waitForPendingSleep(clock)
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertNil(model.nextCursor)
        XCTAssertTrue(model.posts.contains(where: { $0.id == uniqueLocalID }))
        XCTAssertFalse(model.posts.contains(where: { $0.id == duplicateLocalID }))
        XCTAssertTrue(model.posts.contains(where: { $0.id == "backend-dup" }))
        let backendDup = try XCTUnwrap(model.posts.first(where: { $0.id == "backend-dup" }))
        XCTAssertEqual(
            LocalPostID.canonicalKey(for: backendDup.url),
            LocalPostID.canonicalKey(for: duplicateLocal.url)
        )

        let polledPage = try JSONDecoder.sift.decode(
            FeedPage.self,
            from: Data(
                feedJSON(posts: [
                    (id: "fresh", url: "https://example.com/fresh", publishedAt: "2026-12-26T12:00:00Z"),
                    (id: "backend-dup", url: "https://example.com/local-dup/?utm_source=feed", publishedAt: "2026-12-25T18:00:00Z"),
                    (id: "existing", url: "https://example.com/existing", publishedAt: "2026-12-25T12:00:00Z"),
                ]).utf8
            )
        )
        let expected = LocalPostMerge.merge(backend: polledPage.posts, local: localPosts)
        XCTAssertEqual(model.posts.map(\.id), expected.map(\.id))
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
    }

    func testOnDeviceRefreshPlacesNewlyCuratedOlderPublishedPostAtTop() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(
                    feedJSON(
                        posts: [
                            (
                                id: "existing",
                                url: "https://example.com/existing",
                                publishedAt: "2026-12-28T12:00:00Z"
                            )
                        ]
                    ).utf8
                )
            )
        }

        let candidate = Self.candidate(
            title: "Older HN story",
            url: "https://example.com/older-hn",
            publishedAt: Date(timeIntervalSince1970: 1_798_100_000)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [candidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "Older but newly curated.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertGreaterThan(model.posts[0].publishedAt, candidate.publishedAt!)

        await model.requestRefresh()

        let localID = LocalPostID.make(for: candidate.url)
        XCTAssertEqual(model.posts.map(\.id), [localID, "existing"])
        XCTAssertEqual(model.posts.first?.id, localID)
        XCTAssertLessThan(model.posts[0].publishedAt, model.posts[1].publishedAt)
        XCTAssertGreaterThan(model.posts[0].curatedAt, model.posts[1].curatedAt)
        XCTAssertEqual(model.refreshStatus, "Updated with 1 new post via Apple Intelligence")
    }

    func testOnDeviceRefreshStatusCountsOnlyPostsVisibleForActiveFeedFilter() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "existing", url: "https://example.com/existing").utf8)
            )
        }

        let hnCandidate = CandidatePost(
            platform: .hackernews,
            title: "HN story",
            url: URL(string: "https://example.com/hn-new")!,
            author: "ada",
            publishedAt: Date(timeIntervalSince1970: 1_798_100_000)
        )
        let ytCandidate = CandidatePost(
            platform: .youtube,
            title: "YouTube story",
            url: URL(string: "https://example.com/yt-new")!,
            author: "ada",
            publishedAt: Date(timeIntervalSince1970: 1_798_100_100)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [hnCandidate, ytCandidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [
                CandidateDecision(candidate: hnCandidate, keep: true, summary: "HN summary."),
                CandidateDecision(candidate: ytCandidate, keep: true, summary: "YouTube summary."),
            ]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .youtube, identifier: "@ada")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        model.setFeedFilter(.platform(.youtube))

        await model.requestRefresh()

        let hnID = LocalPostID.make(for: hnCandidate.url)
        let ytID = LocalPostID.make(for: ytCandidate.url)
        XCTAssertTrue(model.posts.contains(where: { $0.id == hnID }))
        XCTAssertTrue(model.posts.contains(where: { $0.id == ytID }))
        XCTAssertEqual(model.visiblePosts.map(\.id), [ytID])
        XCTAssertEqual(model.refreshStatus, "Updated with 1 new post via Apple Intelligence")
        XCTAssertFalse(model.visiblePosts.contains(where: { $0.id == hnID }))
    }

    func testOnDeviceRefreshSkipsPendingCandidatesAndReconcilesPendingAgainstPosts() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "existing", url: "https://example.com/existing").utf8)
            )
        }

        let pendingCandidate = Self.candidate(
            title: "Already pending",
            url: "https://example.com/already-pending"
        )
        let pendingPost = pendingCandidate.curatedPost(
            summary: "Buffered earlier.",
            curatedAt: Date(timeIntervalSince1970: 1_798_300_000)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [pendingCandidate], errors: [])
        )
        let engine = MockDecisionEngine(
            decisions: [CandidateDecision(candidate: pendingCandidate, keep: true, summary: "Should not recurate.")]
        )
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)
        model.pendingPosts = [pendingPost]

        await model.requestRefresh()

        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 0)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.pendingPosts.map(\.id), [pendingPost.id])
        XCTAssertEqual(model.refreshStatus, "No new matching posts found.")

        model.posts = [pendingPost] + model.posts
        model.pendingPosts = [pendingPost]
        await model.requestRefresh()

        XCTAssertEqual(model.pendingPosts.map(\.id), [])
        XCTAssertTrue(model.posts.contains(where: { $0.id == pendingPost.id }))
        XCTAssertEqual(model.refreshStatus, "No new matching posts found.")
    }

    func testExternalModeStillPostsBackendRefresh() async throws {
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
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let fetcher = MockFeedSourceFetcher(result: FeedSourceFetchResult(candidates: [], errors: []))
        let engine = MockDecisionEngine(decisions: [])
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        XCTAssertEqual(model.decisionModelMode, .external)

        await model.requestRefresh()

        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        let fetchCount = await fetcher.fetchCount
        let decideCount = await engine.decideCount
        XCTAssertEqual(fetchCount, 0)
        XCTAssertEqual(decideCount, 0)
        XCTAssertTrue(model.isRefreshing)
        XCTAssertEqual(model.refreshStatus, "Refreshing…")
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        _ condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            await Task.yield()
        }
        let matched = await condition()
        XCTAssertTrue(matched)
    }

    private static func candidate(
        title: String,
        url: String,
        publishedAt: Date = Date(timeIntervalSince1970: 1_798_200_000)
    ) -> CandidatePost {
        CandidatePost(
            platform: .hackernews,
            title: title,
            url: URL(string: url)!,
            author: "ada",
            body: "Excerpt",
            publishedAt: publishedAt
        )
    }
}

actor MockFeedSourceFetcher: FeedSourceFetching {
    private var storedResult: FeedSourceFetchResult
    private(set) var fetchCount = 0
    private var holdUntilReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(result: FeedSourceFetchResult) {
        self.storedResult = result
    }

    func setResult(_ result: FeedSourceFetchResult) {
        storedResult = result
    }

    func setHoldUntilReleased(_ hold: Bool) {
        holdUntilReleased = hold
    }

    func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        fetchCount += 1
        if holdUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if !holdUntilReleased || Task.isCancelled {
                        continuation.resume()
                        return
                    }
                    self.continuation = continuation
                }
            } onCancel: {
                Task { await self.release() }
            }
        }
        try Task.checkCancellation()
        _ = sources
        _ = limit
        return storedResult
    }

    func release() {
        holdUntilReleased = false
        continuation?.resume()
        continuation = nil
    }
}

actor MockDecisionEngine: PostDecisionEngine {
    private var storedDecisions: [CandidateDecision]
    private(set) var decideCount = 0
    private(set) var lastInstructions: String?
    private(set) var lastCandidates: [CandidatePost] = []
    private var storedError: Error?

    init(decisions: [CandidateDecision]) {
        self.storedDecisions = decisions
    }

    func setDecisions(_ decisions: [CandidateDecision]) {
        storedDecisions = decisions
    }

    func setError(_ error: Error?) {
        storedError = error
    }

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        decideCount += 1
        lastInstructions = instructions
        lastCandidates = candidates
        if let storedError {
            throw storedError
        }
        let keys = Set(candidates.map { LocalPostID.canonicalKey(for: $0.url) })
        return storedDecisions.filter { keys.contains(LocalPostID.canonicalKey(for: $0.candidate.url)) }
    }
}
