import Foundation
import XCTest
@testable import SiftCore

final class FeedFilterTests: XCTestCase {
    func testAllFilterKeepsMergedChronologicalPosts() {
        let posts = samplePosts()
        let filtered = FeedFiltering.posts(posts, matching: .all)
        XCTAssertEqual(filtered.map(\.id), posts.map(\.id))
    }

    func testJackFilterKeepsOnlyJackPosts() {
        let filtered = FeedFiltering.posts(samplePosts(), matching: .platform(.jack))
        XCTAssertEqual(filtered.map(\.id), ["jack-1", "jack-2"])
        XCTAssertTrue(filtered.allSatisfy { $0.platform == .jack })
    }

    func testPerSourceFilterKeepsMatchingPlatform() {
        let posts = samplePosts()
        XCTAssertEqual(
            FeedFiltering.posts(posts, matching: .platform(.hackernews)).map(\.id),
            ["hn-1"]
        )
        XCTAssertEqual(
            FeedFiltering.posts(posts, matching: .platform(.youtube)).map(\.id),
            ["yt-1"]
        )
        XCTAssertEqual(
            FeedFiltering.posts(posts, matching: .platform(.x)).map(\.id),
            ["x-1"]
        )
        XCTAssertTrue(FeedFiltering.posts(posts, matching: .platform(.rss)).isEmpty)
    }

    func testFilterChipsAlwaysIncludeAllJackAndStandardSources() {
        let filters = FeedFiltering.filters(for: samplePosts())
        XCTAssertEqual(filters.first, .all)
        XCTAssertEqual(filters.dropFirst().first, .platform(.jack))
        XCTAssertTrue(filters.contains(.platform(.x)))
        XCTAssertTrue(filters.contains(.platform(.hackernews)))
        XCTAssertTrue(filters.contains(.platform(.youtube)))
        XCTAssertEqual(FeedFilter.all.title, "All")
        XCTAssertEqual(FeedFilter.platform(.jack).title, "Jack")
        XCTAssertEqual(FeedFilter.platform(.hackernews).title, "Hacker News")
    }

    func testFilterChipsIncludeOtherPlatformsPresentInTheFeed() {
        let filters = FeedFiltering.filters(for: samplePosts())
        XCTAssertTrue(filters.contains(.platform(.web)))
        XCTAssertFalse(filters.contains(.platform(.tiktok)))
    }

    func testHasMoreRequiresNonEmptyCursor() {
        XCTAssertFalse(FeedPagination.hasMore(nextCursor: nil))
        XCTAssertFalse(FeedPagination.hasMore(nextCursor: ""))
        XCTAssertFalse(FeedPagination.hasMore(nextCursor: "   "))
        XCTAssertTrue(FeedPagination.hasMore(nextCursor: "scan-cap"))
        XCTAssertEqual(FeedPagination.normalizedCursor("  abc  "), "abc")
        XCTAssertNil(FeedPagination.normalizedCursor(""))
    }

    private func samplePosts() -> [Post] {
        let published = Date(timeIntervalSince1970: 1_798_200_000)
        let curated = Date(timeIntervalSince1970: 1_798_286_400)
        return [
            makePost(id: "jack-1", platform: .jack, publishedAt: published, curatedAt: curated),
            makePost(id: "hn-1", platform: .hackernews, publishedAt: published, curatedAt: curated),
            makePost(id: "yt-1", platform: .youtube, publishedAt: published, curatedAt: curated),
            makePost(id: "x-1", platform: .x, publishedAt: published, curatedAt: curated),
            makePost(id: "web-1", platform: .web, publishedAt: published, curatedAt: curated),
            makePost(id: "jack-2", platform: .jack, publishedAt: published, curatedAt: curated),
        ]
    }

    private func makePost(
        id: String,
        platform: Platform,
        publishedAt: Date,
        curatedAt: Date
    ) -> Post {
        Post(
            id: id,
            platform: platform,
            url: URL(string: "https://example.com/\(id)")!,
            authorName: platform.displayName,
            authorHandle: platform.rawValue,
            title: "\(platform.displayName) story",
            summary: "Summary for \(id)",
            publishedAt: publishedAt,
            curatedAt: curatedAt
        )
    }
}
