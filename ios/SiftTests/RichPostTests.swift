import Foundation
import XCTest
@testable import SiftCore

final class RichPostTests: XCTestCase {
    func testJackPlatformDecodesAndUsesJackDisplayName() throws {
        let json = Data(#""jack""#.utf8)
        let platform = try JSONDecoder.sift.decode(Platform.self, from: json)
        XCTAssertEqual(platform, .jack)
        XCTAssertEqual(platform.rawValue, "jack")
        XCTAssertEqual(platform.displayName, "Jack")
        XCTAssertEqual(platform.badgeLabel, "Jack")
        XCTAssertEqual(platform.symbolName, "newspaper.fill")

        let mixedCase = try JSONDecoder.sift.decode(Platform.self, from: Data(#"" Jack ""#.utf8))
        XCTAssertEqual(mixedCase, .jack)
    }

    func testHackerNewsPlatformDecodesAndUsesHNBadge() throws {
        let json = Data(#""hackernews""#.utf8)
        let platform = try JSONDecoder.sift.decode(Platform.self, from: json)
        XCTAssertEqual(platform, .hackernews)
        XCTAssertEqual(platform.rawValue, "hackernews")
        XCTAssertEqual(platform.badgeLabel, "HN")

        let mixedCase = try JSONDecoder.sift.decode(Platform.self, from: Data(#"" HackerNews ""#.utf8))
        XCTAssertEqual(mixedCase, .hackernews)
    }

    func testUnknownPlatformFallsBackToWebWithoutFailingFeedDecode() throws {
        let json = """
        {
          "posts": [
            {
              "id": "future",
              "platform": "mastodon",
              "url": "https://example.com/p/future",
              "author_name": "Ada",
              "author_handle": "ada",
              "summary": "A future platform post.",
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": null
        }
        """.data(using: .utf8)!

        let page = try JSONDecoder.sift.decode(FeedPage.self, from: json)
        XCTAssertEqual(page.posts.count, 1)
        XCTAssertEqual(page.posts[0].platform, .web)
        XCTAssertEqual(page.posts[0].id, "future")
    }

    func testRichPostFieldsDecodeAndNormalize() throws {
        let json = """
        {
          "id": "rich",
          "platform": "hackernews",
          "url": "https://news.ycombinator.com/item?id=1",
          "author_name": "Ada Lovelace",
          "author_handle": "ada",
          "title": "Show HN",
          "summary": "Curator takeaway.",
          "body": "  Actual post body from the source.  ",
          "thumbnail_url": "https://img.example/thumb.jpg",
          "author_avatar_url": "https://img.example/avatar.jpg",
          "media_urls": [
            "https://img.example/one.jpg",
            "https://img.example/two.jpg"
          ],
          "tags": ["hn"],
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertEqual(post.platform, .hackernews)
        XCTAssertEqual(post.body, "Actual post body from the source.")
        XCTAssertEqual(post.authorAvatarURL?.absoluteString, "https://img.example/avatar.jpg")
        XCTAssertEqual(post.mediaURLs.map(\.absoluteString), [
            "https://img.example/one.jpg",
            "https://img.example/two.jpg",
        ])
    }

    func testWhitespaceBodyAndInvalidRichURLsDecodeSafely() throws {
        let json = """
        {
          "id": "safe",
          "platform": "web",
          "url": "https://example.com/p/safe",
          "author_name": "Ada",
          "author_handle": "@ada",
          "summary": "Takeaway.",
          "body": "   \\n\\t  ",
          "thumbnail_url": "javascript:alert(1)",
          "author_avatar_url": "javascript:alert(1)",
          "media_urls": [
            "",
            "not a url",
            "ftp://files.example/a.jpg",
            "https://user:secret@cdn.example/secret.jpg",
            "https://cdn.example/ok.jpg",
            "https://"
          ],
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertNil(post.body)
        XCTAssertNil(post.thumbnailURL)
        XCTAssertNil(post.authorAvatarURL)
        XCTAssertEqual(post.mediaURLs.map(\.absoluteString), ["https://cdn.example/ok.jpg"])
        XCTAssertEqual(post.previewMediaURLs.map(\.absoluteString), ["https://cdn.example/ok.jpg"])
    }

    func testUnsafeThumbnailURLsDecodeAsNilAndStayOutOfPreviewMedia() throws {
        let invalidThumbnails = [
            "file:///tmp/thumb.jpg",
            "javascript:alert(1)",
            "data:image/png;base64,aaaa",
            "https://user:secret@cdn.example/thumb.jpg",
        ]

        for raw in invalidThumbnails {
            let json = """
            {
              "id": "thumb",
              "platform": "web",
              "url": "https://example.com/p/thumb",
              "author_name": "Ada",
              "author_handle": "ada",
              "summary": "Takeaway.",
              "thumbnail_url": "\(raw)",
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
            """.data(using: .utf8)!

            let post = try JSONDecoder.sift.decode(Post.self, from: json)
            XCTAssertNil(post.thumbnailURL, "expected nil thumbnail for \(raw)")
            XCTAssertEqual(post.previewMediaURLs, [], "expected no preview media for \(raw)")
        }
    }

    func testProgrammaticPostInitDropsUnsafeImageURLs() {
        let published = Date(timeIntervalSince1970: 1_798_200_000)
        let curated = Date(timeIntervalSince1970: 1_798_286_400)
        let url = URL(string: "https://example.com/p/1")!
        let unsafeThumb = URL(string: "file:///tmp/thumb.jpg")!
        let credentialThumb = URL(string: "https://user:secret@cdn.example/thumb.jpg")!
        let safeThumb = URL(string: "https://img.example/thumb.jpg")!
        let unsafeMedia = URL(string: "data:image/png;base64,aaaa")!

        let fileThumb = Post(
            id: "file-thumb",
            platform: .web,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Takeaway.",
            thumbnailURL: unsafeThumb,
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertNil(fileThumb.thumbnailURL)
        XCTAssertEqual(fileThumb.previewMediaURLs, [])

        let credentialed = Post(
            id: "cred-thumb",
            platform: .web,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Takeaway.",
            thumbnailURL: credentialThumb,
            authorAvatarURL: URL(string: "https://user@cdn.example/avatar.jpg"),
            mediaURLs: [unsafeMedia, safeThumb],
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertNil(credentialed.thumbnailURL)
        XCTAssertNil(credentialed.authorAvatarURL)
        XCTAssertEqual(credentialed.mediaURLs, [safeThumb])
        XCTAssertEqual(credentialed.previewMediaURLs, [safeThumb])
    }

    func testOmittedRichFieldsRemainBackwardCompatible() throws {
        let json = """
        {
          "id": "legacy",
          "platform": "rss",
          "url": "https://example.com/p/legacy",
          "author_name": "Ada",
          "author_handle": "ada",
          "summary": "Older payload.",
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertNil(post.body)
        XCTAssertNil(post.authorAvatarURL)
        XCTAssertEqual(post.mediaURLs, [])
        XCTAssertEqual(post.summary, "Older payload.")
        XCTAssertEqual(post.primaryBodyText, "Older payload.")
        XCTAssertNil(post.distinctSummaryCaption)
        XCTAssertEqual(post.previewMediaURLs, [])
    }

    func testNullRichFieldsDecodeAsEmpty() throws {
        let json = """
        {
          "id": "nulls",
          "platform": "web",
          "url": "https://example.com/p/nulls",
          "author_name": "Ada",
          "author_handle": "ada",
          "summary": "Takeaway.",
          "body": null,
          "author_avatar_url": null,
          "media_urls": null,
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertNil(post.body)
        XCTAssertNil(post.authorAvatarURL)
        XCTAssertEqual(post.mediaURLs, [])
    }

    func testAuthorInitialsPreferNameThenHandleThenPlatform() {
        XCTAssertEqual(Post.authorInitials(name: "Ada Lovelace", handle: "ada", platform: .web), "AL")
        XCTAssertEqual(Post.authorInitials(name: "Ada", handle: "ada", platform: .web), "AD")
        XCTAssertEqual(Post.authorInitials(name: "  ", handle: "@gracehopper", platform: .hackernews), "GR")
        XCTAssertEqual(Post.authorInitials(name: "", handle: "", platform: .hackernews), "HN")
        XCTAssertEqual(Post.authorInitials(name: "", handle: "", platform: .youtube), "YO")
    }

    func testHandleFormattingAvoidsDuplicateAtPrefix() {
        XCTAssertEqual(Post.formattedHandle("ada"), "@ada")
        XCTAssertEqual(Post.formattedHandle("@ada"), "@ada")
        XCTAssertEqual(Post.formattedHandle("  @ada  "), "@ada")
        XCTAssertEqual(Post.formattedHandle("   "), "")
        XCTAssertEqual(Post.formattedHandle("UCBJycsmduvYEL83R_U4JriQ"), "")
        XCTAssertEqual(Post.formattedHandle("@UCBJycsmduvYEL83R_U4JriQ"), "")
    }

    func testPrimaryAndSecondaryTextAvoidDuplicatingBodyAndSummary() {
        let published = Date(timeIntervalSince1970: 1_798_200_000)
        let curated = Date(timeIntervalSince1970: 1_798_286_400)
        let url = URL(string: "https://example.com/p/1")!

        let legacy = Post(
            id: "legacy",
            platform: .web,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            title: "Headline",
            summary: "Older summary.",
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertEqual(legacy.headlineText, "Headline")
        XCTAssertEqual(legacy.primaryBodyText, "Older summary.")
        XCTAssertNil(legacy.distinctSummaryCaption)

        let rich = Post(
            id: "rich",
            platform: .hackernews,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            title: "Headline",
            summary: "Curator note.",
            body: "Actual source body.",
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertEqual(rich.primaryBodyText, "Actual source body.")
        XCTAssertEqual(rich.distinctSummaryCaption, "Curator note.")

        let duplicate = Post(
            id: "dup",
            platform: .web,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Same   TEXT",
            body: "same text",
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertEqual(duplicate.primaryBodyText, "same text")
        XCTAssertNil(duplicate.distinctSummaryCaption)
        XCTAssertNil(duplicate.headlineText)
    }

    func testPreviewMediaFallsBackToThumbnailWhenMediaURLsAreEmpty() {
        let published = Date(timeIntervalSince1970: 1_798_200_000)
        let curated = Date(timeIntervalSince1970: 1_798_286_400)
        let url = URL(string: "https://www.example.com/p/1")!
        let thumb = URL(string: "https://img.example/thumb.jpg")!
        let first = URL(string: "https://img.example/one.jpg")!
        let second = URL(string: "https://img.example/two.jpg")!

        let withMedia = Post(
            id: "media",
            platform: .instagram,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Photos",
            thumbnailURL: thumb,
            mediaURLs: [first, second],
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertEqual(withMedia.previewMediaURLs, [first, second])
        XCTAssertEqual(withMedia.sourceDomain, "example.com")

        let thumbnailOnly = Post(
            id: "thumb",
            platform: .youtube,
            url: url,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Video",
            thumbnailURL: thumb,
            publishedAt: published,
            curatedAt: curated
        )
        XCTAssertEqual(thumbnailOnly.previewMediaURLs, [thumb])
        XCTAssertEqual(thumbnailOnly.formattedAuthorHandle, "@ada")
        XCTAssertEqual(thumbnailOnly.authorInitials, "AD")
    }
}
