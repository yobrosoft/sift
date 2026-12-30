import Foundation
import XCTest
@testable import SiftCore

final class PendingFeedQueueTests: XCTestCase {
    func testEnqueueDedupesAgainstVisiblePostsByIDAndCanonicalURL() {
        let visible = [
            Self.post(id: "visible-id", url: "https://example.com/visible", curatedAt: Self.t(10)),
            Self.post(id: "visible-url", url: "https://example.com/story?utm_source=feed", curatedAt: Self.t(9)),
        ]
        let incoming = [
            Self.post(id: "visible-id", url: "https://example.com/other", curatedAt: Self.t(40)),
            Self.post(id: "new-url-dup", url: "https://example.com/story", curatedAt: Self.t(30)),
            Self.post(id: "fresh", url: "https://example.com/fresh", curatedAt: Self.t(20)),
        ]

        let pending = PendingFeedQueue.enqueue(
            incoming: incoming,
            visible: visible,
            existingPending: []
        )

        XCTAssertEqual(pending.map(\.id), ["fresh"])
    }

    func testEnqueueDedupesAgainstExistingPendingPosts() {
        let existingPending = [
            Self.post(id: "pending-id", url: "https://example.com/pending", curatedAt: Self.t(15)),
            Self.post(id: "pending-url", url: "https://youtu.be/dQw4w9WgXcQ", curatedAt: Self.t(14)),
        ]
        let incoming = [
            Self.post(id: "pending-id", url: "https://example.com/elsewhere", curatedAt: Self.t(50)),
            Self.post(
                id: "youtube-dup",
                url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                curatedAt: Self.t(40)
            ),
            Self.post(id: "newer", url: "https://example.com/newer", curatedAt: Self.t(30)),
        ]

        let pending = PendingFeedQueue.enqueue(
            incoming: incoming,
            visible: [],
            existingPending: existingPending
        )

        XCTAssertEqual(pending.map(\.id), ["newer", "pending-id", "pending-url"])
    }

    func testEnqueueKeepsNewestFirstOrdering() {
        let incoming = [
            Self.post(id: "older", url: "https://example.com/older", curatedAt: Self.t(10)),
            Self.post(id: "newer", url: "https://example.com/newer", curatedAt: Self.t(30)),
            Self.post(id: "middle", url: "https://example.com/middle", curatedAt: Self.t(20)),
        ]

        let pending = PendingFeedQueue.enqueue(
            incoming: incoming,
            visible: [],
            existingPending: []
        )

        XCTAssertEqual(pending.map(\.id), ["newer", "middle", "older"])
    }

    func testMergeOrdersByCuratedAtDescendingWithNewestPendingOnTop() {
        let visible = [
            Self.post(id: "visible-new", url: "https://example.com/visible-new", curatedAt: Self.t(20)),
            Self.post(id: "visible-old", url: "https://example.com/visible-old", curatedAt: Self.t(5)),
        ]
        let pending = [
            Self.post(id: "pending-newest", url: "https://example.com/pending-newest", curatedAt: Self.t(40)),
            Self.post(id: "pending-mid", url: "https://example.com/pending-mid", curatedAt: Self.t(25)),
        ]

        let merged = PendingFeedQueue.merge(pending: pending, visible: visible)

        XCTAssertEqual(
            merged.map(\.id),
            ["pending-newest", "pending-mid", "visible-new", "visible-old"]
        )
    }

    func testMergePlacesNewlyCuratedOlderPublishedAtPostAtTop() {
        let visibleNewerPublished = Self.post(
            id: "visible-published-later",
            url: "https://example.com/visible-published-later",
            publishedAt: Self.t(80),
            curatedAt: Self.t(10)
        )
        let visibleOlderPublished = Self.post(
            id: "visible-published-earlier",
            url: "https://example.com/visible-published-earlier",
            publishedAt: Self.t(20),
            curatedAt: Self.t(90)
        )
        let pendingOlderPublishedNewerCurated = Self.post(
            id: "pending-curated-later",
            url: "https://example.com/pending-curated-later",
            publishedAt: Self.t(30),
            curatedAt: Self.t(100)
        )

        let visible = [visibleNewerPublished, visibleOlderPublished]
        let pending = [pendingOlderPublishedNewerCurated]
        let merged = PendingFeedQueue.merge(pending: pending, visible: visible)
        let localOrdered = LocalPostMerge.merge(
            backend: pending + visible,
            local: []
        )

        XCTAssertEqual(
            merged.map(\.id),
            ["pending-curated-later", "visible-published-earlier", "visible-published-later"]
        )
        XCTAssertEqual(merged.map(\.id), localOrdered.map(\.id))
        XCTAssertEqual(merged.first?.id, "pending-curated-later")
    }

    func testMergeUsesIDTieBreakerWhenPublishedAndCuratedAtMatch() {
        let stamp = Self.t(10)
        let pending = [
            Self.post(id: "pending-b", url: "https://example.com/pending-b", curatedAt: stamp),
            Self.post(id: "pending-a", url: "https://example.com/pending-a", curatedAt: stamp),
        ]
        let visible = [
            Self.post(id: "visible-a", url: "https://example.com/visible-a", curatedAt: stamp),
        ]

        let merged = PendingFeedQueue.merge(pending: pending, visible: visible)

        XCTAssertEqual(merged.map(\.id), ["pending-a", "pending-b", "visible-a"])
    }

    func testMergeCapsAtTwoHundredPosts() {
        let visible = (0..<190).map { index in
            Self.post(
                id: "visible-\(index)",
                url: "https://example.com/visible-\(index)",
                curatedAt: Self.t(TimeInterval(index))
            )
        }
        let pending = (0..<20).map { index in
            Self.post(
                id: "pending-\(index)",
                url: "https://example.com/pending-\(index)",
                curatedAt: Self.t(TimeInterval(1_000 + index))
            )
        }

        let merged = PendingFeedQueue.merge(pending: pending, visible: visible)

        XCTAssertEqual(PendingFeedQueue.maxFeedPosts, 200)
        XCTAssertEqual(merged.count, 200)
        XCTAssertEqual(merged.first?.id, "pending-19")
        XCTAssertFalse(merged.contains(where: { $0.id == "visible-0" }))
        XCTAssertEqual(Set(merged.map(\.id)).count, 200)
    }

    func testMergeCapPreservesNewlyArrivedPostsWithOlderPublishedAt() {
        let visible = (0..<200).map { index in
            Self.post(
                id: "visible-\(index)",
                url: "https://example.com/visible-\(index)",
                publishedAt: Self.t(TimeInterval(10_000 + index)),
                curatedAt: Self.t(TimeInterval(index))
            )
        }
        let pending = [
            Self.post(
                id: "pending-old-publish",
                url: "https://example.com/pending-old-publish",
                publishedAt: Self.t(1),
                curatedAt: Self.t(5_000)
            )
        ]

        let merged = PendingFeedQueue.merge(pending: pending, visible: visible)

        XCTAssertEqual(merged.count, 200)
        XCTAssertEqual(merged.first?.id, "pending-old-publish")
        XCTAssertTrue(merged.contains(where: { $0.id == "pending-old-publish" }))
        XCTAssertFalse(merged.contains(where: { $0.id == "visible-0" }))
        XCTAssertTrue(merged.contains(where: { $0.id == "visible-199" }))
    }

    func testReconcileDropsPendingPostsAlreadyVisible() {
        let visible = [
            Self.post(id: "kept", url: "https://example.com/kept", curatedAt: Self.t(10)),
        ]
        let pending = [
            Self.post(id: "kept", url: "https://example.com/kept", curatedAt: Self.t(30)),
            Self.post(id: "still-new", url: "https://example.com/still-new", curatedAt: Self.t(20)),
        ]

        let remaining = PendingFeedQueue.reconcile(pending: pending, visible: visible)

        XCTAssertEqual(remaining.map(\.id), ["still-new"])
    }

    func testPillLabelUsesSingularAndPluralCopy() {
        XCTAssertEqual(PendingFeedQueue.pillLabel(forCount: 1), "1 new post")
        XCTAssertEqual(PendingFeedQueue.pillLabel(forCount: 4), "4 new posts")
    }

    private static func t(_ value: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_798_200_000 + value)
    }

    private static func post(
        id: String,
        url: String,
        publishedAt: Date? = nil,
        curatedAt: Date
    ) -> Post {
        Post(
            id: id,
            platform: .web,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            publishedAt: publishedAt ?? curatedAt,
            curatedAt: curatedAt
        )
    }
}
