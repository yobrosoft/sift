import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class FeedSourceFetcherTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testFanOutFetchesEnabledSourcesAndSkipsDisabledAndX() async throws {
        let hn = FeedSource(kind: .hackernews, identifier: "Top", isEnabled: true)
        let yt = FeedSource(kind: .youtube, identifier: "UCBJycsmduvYEL83R_U4JriQ", isEnabled: true)
        let disabled = FeedSource(kind: .hackernews, identifier: "disabled-topic", isEnabled: false)
        let x = FeedSource(kind: .x, identifier: "@openai", isEnabled: true)

        MockURLProtocol.setHandler { request in
            let host = request.url?.host ?? ""
            if host == "hn.algolia.com" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(items.first(where: { $0.name == "tags" })?.value, "front_page")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"hits":[{"title":"HN Story","url":"https://example.com/hn","author":"pg","objectID":"1","created_at_i":10}]}"#.utf8)
                )
            }
            if host == "www.youtube.com" {
                XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/atom+xml"],
                    body: Data(Self.youtubeFeed(title: "YT Video", href: "https://www.youtube.com/watch?v=zzz").utf8)
                )
            }
            XCTFail("unexpected host \(host)")
            return .init(status: 500, headers: [:], body: Data())
        }

        let fetcher = FeedSourceFetcher(session: MockURLProtocol.makeSession())
        let result = try await fetcher.fetchCandidates(from: [hn, disabled, x, yt], limit: 10)

        XCTAssertEqual(result.candidates.map(\.title), ["HN Story", "YT Video"])
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].sourceID, x.id)
        XCTAssertEqual(result.errors[0].error, .unsupportedSource(.x))
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertFalse(MockURLProtocol.recordedRequests.contains { $0.request.url?.absoluteString.contains("disabled-topic") == true })
        XCTAssertFalse(MockURLProtocol.recordedRequests.contains { ($0.request.url?.host ?? "").contains("x.com") })
    }

    func testPartialFailureKeepsHealthyCandidates() async throws {
        let hn = FeedSource(kind: .hackernews, identifier: "Top")
        let yt = FeedSource(kind: .youtube, identifier: "UCBJycsmduvYEL83R_U4JriQ")

        MockURLProtocol.setHandler { request in
            if request.url?.host == "hn.algolia.com" {
                return .init(status: 500, headers: [:], body: Data("fail".utf8))
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.youtubeFeed(title: "Still here", href: "https://www.youtube.com/watch?v=ok").utf8)
            )
        }

        let fetcher = FeedSourceFetcher(session: MockURLProtocol.makeSession())
        let result = try await fetcher.fetchCandidates(from: [hn, yt], limit: 5)
        XCTAssertEqual(result.candidates.map(\.title), ["Still here"])
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].sourceID, hn.id)
        XCTAssertEqual(result.errors[0].error, .httpStatus(500))
    }

    func testDeduplicatesCanonicalURLsPreferringRicherCandidate() async throws {
        let first = FeedSource(kind: .hackernews, identifier: "Top")
        let second = FeedSource(kind: .hackernews, identifier: "swift")

        MockURLProtocol.setHandler { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if items.first(where: { $0.name == "tags" })?.value == "front_page" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"hits":[{"title":"Same","url":"https://Example.com/post/?utm_source=hn","author":"pg","objectID":"1","created_at_i":10}]}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"hits":[{"title":"Same richer","url":"https://example.com/post#comments","author":"ada","story_text":"<p>More detail</p>","objectID":"2","created_at_i":11}]}"#.utf8)
            )
        }

        let fetcher = FeedSourceFetcher(session: MockURLProtocol.makeSession())
        let result = try await fetcher.fetchCandidates(from: [first, second], limit: 5)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates[0].title, "Same richer")
        XCTAssertEqual(result.candidates[0].body, "More detail")
        XCTAssertTrue(result.errors.isEmpty)
    }

    func testInjectedFetchersAreUsedWithoutNetwork() async throws {
        let hnSource = FeedSource(kind: .hackernews, identifier: "Top")
        let ytSource = FeedSource(kind: .youtube, identifier: "@mkbhd")
        let hnPost = CandidatePost(
            platform: .hackernews,
            title: "Injected HN",
            url: URL(string: "https://example.com/injected-hn")!,
            sourceID: hnSource.id
        )
        let ytPost = CandidatePost(
            platform: .youtube,
            title: "Injected YT",
            url: URL(string: "https://www.youtube.com/watch?v=injected")!,
            sourceID: ytSource.id
        )

        let fetcher = FeedSourceFetcher(
            hackerNews: StubFetcher(posts: [hnPost]),
            youtube: StubFetcher(posts: [ytPost])
        )
        let result = try await fetcher.fetchCandidates(from: [hnSource, ytSource], limit: 5)
        XCTAssertEqual(result.candidates.map(\.title), ["Injected HN", "Injected YT"])
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)
    }

    func testCancellationPropagatesInsteadOfRecordingSourceFailures() async {
        let source = FeedSource(kind: .hackernews, identifier: "Top")
        let fetcher = FeedSourceFetcher(
            hackerNews: HangingFetcher(),
            youtube: StubFetcher(posts: [])
        )

        let task = Task {
            try await fetcher.fetchCandidates(from: [source], limit: 5)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected: cancellation must not become a per-source transport failure.
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    private static func youtubeFeed(title: String, href: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>\(title)</title>
            <link rel="alternate" href="\(href)"/>
            <author><name>Chan</name></author>
            <published>2026-12-25T12:00:00+00:00</published>
          </entry>
        </feed>
        """
    }
}

private struct StubFetcher: SourceFetching {
    var posts: [CandidatePost]

    func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        Array(posts.prefix(limit))
    }
}

private struct HangingFetcher: SourceFetching {
    func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return []
    }
}
