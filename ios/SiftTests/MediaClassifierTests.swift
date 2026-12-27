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
    }

    func testCanonicalEmbedAndFallbackThumbnailURLs() {
        XCTAssertEqual(
            MediaClassifier.youtubeEmbedURL(for: "dQw4w9WgXcQ")?.absoluteString,
            "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?playsinline=1&autoplay=1&rel=0"
        )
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
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("https://cdn.example/photo.jpg"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("https://cdn.example/photo.mp4.jpg"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("javascript:alert(1)"))
        XCTAssertFalse(MediaClassifier.isDirectVideoURL("file:///tmp/clip.mp4"))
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
        XCTAssertEqual(
            media.youtubeEmbedURL?.absoluteString,
            "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?playsinline=1&autoplay=1&rel=0"
        )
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
