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
final class VisiblePostsCacheTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testVisiblePostsStayInSyncAcrossLoadAndPaginationAppends() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(ids: ["page-2-a", "page-2-b"]).utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(ids: ["page-1-a", "page-1-b"], nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model)
        await model.loadFeed(reset: true)

        XCTAssertEqual(model.visiblePosts.map(\.id), ["page-1-a", "page-1-b"])
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 2)

        await model.loadFeed(reset: false)

        XCTAssertEqual(model.posts.map(\.id), ["page-1-a", "page-1-b", "page-2-a", "page-2-b"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["page-1-a", "page-1-b", "page-2-a", "page-2-b"])
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 4)
        XCTAssertEqual(model.visiblePosts.last?.id, model.posts.last?.id)
    }

    func testVisiblePostsStayInSyncWhenSwitchingFeedFilter() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.mixedPlatformFeedJSON().utf8)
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

        XCTAssertEqual(model.visiblePosts.map(\.id), ["hn-1", "jack-1", "web-1"])

        model.setFeedFilter(.platform(.jack))
        XCTAssertEqual(model.visiblePosts.map(\.id), ["jack-1"])
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))

        model.setFeedFilter(.platform(.hackernews))
        XCTAssertEqual(model.visiblePosts.map(\.id), ["hn-1"])
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))

        model.setFeedFilter(.all)
        XCTAssertEqual(model.visiblePosts.map(\.id), ["hn-1", "jack-1", "web-1"])
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
    }

    func testVisiblePostsHideCanonicalURLAliasAfterDismissal() {
        let model = makeModel()
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"
        let original = Self.makePost(id: "story-local", url: "https://example.com/story/")
        let alias = Self.makePost(id: "story-backend", url: "HTTPS://Example.COM/story/?utm_source=feed")
        let kept = Self.makePost(id: "kept", url: "https://example.com/kept")
        model.posts = [original, alias, kept]

        XCTAssertEqual(model.visiblePosts.map(\.id), ["story-local", "story-backend", "kept"])

        model.dismissPost(original)

        XCTAssertEqual(model.posts.map(\.id), ["kept"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["kept"])
        XCTAssertTrue(model.isPostDismissed(alias))
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 1)
    }

    func testVisiblePostsDropLeadSiblingsAfterLeadDismissal() {
        let model = makeModel()
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"
        let leadID = "github:yobrosoft/sift"
        let tapped = Self.makePost(id: "lead-1", url: "https://example.com/a", leadID: leadID)
        let siblingVisible = Self.makePost(id: "lead-2", url: "https://example.com/b", leadID: leadID)
        let siblingPending = Self.makePost(id: "lead-3", url: "https://example.com/c", leadID: leadID)
        let unrelated = Self.makePost(id: "other-1", url: "https://example.com/e", leadID: "rss:https://blog.example.com/feed.xml")
        model.posts = [tapped, siblingVisible, unrelated]
        model.pendingPosts = [siblingPending]

        XCTAssertEqual(model.visiblePosts.map(\.id), ["lead-1", "lead-2", "other-1"])

        model.dismissLead(for: tapped)

        XCTAssertEqual(model.posts.map(\.id), ["other-1"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["other-1"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 1)
    }

    func testVisiblePostsStayInSyncWhenPendingPostsAreRevealed() {
        let model = makeModel()
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"
        let existing = Self.makePost(id: "existing", url: "https://example.com/existing")
        var pending = Self.makePost(id: "fresh", url: "https://example.com/fresh")
        pending.curatedAt = Date(timeIntervalSince1970: 1_798_300_000)
        model.posts = [existing]
        model.pendingPosts = [pending]
        model.setFeedFilter(.all)

        XCTAssertEqual(model.visiblePosts.map(\.id), ["existing"])
        XCTAssertEqual(model.pendingPostsForActiveFilter.map(\.id), ["fresh"])

        model.applyPendingPosts()

        XCTAssertEqual(model.posts.map(\.id), ["fresh", "existing"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["fresh", "existing"])
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.visiblePosts.map(\.id), expectedVisibleIDs(model))
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 2)
    }

    func testResetAndSignOutClearVisiblePostsAndCanonicalKeyCache() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(ids: ["kept", "later"]).utf8)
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
        model.setFeedFilter(.platform(.web))
        XCTAssertEqual(model.visiblePosts.map(\.id), ["kept", "later"])
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 2)

        model.resetLoadedContent()
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.visiblePosts.isEmpty)
        XCTAssertEqual(model.feedFilter, .all)
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 0)
        XCTAssertTrue(model.dismissalCanonicalKeyCache.isEmpty)

        try await signIn(model)
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.visiblePosts.map(\.id), ["kept", "later"])
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 2)

        await model.signOut()
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.visiblePosts.isEmpty)
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 0)
        XCTAssertTrue(model.dismissalCanonicalKeyCache.isEmpty)
        XCTAssertFalse(model.isSignedIn)
    }

    func testDirectPostAssignmentUpdatesCachedVisiblePosts() {
        let model = makeModel()
        let first = Self.makePost(id: "one", url: "https://example.com/one", platform: .web)
        let second = Self.makePost(id: "two", url: "https://example.com/two", platform: .jack)
        model.posts = [first, second]

        XCTAssertEqual(model.visiblePosts.map(\.id), ["one", "two"])
        model.setFeedFilter(.platform(.jack))
        XCTAssertEqual(model.visiblePosts.map(\.id), ["two"])

        model.posts = [first]
        XCTAssertTrue(model.visiblePosts.isEmpty)
        XCTAssertEqual(model.cachedDismissalCanonicalKeyCountForTesting, 1)
    }

    private func expectedVisibleIDs(_ model: AppModel) -> [String] {
        FeedInterleaver.interleave(
            FeedFiltering.posts(model.posts, matching: model.feedFilter)
                .filter { !model.isPostDismissed($0) },
            youtubeHandleChannelIDs: model.youtubeAliasMap()
        )
        .map(\.id)
    }

    private static func makePost(
        id: String,
        url: String,
        platform: Platform = .web,
        leadID: String? = nil
    ) -> Post {
        Post(
            id: id,
            platform: platform,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100),
            leadID: leadID
        )
    }

    private static func mixedPlatformFeedJSON() -> String {
        """
        {
          "posts": [
            {
              "id": "hn-1",
              "platform": "hackernews",
              "url": "https://example.com/hn-1",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            },
            {
              "id": "jack-1",
              "platform": "jack",
              "url": "https://example.com/jack-1",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            },
            {
              "id": "web-1",
              "platform": "web",
              "url": "https://example.com/web-1",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": null
        }
        """
    }
}
