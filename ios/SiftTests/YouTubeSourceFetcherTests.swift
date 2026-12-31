import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class YouTubeSourceFetcherTests: XCTestCase {
    private var fetcher: YouTubeSourceFetcher!
    private var handleStore: InMemoryYouTubeHandleChannelIDStore!
    private let sourceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let channelID = "UCBJycsmduvYEL83R_U4JriQ"
    private let replacementChannelID = "UCaaaaaaaaaaaaaaaaaaaaaa"

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        handleStore = InMemoryYouTubeHandleChannelIDStore()
        fetcher = YouTubeSourceFetcher(
            session: MockURLProtocol.makeSession(),
            handleChannelIDStore: handleStore
        )
    }

    override func tearDown() {
        MockURLProtocol.reset()
        fetcher = nil
        handleStore = nil
        super.tearDown()
    }

    func testDirectChannelIDParsesAtomFieldsAndHonorsLimit() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.host, "www.youtube.com")
            XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
            XCTAssertEqual(request.timeoutInterval, SourceFetchLimits.requestTimeout)
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: channelID)
        let posts = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts[0].platform, .youtube)
        XCTAssertEqual(posts[0].title, "First video")
        XCTAssertEqual(posts[0].url.absoluteString, "https://www.youtube.com/watch?v=abc123")
        XCTAssertEqual(posts[0].author, "MKBHD")
        XCTAssertEqual(posts[0].authorHandle, "")
        XCTAssertEqual(posts[0].youtubeChannelID, channelID)
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://i.ytimg.com/vi/abc123/hqdefault.jpg")
        XCTAssertEqual(posts[0].body, "A short description of the video.")
        XCTAssertEqual(posts[0].publishedAt, RFC3339.parse("2026-12-25T12:00:00Z"))
        XCTAssertEqual(posts[0].sourceID, sourceID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testHandleResolutionFetchesHTMLThenAtomFeed() async throws {
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@mkbhd" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<html><script>{"channelId":"UCBJycsmduvYEL83R_U4JriQ"}</script></html>"#.utf8)
                )
            }
            if path == "/feeds/videos.xml" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/atom+xml"],
                    body: Data(Self.sampleFeed.utf8)
                )
            }
            XCTFail("unexpected path \(path)")
            return .init(status: 404, headers: [:], body: Data())
        }

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/@") {
                XCTAssertEqual(path, "/@mkbhd")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.title), ["First video", "Second video"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
    }

    func testFetchedWatchPostHidesChannelIDAndStillCreditsYouTubeSource() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: channelID)
        let candidates = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(candidates.count, 1)
        let post = candidates[0].curatedPost(summary: "A useful video.")
        XCTAssertEqual(post.url.absoluteString, "https://www.youtube.com/watch?v=abc123")
        XCTAssertEqual(post.youtubeChannelID, channelID)
        XCTAssertFalse(post.formattedAuthorHandle.contains("UC"))
        XCTAssertFalse(post.sourceLine.contains("UC"))
        XCTAssertFalse(post.sourceLine.contains("@UC"))
        XCTAssertEqual(post.formattedAuthorHandle, "")
        XCTAssertEqual(post.sourceLine, "MKBHD")
        XCTAssertTrue(
            SourceAffinity.matches(
                source,
                post: post,
                youtubeAliases: ["@mkbhd": channelID]
            )
        )
        XCTAssertTrue(
            SourceAffinity.matches(
                FeedSource(kind: .youtube, identifier: "@mkbhd"),
                post: post,
                youtubeAliases: ["@mkbhd": channelID]
            )
        )
    }

    func testPlainTopicIdentifiersAreRejectedWithoutNetworking() async {
        MockURLProtocol.setHandler { _ in
            XCTFail("plain YouTube topics must not make a network request")
            return .init(status: 500, headers: [:], body: Data())
        }

        for identifier in ["mkbhd", "veritasium", "swift concurrency"] {
            let source = FeedSource(kind: .youtube, identifier: identifier)
            do {
                _ = try await fetcher.fetchCandidates(for: source, limit: 5)
                XCTFail("expected unsupported identifier for \(identifier)")
            } catch let error as SourceFetchError {
                XCTAssertEqual(error, .unsupportedIdentifier)
            } catch {
                XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)
    }

    func testInvalidChannelIDLengthIsRejectedWithoutNetworking() async {
        MockURLProtocol.setHandler { _ in
            XCTFail("invalid channel IDs must not make a network request")
            return .init(status: 500, headers: [:], body: Data())
        }

        let source = FeedSource(kind: .youtube, identifier: "UCBJycsmduvYEL83R_U4Jri")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected unsupported identifier")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .unsupportedIdentifier)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)
    }

    func testCanonicalAndExternalIDWinOverEarlierGenericChannelID() async throws {
        let featured = "UCaaaaaaaaaaaaaaaaaaaaaa"
        let canonical = channelID
        XCTAssertEqual(featured.count, 24)
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@mkbhd" {
                let html = """
                <html>
                  <script>{"channelId":"\(featured)"}</script>
                  <script>{"externalId":"\(canonical)"}</script>
                  <link rel="canonical" href="https://www.youtube.com/channel/\(canonical)">
                </html>
                """
                return .init(status: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
            }
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, canonical)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(posts.map(\.title), ["First video"])
    }

    func testHandleResolutionSucceedsForChannelHTMLLargerThanDefaultHTMLCap() async throws {
        let html = Self.channelHTML(
            channelID: channelID,
            minimumBytes: 2_600_000
        )
        XCTAssertGreaterThan(html.utf8.count, SourceFetchLimits.maxHTMLBytes)
        XCTAssertGreaterThan(html.utf8.count, 2_097_152)
        XCTAssertLessThanOrEqual(html.utf8.count, SourceFetchLimits.maxYouTubeHTMLBytes)
        XCTAssertTrue(html.contains("<head>"))
        XCTAssertTrue(html.contains(channelID))

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@3blue1brown" {
                return .init(
                    status: 200,
                    headers: [
                        "Content-Type": "text/html",
                        "Content-Length": "\(html.utf8.count)",
                    ],
                    body: Data(html.utf8)
                )
            }
            if path == "/feeds/videos.xml" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/atom+xml"],
                    body: Data(Self.sampleFeed.utf8)
                )
            }
            XCTFail("unexpected path \(path)")
            return .init(status: 404, headers: [:], body: Data())
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@3blue1brown")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.title), ["First video", "Second video"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertEqual(MockURLProtocol.recordedRequests[0].request.url?.path, "/@3blue1brown")
        XCTAssertEqual(MockURLProtocol.recordedRequests[1].request.url?.path, "/feeds/videos.xml")
    }

    func testHandleResolutionRejectsChannelHTMLAboveSafetyBound() async {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@huge")
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxYouTubeHTMLBytes + 8)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "text/html",
                    "Content-Length": "\(body.count)",
                ],
                body: body
            )
        }

        let source = FeedSource(kind: .youtube, identifier: "@huge")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testHandleResolutionFailsWhenChannelIDMissing() async {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@missing")
            return .init(
                status: 200,
                headers: ["Content-Type": "text/html"],
                body: Data("<html><body>No channel metadata</body></html>".utf8)
            )
        }

        let source = FeedSource(kind: .youtube, identifier: "@missing")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected channel ID error")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .channelIDNotFound)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testUnsafeEntryAndThumbnailURLsAreRejected() async throws {
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>Bad JS</title>
            <link rel="alternate" href="javascript:alert(1)"/>
            <author><name>Chan</name></author>
            <published>2026-12-25T12:00:00+00:00</published>
          </entry>
          <entry>
            <title>Bad file</title>
            <link rel="alternate" href="file:///tmp/video"/>
            <author><name>Chan</name></author>
          </entry>
          <entry>
            <title>Bad creds</title>
            <link rel="alternate" href="https://user:pass@www.youtube.com/watch?v=creds"/>
            <author><name>Chan</name></author>
          </entry>
          <entry>
            <title>Safe video</title>
            <link rel="alternate" href="https://www.youtube.com/watch?v=safe123"/>
            <author><name>Chan</name></author>
            <published>2026-12-25T12:00:00+00:00</published>
            <media:group>
              <media:thumbnail url="javascript:alert(1)"/>
              <media:description>Keep the video even if the thumbnail is unsafe.</media:description>
            </media:group>
          </entry>
          <entry>
            <title>Long URL</title>
            <link rel="alternate" href="https://example.com/\(String(repeating: "b", count: 3_000))"/>
            <author><name>Chan</name></author>
          </entry>
        </feed>
        """

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/atom+xml"], body: Data(feed.utf8))
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: channelID)
        let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.title), ["Safe video"])
        XCTAssertNil(posts[0].thumbnailURL)
        XCTAssertEqual(posts[0].body, "Keep the video even if the thumbnail is unsafe.")
    }

    func testDescriptionKeepsLiteralAngleBracketsAndAmpersands() async throws {
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>Generics</title>
            <link rel="alternate" href="https://www.youtube.com/watch?v=generic1"/>
            <author><name>Chan</name></author>
            <published>2026-12-25T12:00:00+00:00</published>
            <media:group>
              <media:description>Use Vec&lt;T&gt; and keep literal &amp;amp; intact.</media:description>
            </media:group>
          </entry>
        </feed>
        """

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/atom+xml"], body: Data(feed.utf8))
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: channelID)
        let posts = try await fetcher.fetchCandidates(for: source, limit: 5)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts[0].body, "Use Vec<T> and keep literal &amp; intact.")
    }

    func testHandleCacheHitSkipsHTMLAndRequestsAtomFeedDirectly() async throws {
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            XCTAssertEqual(path, "/feeds/videos.xml")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@MKBHD")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.title), ["First video", "Second video"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(MockURLProtocol.recordedRequests[0].request.url?.path, "/feeds/videos.xml")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 0)
    }

    func testHandleCacheMissPopulatesAndPersistsAcrossStoreReinstantiation() async throws {
        let suite = "sift.youtube.handle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let standardDefaultsSnapshot = UserDefaults.standard.data(
            forKey: UserDefaultsYouTubeHandleChannelIDStore.storageKey
        )

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@mkbhd" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">"#.utf8)
                )
            }
            if path == "/feeds/videos.xml" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/atom+xml"],
                    body: Data(Self.sampleFeed.utf8)
                )
            }
            XCTFail("unexpected path \(path)")
            return .init(status: 404, headers: [:], body: Data())
        }

        let firstStore = UserDefaultsYouTubeHandleChannelIDStore(defaults: defaults)
        let firstFetcher = YouTubeSourceFetcher(
            session: MockURLProtocol.makeSession(),
            handleChannelIDStore: firstStore
        )
        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        let firstPosts = try await firstFetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(firstPosts.map(\.title), ["First video"])
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 1)
        XCTAssertEqual(firstStore.channelID(forHandle: "@mkbhd"), channelID)

        MockURLProtocol.reset()
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let reloadedStore = UserDefaultsYouTubeHandleChannelIDStore(defaults: defaults)
        XCTAssertEqual(reloadedStore.channelID(forHandle: "@MKBHD"), channelID)
        let reloadedFetcher = YouTubeSourceFetcher(
            session: MockURLProtocol.makeSession(),
            handleChannelIDStore: reloadedStore
        )
        let secondPosts = try await reloadedFetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(secondPosts.map(\.title), ["First video"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 0)
        XCTAssertEqual(
            UserDefaults.standard.data(forKey: UserDefaultsYouTubeHandleChannelIDStore.storageKey),
            standardDefaultsSnapshot
        )
    }

    func testInvalidCachedChannelIDIsIgnoredAndReResolved() async throws {
        let suite = "sift.youtube.invalid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            Data(#"{"entries":[{"handle":"@mkbhd","channelID":"not-a-channel"}]}"#.utf8),
            forKey: UserDefaultsYouTubeHandleChannelIDStore.storageKey
        )
        let invalidStore = UserDefaultsYouTubeHandleChannelIDStore(defaults: defaults)
        XCTAssertNil(invalidStore.channelID(forHandle: "@mkbhd"))

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@mkbhd" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<script>{"channelId":"UCBJycsmduvYEL83R_U4JriQ"}</script>"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let isolatedFetcher = YouTubeSourceFetcher(
            session: MockURLProtocol.makeSession(),
            handleChannelIDStore: invalidStore
        )
        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        _ = try await isolatedFetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 1)
        XCTAssertEqual(invalidStore.channelID(forHandle: "@mkbhd"), channelID)
    }

    func testHandleCacheEvictsOldestEntriesWhenOverCap() {
        for index in 0..<YouTubeHandleChannelIDLimits.maxEntries {
            let suffix = String(format: "%022d", index)
            handleStore.store(channelID: "UC\(suffix)", forHandle: "@channel\(index)")
        }
        XCTAssertEqual(handleStore.channelID(forHandle: "@channel0"), "UC\(String(format: "%022d", 0))")

        handleStore.store(
            channelID: "UC\(String(format: "%022d", YouTubeHandleChannelIDLimits.maxEntries))",
            forHandle: "@overflow"
        )
        XCTAssertNil(handleStore.channelID(forHandle: "@channel1"))
        XCTAssertEqual(
            handleStore.channelID(forHandle: "@overflow"),
            "UC\(String(format: "%022d", YouTubeHandleChannelIDLimits.maxEntries))"
        )
        XCTAssertEqual(
            handleStore.channelID(forHandle: "@channel0"),
            "UC\(String(format: "%022d", 0))"
        )
    }

    func testCachedChannelIDHTTP404FallsBackOnceToHTMLAndUpdatesCache() async throws {
        let staleID = channelID
        let freshID = replacementChannelID
        handleStore.store(channelID: staleID, forHandle: "@mkbhd")

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/feeds/videos.xml" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let requestedID = items.first(where: { $0.name == "channel_id" })?.value
                if requestedID == staleID {
                    return .init(status: 404, headers: [:], body: Data())
                }
                XCTAssertEqual(requestedID, freshID)
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/atom+xml"],
                    body: Data(Self.sampleFeed.utf8)
                )
            }
            if path == "/@mkbhd" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data("<link rel=\"canonical\" href=\"https://www.youtube.com/channel/\(freshID)\">".utf8)
                )
            }
            XCTFail("unexpected path \(path)")
            return .init(status: 500, headers: [:], body: Data())
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(posts.map(\.title), ["First video"])
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), freshID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.map { $0.request.url?.path }, [
            "/feeds/videos.xml",
            "/@mkbhd",
            "/feeds/videos.xml",
        ])
    }

    func testCachedChannelIDHTTP404DoesNotLoopWhenRetryAlso404s() async {
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/@mkbhd" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">"#.utf8)
                )
            }
            return .init(status: 404, headers: [:], body: Data())
        }

        let source = FeedSource(kind: .youtube, identifier: "@mkbhd")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 1)
            XCTFail("expected HTTP 404 after a single fallback")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .httpStatus(404))
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(MockURLProtocol.recordedRequests.map { $0.request.url?.path }, [
            "/feeds/videos.xml",
            "/@mkbhd",
            "/feeds/videos.xml",
        ])
    }

    func testHandleCacheInvalidationForcesHTMLResolutionAgain() async throws {
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/@") {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data(#"<link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let source = FeedSource(id: sourceID, kind: .youtube, identifier: "@mkbhd")
        _ = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 1)
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), channelID)

        handleStore.invalidate(handle: "@mkbhd")
        XCTAssertNil(handleStore.channelID(forHandle: "@mkbhd"))

        _ = try await fetcher.fetchCandidates(for: source, limit: 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 2)
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), channelID)
    }

    func testNon2xxAndOversizedFeedFailCleanly() async {
        let source = FeedSource(kind: .youtube, identifier: channelID)

        MockURLProtocol.setHandler { _ in
            .init(status: 404, headers: [:], body: Data())
        }
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected HTTP error")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .httpStatus(404))
        } catch {
            XCTFail("unexpected error \(error)")
        }

        MockURLProtocol.setHandler { _ in
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxXMLBytes + 8)
            return .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    private static func channelHTML(channelID: String, minimumBytes: Int) -> String {
        let prefix = """
        <html><head>
        <link rel="canonical" href="https://www.youtube.com/channel/\(channelID)">
        </head><body>
        """
        let suffix = "</body></html>"
        let paddingCount = max(0, minimumBytes - prefix.utf8.count - suffix.utf8.count)
        return prefix + String(repeating: "x", count: paddingCount) + suffix
    }

    private static let sampleFeed = """
    <?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
      <title>MKBHD</title>
      <entry>
        <id>yt:video:abc123</id>
        <yt:videoId>abc123</yt:videoId>
        <title>First video</title>
        <link rel="alternate" href="https://www.youtube.com/watch?v=abc123"/>
        <author>
          <name>MKBHD</name>
          <uri>https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ</uri>
        </author>
        <published>2026-12-25T12:00:00+00:00</published>
        <media:group>
          <media:title>First video</media:title>
          <media:thumbnail url="https://i.ytimg.com/vi/abc123/hqdefault.jpg" width="480" height="360"/>
          <media:description>A short description of the video.</media:description>
        </media:group>
      </entry>
      <entry>
        <id>yt:video:def456</id>
        <yt:videoId>def456</yt:videoId>
        <title>Second video</title>
        <link rel="alternate" href="https://www.youtube.com/watch?v=def456"/>
        <author>
          <name>MKBHD</name>
        </author>
        <published>2026-12-24T08:30:00+00:00</published>
        <media:group>
          <media:thumbnail url="https://i.ytimg.com/vi/def456/hqdefault.jpg"/>
          <media:description>Second description.</media:description>
        </media:group>
      </entry>
    </feed>
    """
}
