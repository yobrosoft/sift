import Foundation
import XCTest
@testable import SiftCore

final class MediaClassifierTests: XCTestCase {
    func testExtractsYouTubeIDFromWatchURLs() {
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://youtube.com/watch?v=dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://m.youtube.com/watch?v=dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch/?v=dQw4w9WgXcQ&t=30s&feature=share"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "http://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
    }

    func testExtractsYouTubeIDFromShortEmbedLiveAndShareURLs() {
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://youtu.be/dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://youtu.be/dQw4w9WgXcQ/?t=12"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/shorts/dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://youtube.com/shorts/dQw4w9WgXcQ/?feature=share"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/embed/dQw4w9WgXcQ?rel=0"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://m.youtube.com/live/dQw4w9WgXcQ?feature=share"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/live/dQw4w9WgXcQ/"),
            "dQw4w9WgXcQ"
        )
    }

    func testRejectsInvalidYouTubeHostsSchemesAndIDs() {
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://notyoutube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://youtube.com.evil.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://evil.com/youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "javascript:alert(1)"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "ftp://youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "file:///watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch?v="))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch?v=short"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQextra"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXc!"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://youtu.be/"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://youtu.be/abc"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/shorts/"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: URL(string: "https://user:secret@www.youtube.com/watch?v=dQw4w9WgXcQ")!))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://youtuK.be/dQw4w9WgXcQ"))
        XCTAssertNil(MediaClassifier.youtubeVideoID(from: "https://you%E2%84%AAtube.com/watch?v=dQw4w9WgXcQ"))
    }

    func testYouTubeHostNormalizationIsASCIIOnlyAndStripsTrailingDots() {
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://WWW.YouTube.COM./watch?v=dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
        XCTAssertEqual(
            MediaClassifier.youtubeVideoID(from: "https://YOUTU.BE./dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )
    }

    func testCanonicalEmbedAndFallbackThumbnailURLs() throws {
        let embedURL = try XCTUnwrap(MediaClassifier.youtubeEmbedURL(for: "dQw4w9WgXcQ"))
        XCTAssertEqual(embedURL.host, "www.youtube-nocookie.com")
        XCTAssertEqual(embedURL.path, "/embed/dQw4w9WgXcQ")
        let embedItems = URLComponents(url: embedURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(embedItems.first(where: { $0.name == "playsinline" })?.value, "1")
        XCTAssertEqual(embedItems.first(where: { $0.name == "autoplay" })?.value, "1")
        XCTAssertEqual(embedItems.first(where: { $0.name == "rel" })?.value, "0")
        XCTAssertEqual(embedItems.first(where: { $0.name == "origin" })?.value, "https://sift.yobrosoft.com")
        XCTAssertEqual(
            MediaClassifier.youtubeThumbnailURL(for: "dQw4w9WgXcQ")?.absoluteString,
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
        XCTAssertNil(MediaClassifier.youtubeEmbedURL(for: "nope"))
        XCTAssertNil(MediaClassifier.youtubeThumbnailURL(for: ""))
    }

    func testClassifiesDirectVideoExtensionsIgnoringCaseQueryAndFragment() {
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/clip.mp4"))
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/clip.MP4?token=abc"))
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/clip.mov#t=3"))
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/clip.M4V?download=1"))
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/live/stream.m3u8?hd=1"))
        XCTAssertTrue(MediaClassifier.isDirectVideoURL("https://cdn.example/clip.mp4/"))
        XCTAssertTrue(
            MediaClassifier.isDirectVideoURL(
                "https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/720x1280/abc.mp4?tag=12"
            )
        )
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("https://cdn.example/photo.jpg"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("https://cdn.example/photo.mp4.jpg"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("javascript:alert(1)"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("file:///tmp/clip.mp4"))
    }

    func testXVideoMP4WithQueryStringClassifiesAsDirectVideoAndKeepsPoster() {
        let videoURL = "https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/720x1280/abc.mp4?tag=12"
        let posterURL = "https://pbs.twimg.com/media/video-preview.jpg"
        let post = makePost(
            platform: .x,
            url: "https://x.com/OpenAI/status/701",
            thumbnailURL: posterURL,
            mediaURLs: [videoURL]
        )
        let media = MediaClassifier.classify(post)
        XCTAssertEqual(media.directVideoURL?.absoluteString, videoURL)
        XCTAssertEqual(media.posterURL?.absoluteString, posterURL)
        XCTAssertTrue(media.showsVideoCard)
        XCTAssertTrue(media.imageURLs.isEmpty)
    }

    func testClassifyKeepsVideoURLsOutOfImageURLsAndDeduplicatesImages() {
        let post = makePost(
            url: "https://example.com/p/gallery",
            thumbnailURL: "https://cdn.example/thumb.jpg",
            mediaURLs: [
                "https://cdn.example/one.jpg",
                "https://cdn.example/clip.mp4?token=1",
                "https://cdn.example/one.jpg",
                "https://cdn.example/two.PNG",
                "https://cdn.example/clip.MOV",
                "ftp://cdn.example/skip.jpg",
            ]
        )
        let media = MediaClassifier.classify(post)
        XCTAssertNil(media.youtubeVideoID)
        XCTAssertEqual(media.directVideoURL?.absoluteString, "https://cdn.example/clip.mp4?token=1")
        XCTAssertEqual(media.posterURL?.absoluteString, "https://cdn.example/thumb.jpg")
        XCTAssertEqual(media.imageURLs.map(\.absoluteString), [
            "https://cdn.example/one.jpg",
            "https://cdn.example/two.PNG",
        ])
        XCTAssertFalse(media.imageURLs.contains(where: MediaClassifier.isDirectVideoURL))
    }

    func testClassifyFallsBackToThumbnailWhenMediaURLsHaveNoImages() {
        let post = makePost(
            url: "https://example.com/p/thumb",
            thumbnailURL: "https://cdn.example/thumb.jpg",
            mediaURLs: []
        )
        let media = MediaClassifier.classify(post)
        XCTAssertFalse(media.showsVideoCard)
        XCTAssertEqual(media.imageURLs.map(\.absoluteString), ["https://cdn.example/thumb.jpg"])
    }

    func testYouTubePostUsesFallbackThumbnailWhenMissing() {
        let post = makePost(
            platform: .youtube,
            url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            thumbnailURL: nil,
            mediaURLs: []
        )
        let media = MediaClassifier.classify(post)
        XCTAssertEqual(media.youtubeVideoID, "dQw4w9WgXcQ")
        XCTAssertEqual(media.youtubeEmbedURL, MediaClassifier.youtubeEmbedURL(for: "dQw4w9WgXcQ"))
        XCTAssertTrue(media.hasMedia)
        XCTAssertEqual(
            media.posterURL?.absoluteString,
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
        XCTAssertTrue(media.imageURLs.isEmpty)
        XCTAssertNil(media.directVideoURL)
    }

    func testYouTubePostPrefersProvidedThumbnailAndSkipsDuplicatePosterImage() {
        let post = makePost(
            platform: .youtube,
            url: "https://youtu.be/dQw4w9WgXcQ",
            thumbnailURL: "https://cdn.example/custom-thumb.jpg",
            mediaURLs: [
                "https://cdn.example/custom-thumb.jpg",
                "https://cdn.example/still.jpg",
            ]
        )
        let media = MediaClassifier.classify(post)
        XCTAssertEqual(media.youtubeVideoID, "dQw4w9WgXcQ")
        XCTAssertEqual(media.posterURL?.absoluteString, "https://cdn.example/custom-thumb.jpg")
        XCTAssertEqual(media.imageURLs.map(\.absoluteString), ["https://cdn.example/still.jpg"])
    }

    func testYouTubeIDCanComeFromMediaURLsWhenPostURLIsNotYouTube() {
        let post = makePost(
            url: "https://example.com/p/roundup",
            thumbnailURL: nil,
            mediaURLs: ["https://www.youtube.com/embed/dQw4w9WgXcQ"]
        )
        let media = MediaClassifier.classify(post)
        XCTAssertEqual(media.youtubeVideoID, "dQw4w9WgXcQ")
        XCTAssertEqual(
            media.posterURL?.absoluteString,
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
        XCTAssertTrue(media.imageURLs.isEmpty)
    }

    func testDirectVideoThumbnailIsNeverTreatedAsAnImage() {
        let post = makePost(
            url: "https://example.com/p/video",
            thumbnailURL: "https://cdn.example/poster.m3u8",
            mediaURLs: ["https://cdn.example/clip.m4v"]
        )
        let media = MediaClassifier.classify(post)
        XCTAssertEqual(media.directVideoURL?.absoluteString, "https://cdn.example/clip.m4v")
        XCTAssertNil(media.posterURL)
        XCTAssertTrue(media.imageURLs.isEmpty)
    }

    func testYouTubeEmbedRequestAndHTMLWrapperSendRefererAndOrigin() throws {
        let embedURL = try XCTUnwrap(MediaClassifier.youtubeEmbedURL(for: "dQw4w9WgXcQ"))
        let request = MediaClassifier.youtubeEmbedRequest(for: embedURL)
        XCTAssertEqual(request.url, embedURL)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://sift.yobrosoft.com/")
        XCTAssertEqual(MediaClassifier.youtubeEmbedBaseURL().absoluteString, "https://sift.yobrosoft.com")

        let html = MediaClassifier.youtubeEmbedHTML(for: embedURL)
        XCTAssertTrue(html.contains("referrerpolicy=\"strict-origin-when-cross-origin\""))
        XCTAssertTrue(html.contains("allow=\"autoplay; encrypted-media; picture-in-picture; fullscreen\""))
        XCTAssertTrue(html.contains("allowfullscreen"))
        XCTAssertTrue(html.contains("playsinline=\"1\""))
        XCTAssertTrue(html.contains("origin=https://sift.yobrosoft.com") || html.contains("origin=https%3A%2F%2Fsift.yobrosoft.com"))
        XCTAssertTrue(html.contains("/embed/dQw4w9WgXcQ"))
        XCTAssertFalse(html.contains("<script"))
    }

    func testHasMediaIsFalseForTextOnlyPosts() {
        let post = makePost(
            url: "https://example.com/p/text",
            thumbnailURL: nil,
            mediaURLs: []
        )
        let media = MediaClassifier.classify(post)
        XCTAssertFalse(media.hasMedia)
        XCTAssertFalse(media.showsVideoCard)
        XCTAssertFalse(media.hasImages)
    }

    func testEmptyThumbnailStringIsTreatedAsMissing() {
        let post = makePost(
            platform: .youtube,
            url: "https://www.youtube.com/shorts/dQw4w9WgXcQ",
            thumbnailURL: nil,
            mediaURLs: []
        )
        XCTAssertEqual(
            MediaClassifier.classify(post).posterURL?.absoluteString,
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
    }

    private func makePost(
        platform: Platform = .web,
        url: String,
        thumbnailURL: String?,
        mediaURLs: [String]
    ) -> Post {
        Post(
            id: "media",
            platform: platform,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Media post",
            thumbnailURL: thumbnailURL.flatMap(URL.init(string:)),
            mediaURLs: mediaURLs.compactMap(URL.init(string:)),
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_286_400)
        )
    }
}
