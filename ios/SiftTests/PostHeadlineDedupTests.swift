import Foundation
import XCTest
@testable import SiftCore

final class PostHeadlineDedupTests: XCTestCase {
    private let published = Date(timeIntervalSince1970: 1_798_200_000)
    private let curated = Date(timeIntervalSince1970: 1_798_286_400)
    private let url = URL(string: "https://example.com/p/dedup")!

    func testExactMatchXTweetOmitsDuplicateHeadline() {
        let text = "On-device ranking keeps the feed local and skips recycled commentary."
        let post = makePost(
            id: "x-short",
            platform: .x,
            title: text,
            summary: text,
            body: text
        )

        XCTAssertNil(post.headlineText)
        XCTAssertEqual(post.displayedCardBodyText, text)
        XCTAssertNil(post.distinctSummaryCaption)
        XCTAssertFalse(post.displayedCardBodyText.isEmpty)
    }

    func testLongNoteTweetRawPrefixOmitsHeadline() {
        let body = longNoteTweetBody()
        let title = String(collapsed(body).prefix(SourceFetchLimits.excerptLength))
        XCTAssertEqual(title.count, SourceFetchLimits.excerptLength)
        XCTAssertTrue(collapsed(body).hasPrefix(title))
        XCTAssertNotEqual(title, body)

        let post = makePost(
            id: "x-long-raw",
            platform: .x,
            title: title,
            summary: title,
            body: body
        )

        XCTAssertNil(post.headlineText)
        XCTAssertEqual(post.displayedCardBodyText, body)
        XCTAssertNil(post.distinctSummaryCaption)
    }

    func testLongNoteTweetEllipsisPrefixOmitsHeadline() {
        let body = longNoteTweetBody()
        let rawPrefix = String(collapsed(body).prefix(SourceFetchLimits.excerptLength))

        for ellipsis in ["…", "..."] {
            let post = makePost(
                id: "x-long-\(ellipsis)",
                platform: .x,
                title: rawPrefix + ellipsis,
                summary: rawPrefix + ellipsis,
                body: body
            )
            XCTAssertNil(post.headlineText, "expected omitted headline for trailing \(ellipsis)")
            XCTAssertEqual(post.displayedCardBodyText, body)
            XCTAssertFalse(post.displayedCardBodyText.isEmpty)
        }
    }

    func testHackerNewsLinkPostOmitsHeadlineWhenSummaryEqualsTitle() {
        let title = "Show HN: A tiny on-device curator"
        let post = makePost(
            id: "hn-link",
            platform: .hackernews,
            title: title,
            summary: title,
            body: nil
        )

        XCTAssertNil(post.headlineText)
        XCTAssertEqual(post.displayedCardBodyText, title)
        XCTAssertNil(post.distinctSummaryCaption)
        XCTAssertFalse(post.displayedCardBodyText.isEmpty)
    }

    func testWhitespaceAndNewlineDifferencesStillDeduplicate() {
        let post = makePost(
            id: "ws",
            platform: .x,
            title: "Hello   world from\nthe feed",
            summary: "Hello world from the feed",
            body: "Hello\nworld   from the feed"
        )

        XCTAssertNil(post.headlineText)
        XCTAssertEqual(post.displayedCardBodyText, "Hello\nworld   from the feed")
        XCTAssertNil(post.distinctSummaryCaption)
    }

    func testDistinctArticleHeadlineIsPreserved() {
        let post = makePost(
            id: "article",
            platform: .web,
            title: "Sift keeps ranking on device",
            summary: "A walkthrough of keeping ranking local.",
            body: "The prototype scores candidate posts on device and only uploads the keep decisions."
        )

        XCTAssertEqual(post.headlineText, "Sift keeps ranking on device")
        XCTAssertEqual(post.displayedCardBodyText, "The prototype scores candidate posts on device and only uploads the keep decisions.")
        XCTAssertEqual(post.distinctSummaryCaption, "A walkthrough of keeping ranking local.")
    }

    func testShortTitleThatIsFirstWordOfSummaryIsPreserved() {
        let post = makePost(
            id: "swift",
            platform: .web,
            title: "Swift",
            summary: "Swift 6.2 brings new concurrency features",
            body: nil
        )

        XCTAssertEqual(post.headlineText, "Swift")
        XCTAssertEqual(post.displayedCardBodyText, "Swift 6.2 brings new concurrency features")
        XCTAssertFalse(post.displayedCardBodyText.isEmpty)
    }

    func testHeadlineIsKeptWhenDisplayedBodyIsEmpty() {
        let post = makePost(
            id: "title-only",
            platform: .web,
            title: "Headline only",
            summary: "   ",
            body: nil
        )

        XCTAssertEqual(post.headlineText, "Headline only")
        XCTAssertTrue(post.displayedCardBodyText.isEmpty)
    }

    func testJackCardDisplayFieldsShareHeadlineDedup() {
        let duplicateText = "Jack picked three overnight stories worth reading this morning."
        let duplicate = makePost(
            id: "jack-dup",
            platform: .jack,
            title: duplicateText,
            summary: duplicateText,
            body: duplicateText
        )
        XCTAssertNil(duplicate.headlineText)
        XCTAssertEqual(duplicate.displayedCardBodyText, duplicateText)
        XCTAssertNil(duplicate.distinctSummaryCaption)

        let distinct = makePost(
            id: "jack-distinct",
            platform: .jack,
            title: "Jack highlights: overnight markets and policy notes",
            summary: "A concise editorial briefing of the stories worth reading this morning.",
            body: "Jack curated three overnight developments from primary sources."
        )
        XCTAssertEqual(distinct.headlineText, "Jack highlights: overnight markets and policy notes")
        XCTAssertEqual(distinct.displayedCardBodyText, "Jack curated three overnight developments from primary sources.")
        XCTAssertEqual(distinct.distinctSummaryCaption, "A concise editorial briefing of the stories worth reading this morning.")
    }

    private func makePost(
        id: String,
        platform: Platform,
        title: String?,
        summary: String,
        body: String?
    ) -> Post {
        Post(
            id: id,
            platform: platform,
            url: url,
            authorName: "Ada Lovelace",
            authorHandle: "ada",
            title: title,
            summary: summary,
            body: body,
            publishedAt: published,
            curatedAt: curated
        )
    }

    private func longNoteTweetBody() -> String {
        let sentence = "Long-form note tweets keep going past the classic 280 character preview so the card can show the rest of the post. "
        return String(repeating: sentence, count: 6).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func collapsed(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

#if canImport(UIKit)
import SwiftUI
@testable import Sift

@MainActor
final class JackNewsCardDedupTests: XCTestCase {
    func testJackNewsCardUsesSharedDedupedHeadlineAndBody() {
        let text = "Jack picked three overnight stories worth reading this morning."
        let post = Post(
            id: "jack-card",
            platform: .jack,
            url: URL(string: "https://example.com/jack/dedup")!,
            authorName: "Jack",
            authorHandle: "jack",
            title: text,
            summary: text,
            body: text,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_286_400)
        )

        XCTAssertNil(post.headlineText)
        XCTAssertEqual(post.displayedCardBodyText, text)

        let card = JackNewsCard(post: post)
        XCTAssertEqual(card.post.headlineText, post.headlineText)
        XCTAssertEqual(card.post.displayedCardBodyText, post.displayedCardBodyText)

        let host = UIHostingController(rootView: card.frame(width: 361))
        host.view.frame = CGRect(x: 0, y: 0, width: 361, height: 240)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertGreaterThan(host.view.bounds.height, 0)
        XCTAssertFalse(post.displayedCardBodyText.isEmpty)
    }
}
#endif
