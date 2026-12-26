import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class HackerNewsSourceFetcherTests: XCTestCase {
    private var fetcher: HackerNewsSourceFetcher!
    private let sourceID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        fetcher = HackerNewsSourceFetcher(session: MockURLProtocol.makeSession())
    }

    override func tearDown() {
        MockURLProtocol.reset()
        fetcher = nil
        super.tearDown()
    }

    func testFrontpageAndTopQueryFrontPageSearch() async throws {
        for identifier in ["frontpage", " Top ", "FRONT_PAGE"] {
            MockURLProtocol.reset()
            MockURLProtocol.setHandler { request in
                XCTAssertEqual(request.url?.host, "hn.algolia.com")
                XCTAssertEqual(request.url?.path, "/api/v1/search")
                XCTAssertEqual(request.timeoutInterval, SourceFetchLimits.requestTimeout)
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(items.first(where: { $0.name == "tags" })?.value, "front_page")
                XCTAssertEqual(items.first(where: { $0.name == "hitsPerPage" })?.value, "5")
                XCTAssertNil(items.first(where: { $0.name == "query" }))
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.sampleHitsJSON)
            }

            let source = FeedSource(id: sourceID, kind: .hackernews, identifier: identifier)
            let posts = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTAssertEqual(posts.count, 2)
            XCTAssertEqual(posts[0].platform, .hackernews)
            XCTAssertEqual(posts[0].title, "Swift on device")
            XCTAssertEqual(posts[0].url.absoluteString, "https://example.com/swift")
            XCTAssertEqual(posts[0].author, "pg")
            XCTAssertEqual(posts[0].sourceID, sourceID)
            XCTAssertEqual(posts[0].publishedAt, Date(timeIntervalSince1970: 1_735_689_600))
        }
    }

    func testAuthorAndHandleQueriesAreSanitized() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search_by_date")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "tags" })?.value, "story,author_pg")
            XCTAssertNil(items.first(where: { $0.name == "query" }))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.sampleHitsJSON)
        }

        for identifier in ["author:pg", "author: pg", "@pg", " @pg "] {
            let source = FeedSource(id: sourceID, kind: .hackernews, identifier: identifier)
            let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
            XCTAssertEqual(posts.map(\.title), ["Swift on device", "Ask HN: Local models"])
        }
    }

    func testAuthorInjectionIsRejectedWithoutNetworking() async {
        MockURLProtocol.setHandler { _ in
            XCTFail("author injection must not make a network request")
            return .init(status: 500, headers: [:], body: Data())
        }

        let source = FeedSource(kind: .hackernews, identifier: "author:pg,story")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 10)
            XCTFail("expected invalid identifier")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .invalidIdentifier)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)
    }

    func testKeywordQueryUsesSearchByDate() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search_by_date")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "tags" })?.value, "story")
            XCTAssertEqual(items.first(where: { $0.name == "query" })?.value, "Show HN")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.sampleHitsJSON)
        }

        let source = FeedSource(id: sourceID, kind: .hackernews, identifier: "  Show   HN ")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 20)
        XCTAssertEqual(posts.count, 2)
    }

    func testPlusSignsInKeywordQueriesArePercentEncoded() async throws {
        MockURLProtocol.setHandler { request in
            let absolute = request.url?.absoluteString ?? ""
            XCTAssertTrue(absolute.contains("query=C%2B%2B"), "expected %%2B encoding, got \(absolute)")
            XCTAssertFalse(absolute.contains("query=C++"))
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "query" })?.value, "C++")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.sampleHitsJSON)
        }

        let source = FeedSource(id: sourceID, kind: .hackernews, identifier: "C++")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 5)
        XCTAssertEqual(posts.count, 2)
    }

    func testAskHNFallsBackToItemURLAndStripsStoryHTML() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.sampleHitsJSON)
        }

        let source = FeedSource(id: sourceID, kind: .hackernews, identifier: "Top")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 20)
        XCTAssertEqual(posts[1].url.absoluteString, "https://news.ycombinator.com/item?id=424242")
        XCTAssertEqual(posts[1].body, "Hello & welcome to Ask HN.")
        XCTAssertNil(posts[0].body)
    }

    func testUnsafeStoryURLsAreRejected() async throws {
        let json = """
        {"hits":[
          {"title":"JS","url":"javascript:alert(1)","author":"a","objectID":"1","created_at_i":1},
          {"title":"File","url":"file:///tmp/x","author":"a","objectID":"2","created_at_i":1},
          {"title":"Creds","url":"https://user:pass@evil.example/x","author":"a","objectID":"3","created_at_i":1},
          {"title":"Long","url":"https://example.com/\(String(repeating: "a", count: 3_000))","author":"a","objectID":"4","created_at_i":1},
          {"title":"Safe","url":"https://example.com/ok","author":"a","objectID":"5","created_at_i":1}
        ]}
        """.data(using: .utf8)!

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: json)
        }

        let source = FeedSource(id: sourceID, kind: .hackernews, identifier: "Top")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 20)
        XCTAssertEqual(posts.map(\.title), ["Safe"])
        XCTAssertEqual(posts[0].url.absoluteString, "https://example.com/ok")
    }

    func testEmptyTitlesAreSkippedAndLimitIsClamped() async throws {
        MockURLProtocol.setHandler { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "hitsPerPage" })?.value, "1")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"hits":[{"title":"  ","url":"https://example.com/a","objectID":"1"},{"title":"Keep","url":"https://example.com/b","objectID":"2"}]}"#.utf8)
            )
        }

        let source = FeedSource(kind: .hackernews, identifier: "Top")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 0)
        XCTAssertEqual(posts.map(\.title), ["Keep"])
    }

    func testNon2xxAndOversizedResponsesFailCleanly() async {
        MockURLProtocol.setHandler { _ in
            .init(status: 503, headers: [:], body: Data("nope".utf8))
        }
        let source = FeedSource(kind: .hackernews, identifier: "Top")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected HTTP error")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .httpStatus(503))
        } catch {
            XCTFail("unexpected error \(error)")
        }

        MockURLProtocol.setHandler { _ in
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxJSONBytes + 1)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json", "Content-Length": "\(body.count)"],
                body: body
            )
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

    func testOversizedResponseWithoutContentLengthIsRejected() async {
        MockURLProtocol.setHandler { _ in
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxJSONBytes + 1)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: body
            )
        }

        let source = FeedSource(kind: .hackernews, identifier: "Top")
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 5)
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    private static let sampleHitsJSON = Data(
        """
        {
          "hits": [
            {
              "title": "Swift on device",
              "url": "https://example.com/swift",
              "author": "pg",
              "created_at_i": 1735689600,
              "objectID": "111"
            },
            {
              "title": "Ask HN: Local models",
              "url": null,
              "author": "ada",
              "story_text": "<p>Hello &amp; welcome to Ask HN.</p>",
              "created_at_i": 1735689601,
              "objectID": "424242"
            }
          ]
        }
        """.utf8
    )
}
