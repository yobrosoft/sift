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
final class DismissalCanonicalURLTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testDismissedLocalPostStaysHiddenAfterBackendHandoverOnLoadAndPagination() async throws {
        var page = "reset"
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if page == "reset" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")],
                        nextCursor: "page-2"
                    ).utf8)
                )
            }
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "backend-handover", url: "HTTPS://Example.COM/story/?utm_source=feed")]
                    ).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(
                    posts: [(id: "kept", url: "https://example.com/kept")],
                    nextCursor: "page-2"
                ).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        let local = Self.makePost(
            id: LocalPostID.make(for: URL(string: "https://example.com/story")!),
            url: "https://example.com/story/"
        )
        model.localPosts = [local]
        await model.loadFeed(reset: true)
        XCTAssertTrue(model.posts.contains(where: { $0.id == local.id }))

        model.dismissPost(local)
        XCTAssertFalse(model.posts.contains(where: { $0.id == local.id }))
        XCTAssertTrue(model.localPosts.isEmpty)
        XCTAssertTrue(model.isPostDismissed(local))

        page = "after"
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertFalse(model.posts.contains(where: { $0.id == "backend-handover" }))
        XCTAssertTrue(model.isPostDismissed(Self.makePost(
            id: "backend-handover",
            url: "https://example.com/story?utm_campaign=x"
        )))

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertFalse(model.visiblePosts.contains(where: {
            CanonicalURL.key(for: $0.url) == CanonicalURL.key(for: local.url)
        }))
    }

    func testDismissedLocalPostStaysHiddenWhenRefreshPollReceivesBackendCopy() async throws {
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
                    body: Data(Self.feedJSON(posts: [
                        (id: "fresh", url: "https://example.com/fresh"),
                        (id: "backend-handover", url: "https://example.com/story/?utm_source=hn"),
                        (id: "kept", url: "https://example.com/kept"),
                    ]).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(posts: [
                    (id: "kept", url: "https://example.com/kept"),
                ]).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model)
        let local = Self.makePost(
            id: LocalPostID.make(for: URL(string: "https://example.com/story")!),
            url: "https://example.com/story"
        )
        model.localPosts = [local]
        await model.loadFeed(reset: true)
        model.dismissPost(local)

        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        pollPage = "polled"
        await waitForPendingSleep(clock)
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.posts.contains(where: { $0.id == local.id }))
        XCTAssertFalse(model.posts.contains(where: { $0.id == "backend-handover" }))
        XCTAssertTrue(model.posts.contains(where: { $0.id == "fresh" }))
        XCTAssertTrue(model.posts.contains(where: { $0.id == "kept" }))
    }

    func testBackgroundBackendCheckDoesNotStageDismissedCanonicalURL() async throws {
        var feedPosts: [(id: String, url: String)] = [
            (id: "kept", url: "https://example.com/kept"),
        ]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(posts: feedPosts).utf8)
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
        let local = Self.makePost(
            id: LocalPostID.make(for: URL(string: "https://example.com/story")!),
            url: "https://example.com/story"
        )
        model.localPosts = [local]
        await model.loadFeed(reset: true)
        model.dismissPost(local)

        feedPosts = [
            (id: "backend-handover", url: "https://example.com/story/?utm_source=feed"),
            (id: "fresh", url: "https://example.com/fresh"),
            (id: "kept", url: "https://example.com/kept"),
        ]
        await model.checkForNewPostsInBackground()

        XCTAssertEqual(model.pendingPosts.map(\.id), ["fresh"])
        XCTAssertEqual(model.pendingPostsForActiveFilter.count, 1)
        XCTAssertFalse(model.pendingPosts.contains(where: { $0.id == "backend-handover" }))
        XCTAssertEqual(model.posts.map(\.id), ["kept"])
    }

    func testBackgroundOnDeviceAndLeadBufferingSkipDismissedCanonicalURLs() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(posts: [
                        (id: "kept", url: "https://example.com/kept"),
                    ]).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"Keep matching stories.","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let dismissedCandidate = CandidatePost(
            platform: .hackernews,
            title: "Dismissed story",
            url: URL(string: "https://example.com/story/?utm_source=hn")!,
            author: "ada",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000)
        )
        let freshCandidate = CandidatePost(
            platform: .hackernews,
            title: "Fresh story",
            url: URL(string: "https://example.com/fresh")!,
            author: "ada",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
        let fetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [dismissedCandidate, freshCandidate], errors: [])
        )
        let engine = MockDecisionEngine(decisions: [
            CandidateDecision(candidate: dismissedCandidate, keep: true, summary: "Dismissed."),
            CandidateDecision(candidate: freshCandidate, keep: true, summary: "Fresh."),
        ])
        let leadCandidate = CandidatePost(
            platform: .web,
            title: "Lead copy",
            url: URL(string: "HTTPS://Example.COM/story/")!,
            author: "ada",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_200)
        )
        let leadFetcher = MockExpansionLeadFetcher(candidates: [leadCandidate])
        let leadEngine = MockDecisionEngine(decisions: [
            CandidateDecision(candidate: leadCandidate, keep: true, summary: "Lead copy."),
        ])

        let model = makeModel(
            fetcher: fetcher,
            engine: engine,
            leadFetcher: leadFetcher,
            leadRelevanceFilter: leadEngine
        )
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        await model.loadFeed(reset: true)

        let backend = Self.makePost(id: "kept", url: "https://example.com/kept")
        let dismissed = Self.makePost(id: "backend-story", url: "https://example.com/story")
        model.posts = [dismissed, backend]
        model.dismissPost(dismissed)

        model.leadLedger.upsert(
            ExpansionLead(
                id: "github:yobrosoft/sift",
                kind: .githubRepo,
                value: "yobrosoft/sift",
                provenancePostID: "kept",
                provenanceLabel: "From a GitHub link you opened",
                weight: 1.0,
                lastEngagedAt: Date()
            )
        )

        await model.checkForNewPostsInBackground()

        XCTAssertFalse(model.pendingPosts.contains(where: {
            CanonicalURL.key(for: $0.url) == CanonicalURL.key(for: dismissed.url)
        }))
        XCTAssertTrue(model.pendingPosts.contains(where: { $0.title == "Fresh story" }))
        XCTAssertEqual(model.pendingPostsForActiveFilter.count, model.pendingPosts.count)
        XCTAssertFalse(model.posts.contains(where: { $0.id == "backend-story" }))
    }

    func testAllDismissedResetPageWithCursorDoesNotPausePaging() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")]
                    ).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(
                    posts: [
                        (id: "dismissed-a", url: "https://example.com/dismissed-a"),
                        (id: "dismissed-b", url: "https://example.com/dismissed-b"),
                    ],
                    nextCursor: "page-2"
                ).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(Set(model.posts.map(\.id)), Set(["dismissed-a", "dismissed-b"]))
        let dismissedPage = model.posts
        for post in dismissedPage {
            model.dismissPost(post)
        }
        XCTAssertTrue(model.posts.isEmpty)

        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertFalse(model.posts.contains(where: { $0.id == "dismissed-a" || $0.id == "dismissed-b" }))
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.feedPagingPaused)
        XCTAssertFalse(model.shouldShowEmptyFeedAutoAdvance)
    }

    func testEmptyFeedAutoAdvanceMountConditionStaysTrueWhileLoadingMore() async throws {
        let hold = DispatchSemaphore(value: 0)
        let page2Started = expectation(description: "dismissed reset auto-advance started")
        MockURLProtocol.onRequestStarted = { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                page2Started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")]
                    ).utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(
                    posts: [(id: "dismissed-a", url: "https://example.com/dismissed-a")],
                    nextCursor: "page-2"
                ).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.dismissPost(try XCTUnwrap(model.posts.first))
        XCTAssertTrue(model.posts.isEmpty)

        let reload = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [page2Started], timeout: 2)
        await waitUntil { model.isLoadingMore }

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.isLoadingMore)
        XCTAssertTrue(model.shouldShowEmptyFeedAutoAdvance)
        XCTAssertTrue(model.hasMorePages)
        XCTAssertFalse(model.feedPagingPaused)

        hold.signal()
        await reload.value

        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertFalse(model.shouldShowEmptyFeedAutoAdvance)
    }

    func testTwoConsecutiveAllDismissedResetPagesAdvanceToVisiblePosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "dismissed-b", url: "https://example.com/dismissed-b")],
                        nextCursor: "page-3"
                    ).utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")]
                    ).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "dismissed-a", url: "https://example.com/dismissed-a")],
                        nextCursor: "page-2"
                    ).utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        let firstPage = model.posts
        for post in firstPage {
            model.dismissPost(post)
        }
        model.dismissPost(Self.makePost(id: "dismissed-b", url: "https://example.com/dismissed-b"))

        await model.loadFeed(reset: true)

        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.feedPagingPaused)
        XCTAssertFalse(model.isLoadingMore)
    }

    func testTwoConsecutiveAllDismissedPaginationPagesAdvanceToVisiblePosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "dismissed-b", url: "https://example.com/dismissed-b")],
                        nextCursor: "page-3"
                    ).utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "dismissed-c", url: "https://example.com/dismissed-c")],
                        nextCursor: "page-4"
                    ).utf8)
                )
            case "page-4":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "later", url: "https://example.com/later")]
                    ).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")],
                        nextCursor: "page-2"
                    ).utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)
        model.dismissPost(try XCTUnwrap(model.posts.first))
        model.dismissPost(Self.makePost(id: "dismissed-b", url: "https://example.com/dismissed-b"))
        model.dismissPost(Self.makePost(id: "dismissed-c", url: "https://example.com/dismissed-c"))
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.nextCursor, "page-2")

        await model.loadMoreIfFeedHasCursor()

        XCTAssertEqual(model.posts.map(\.id), ["later"])
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.feedPagingPaused)
        XCTAssertFalse(model.isLoadingMore)
    }

    func testAllDismissedPagesStopAtAdvanceCap() async throws {
        var requests = 0
        MockURLProtocol.setHandler { request in
            requests += 1
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value ?? "start"
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(
                    posts: [(id: "dismissed-\(requests)", url: "https://example.com/dismissed-\(requests)")],
                    nextCursor: "\(cursor)-next"
                ).utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        for index in 1...30 {
            model.dismissPost(Self.makePost(
                id: "dismissed-\(index)",
                url: "https://example.com/dismissed-\(index)"
            ))
        }

        await model.loadFeed(reset: true)

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.hasMorePages)
        XCTAssertTrue(model.feedPagingPaused)
        XCTAssertFalse(model.shouldShowEmptyFeedAutoAdvance)
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertEqual(requests, FeedPagination.maxEmptyPageAdvances + 1)
    }

    func testAllDismissedPaginationPageWithAdvancingCursorDoesNotPausePaging() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            switch cursor {
            case "page-2":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [
                            (id: "backend-dismissed", url: "https://example.com/story/?utm_source=feed"),
                        ],
                        nextCursor: "page-3"
                    ).utf8)
                )
            case "page-3":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "later", url: "https://example.com/later")]
                    ).utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(
                        posts: [(id: "kept", url: "https://example.com/kept")],
                        nextCursor: "page-2"
                    ).utf8)
                )
            }
        }

        let model = makeModel()
        try await signIn(model)
        let local = Self.makePost(
            id: LocalPostID.make(for: URL(string: "https://example.com/story")!),
            url: "https://example.com/story"
        )
        model.localPosts = [local]
        await model.loadFeed(reset: true)
        model.dismissPost(local)
        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertEqual(model.nextCursor, "page-2")

        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertEqual(model.nextCursor, "page-3")
        XCTAssertTrue(model.hasMorePages)
        XCTAssertFalse(model.feedPagingPaused)
        XCTAssertTrue(model.shouldAutoAdvanceFeed)

        await model.loadMoreIfFeedHasCursor()

        XCTAssertEqual(model.posts.map(\.id), ["kept", "later"])
        XCTAssertFalse(model.posts.contains(where: { $0.id == "backend-dismissed" }))
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.feedPagingPaused)
    }

    func testDismissingNonCanonicalizableURLStillSuppressesByPostID() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(posts: [
                        (id: "file-post", url: "file:///tmp/sift-post"),
                        (id: "kept", url: "https://example.com/kept"),
                    ]).utf8)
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
        let filePost = try XCTUnwrap(model.posts.first(where: { $0.id == "file-post" }))
        XCTAssertNil(CanonicalURL.key(for: filePost.url))

        model.dismissPost(filePost)
        XCTAssertTrue(model.dismissedPostIDs.contains("file-post"))
        XCTAssertTrue(model.dismissedCanonicalURLs.isEmpty)
        XCTAssertTrue(model.isPostDismissed(filePost))

        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertFalse(model.visiblePosts.contains(where: { $0.id == "file-post" }))

        await model.checkForNewPostsInBackground()
        XCTAssertFalse(model.pendingPosts.contains(where: { $0.id == "file-post" }))
    }

    func testDismissedCanonicalURLsPersistCapDecodeLegacyAndIsolateByUser() async throws {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let secrets = InMemorySecretStore()
        let model = makeModel(settingsStore: store, secrets: secrets)
        try await signIn(model, userID: "joel")

        let first = Self.makePost(id: "p-first", url: "https://example.com/first/?utm_source=x")
        model.posts = [first]
        model.dismissPost(first)
        XCTAssertEqual(
            store.engagementSnapshot(forUserID: "joel").dismissedCanonicalURLs,
            [CanonicalURL.key(for: first.url)!]
        )

        let relaunched = makeModel(settingsStore: store, secrets: secrets)
        try await signIn(relaunched, userID: "joel")
        XCTAssertTrue(relaunched.dismissedCanonicalURLs.contains(CanonicalURL.key(for: first.url)!))
        XCTAssertTrue(relaunched.isPostDismissed(Self.makePost(
            id: "other-id",
            url: "https://example.com/first"
        )))

        for index in 0..<EngagementLimits.maxDismissedCanonicalURLs {
            let post = Self.makePost(
                id: "cap-\(index)",
                url: "https://example.com/cap-\(index)"
            )
            relaunched.dismissPost(post)
        }
        XCTAssertEqual(relaunched.dismissedCanonicalURLs.count, EngagementLimits.maxDismissedCanonicalURLs)
        XCTAssertEqual(relaunched.dismissedCanonicalURLOrder.count, EngagementLimits.maxDismissedCanonicalURLs)
        XCTAssertFalse(relaunched.dismissedCanonicalURLs.contains(CanonicalURL.key(for: first.url)!))
        XCTAssertEqual(
            store.engagementSnapshot(forUserID: "joel").dismissedCanonicalURLs.count,
            EngagementLimits.maxDismissedCanonicalURLs
        )

        let other = makeModel(settingsStore: store, secrets: InMemorySecretStore())
        try await signIn(other, userID: "other")
        XCTAssertTrue(other.dismissedCanonicalURLs.isEmpty)
        XCTAssertFalse(other.isPostDismissed(first))

        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }
        await relaunched.signOut()
        XCTAssertTrue(relaunched.dismissedCanonicalURLs.isEmpty)
        XCTAssertTrue(relaunched.dismissedCanonicalURLOrder.isEmpty)
        XCTAssertTrue(relaunched.dismissedPostIDs.isEmpty)

        let legacy = Data(#"{"events":[],"leads":[],"dismissedPostIDs":["legacy-1"]}"#.utf8)
        let decoded = try JSONDecoder.sift.decode(EngagementSnapshot.self, from: legacy)
        XCTAssertEqual(decoded.dismissedPostIDs, ["legacy-1"])
        XCTAssertEqual(decoded.dismissedCanonicalURLs, [])

        persistence.setEngagementData(legacy, forUserID: "legacy-user")
        XCTAssertEqual(store.engagementSnapshot(forUserID: "legacy-user").dismissedPostIDs, ["legacy-1"])
        XCTAssertEqual(store.engagementSnapshot(forUserID: "legacy-user").dismissedCanonicalURLs, [])
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").dismissedCanonicalURLs.count, EngagementLimits.maxDismissedCanonicalURLs)
    }

    func testLegacyHandleStatusDismissalsRecanonicalizeOnLoad() async throws {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let legacy = Data(#"{"events":[],"leads":[],"dismissedPostIDs":[],"dismissedCanonicalURLs":["https://x.com/jack/status/20","https://twitter.com/jack/status/20/","not-a-url"]}"#.utf8)
        persistence.setEngagementData(legacy, forUserID: "joel")

        XCTAssertEqual(
            store.engagementSnapshot(forUserID: "joel").dismissedCanonicalURLs,
            ["https://x.com/i/status/20", "not-a-url"]
        )

        let secrets = InMemorySecretStore()
        let model = makeModel(settingsStore: store, secrets: secrets)
        try await signIn(model, userID: "joel")
        XCTAssertTrue(model.dismissedCanonicalURLs.contains("https://x.com/i/status/20"))
        XCTAssertTrue(model.isPostDismissed(Self.makePost(
            id: "upgraded-handle",
            url: "https://x.com/jack/status/20"
        )))
        XCTAssertTrue(model.isPostDismissed(Self.makePost(
            id: "upgraded-fallback",
            url: "https://x.com/i/status/20"
        )))
    }

    private func makeModel(
        settingsStore: SettingsStore? = nil,
        secrets: InMemorySecretStore? = nil,
        refreshClock: any RefreshClock = SystemRefreshClock(),
        fetcher: MockFeedSourceFetcher? = nil,
        engine: MockDecisionEngine? = nil,
        leadFetcher: MockExpansionLeadFetcher? = nil,
        leadRelevanceFilter: MockDecisionEngine? = nil
    ) -> AppModel {
        let secrets = secrets ?? InMemorySecretStore()
        return AppModel(
            settingsStore: settingsStore ?? SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: refreshClock,
            feedSourceFetcher: fetcher,
            decisionEngine: engine ?? MockDecisionEngine(decisions: []),
            leadFetcher: leadFetcher ?? MockExpansionLeadFetcher(candidates: []),
            leadRelevanceFilter: leadRelevanceFilter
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

    private static func makePost(id: String, url: String) -> Post {
        Post(
            id: id,
            platform: .web,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
    }

    private static func feedJSON(
        posts: [(id: String, url: String)],
        nextCursor: String? = nil
    ) -> String {
        let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
        let encoded = posts.map { post in
            """
            {
              "id": "\(post.id)",
              "platform": "web",
              "url": "\(post.url)",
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
            \(encoded)
          ],
          "next_cursor": \(cursor)
        }
        """
    }
}

actor MockExpansionLeadFetcher: ExpansionLeadFetching {
    private let candidates: [CandidatePost]

    init(candidates: [CandidatePost]) {
        self.candidates = candidates
    }

    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        _ = lead
        _ = limit
        return candidates
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        return ""
    }
}
