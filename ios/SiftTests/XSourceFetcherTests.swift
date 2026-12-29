import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class XSourceFetcherTests: XCTestCase {
    private let sourceID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!
    private let secretToken = "SUPER_SECRET_X_BEARER_TOKEN_xyz"
    private var clock = Date(timeIntervalSince1970: 1_798_243_200) // 2026-12-26 00:00:00 UTC

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        clock = Date(timeIntervalSince1970: 1_798_243_200)
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testHandleMapsToFromQueryAndAppendsRetweetFilter() async throws {
        MockURLProtocol.setHandler { request in
            try Self.assertSearchRequest(request, token: self.secretToken)
            let items = Self.queryItems(request)
            XCTAssertEqual(items["query"], "from:OpenAI -is:retweet")
            XCTAssertEqual(items["max_results"], "10")
            XCTAssertEqual(items["tweet.fields"], "created_at,author_id,entities")
            XCTAssertEqual(items["expansions"], "author_id")
            XCTAssertEqual(items["user.fields"], "username,name")
            XCTAssertNil(items["since_id"])
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "  @OpenAI  ")
        let posts = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts[0].platform, .x)
        XCTAssertEqual(posts[0].title, "Hello from OpenAI")
        XCTAssertEqual(posts[0].author, "OpenAI")
        XCTAssertEqual(posts[0].url.absoluteString, "https://x.com/OpenAI/status/200")
        XCTAssertEqual(posts[0].sourceID, sourceID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testTopicQueryTrimsWhitespaceAndSkipsEmptyInputs() throws {
        XCTAssertEqual(try XQueryBuilder.query(from: "  swift   concurrency  "), "swift concurrency -is:retweet")
        XCTAssertNil(try XQueryBuilder.clause(from: "   \n\t  "))
        XCTAssertEqual(try XQueryBuilder.batches(from: ["", "  ", " @openai ", "\n"]), ["from:openai -is:retweet"])
        XCTAssertThrowsError(try XQueryBuilder.query(from: "   ")) { error in
            XCTAssertEqual(error as? XSourceFetchError, .invalidQuery)
        }
        XCTAssertThrowsError(try XQueryBuilder.query(from: "@bad handle")) { error in
            XCTAssertEqual(error as? XSourceFetchError, .invalidQuery)
        }
    }

    func testQueryBatchingRespects512CharacterLimitAndFanOutBound() throws {
        let handles = (1...40).map { "@user\($0)" }
        let batches = try XQueryBuilder.batches(from: handles)
        XCTAssertGreaterThan(batches.count, 1)
        XCTAssertLessThanOrEqual(batches.count, XFetchLimits.maxBatchCount)
        for batch in batches {
            XCTAssertLessThanOrEqual(batch.count, XFetchLimits.maxQueryLength)
            XCTAssertTrue(batch.hasSuffix(" -is:retweet"))
            XCTAssertTrue(batch.contains(" OR ") || batch.hasPrefix("from:"))
            if batch.contains(" OR ") {
                XCTAssertTrue(batch.hasPrefix("("))
            }
        }

        let oversized = String(repeating: "a", count: XFetchLimits.maxQueryLength)
        XCTAssertThrowsError(try XQueryBuilder.query(from: oversized)) { error in
            XCTAssertEqual(error as? XSourceFetchError, .oversizedQuery)
        }

        let tooMany = (1...400).map { "@u\($0)" }
        XCTAssertThrowsError(try XQueryBuilder.batches(from: tooMany)) { error in
            XCTAssertEqual(error as? XSourceFetchError, .batchLimitExceeded)
        }
    }

    func testSinceIDAdvancesAcrossRepeatedFetches() async throws {
        var seenSinceIDs: [String?] = []
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            seenSinceIDs.append(items["since_id"])
            if items["since_id"] == nil {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
            }
            XCTAssertEqual(items["since_id"], "200")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"meta":{"result_count":0}}"#.utf8)
            )
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let first = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(first.map(\.title), ["Hello from OpenAI"])
        let stored = try await fetcher.sinceID(for: "@OpenAI")
        XCTAssertEqual(stored, "200")

        let second = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(seenSinceIDs, [nil, "200"])
        let storedAfter = try await fetcher.sinceID(for: "@OpenAI")
        XCTAssertEqual(storedAfter, "200")
    }

    func testMaxResultsDefaultsToTenAndCapsToAPIBounds() async throws {
        var seen: [String] = []
        MockURLProtocol.setHandler { request in
            seen.append(Self.queryItems(request)["max_results"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 0)
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 3)
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 250)
        XCTAssertEqual(seen, ["10", "10", "100"])
        XCTAssertEqual(XFetchLimits.clampedMaxResults(0), 10)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(3), 10)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(250), 100)
    }

    func testDailyPostReadCapAndUTCRollover() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
        }

        let fetcher = makeFetcher(dailyPostReadCap: 10)
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let first = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(first.count, 10)
        let readAfterFirst = await fetcher.postsReadTodayCount()
        XCTAssertEqual(readAfterFirst, 10)

        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 10)
            XCTFail("expected daily cap")
        } catch let error as XSourceFetchError {
            XCTAssertEqual(error, .dailyCapReached)
            XCTAssertFalse(error.localizedDescription.contains(secretToken))
        }

        clock = clock.addingTimeInterval(24 * 60 * 60)
        let afterRollover = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(afterRollover.count, 10)
        let readAfterRollover = await fetcher.postsReadTodayCount()
        XCTAssertEqual(readAfterRollover, 10)
    }

    func testTypedErrorsForMissingTokenAuthAndRateLimit() async {
        MockURLProtocol.setHandler { _ in
            XCTFail("missing token must not make a network request")
            return .init(status: 500, headers: [:], body: Data())
        }

        let missing = XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticXBearerTokenProvider(token: "   "),
            now: { self.clock }
        )
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        await assertXError(missing, source: source, expected: .missingToken)

        MockURLProtocol.setHandler { _ in
            .init(status: 401, headers: [:], body: Data("nope \(self.secretToken)".utf8))
        }
        await assertXError(makeFetcher(), source: source, expected: .unauthorized)

        MockURLProtocol.setHandler { _ in
            .init(status: 403, headers: [:], body: Data())
        }
        await assertXError(makeFetcher(), source: source, expected: .forbidden)

        MockURLProtocol.setHandler { _ in
            .init(status: 429, headers: [:], body: Data())
        }
        await assertXError(makeFetcher(), source: source, expected: .rateLimited)
    }

    func testBearerTokenNeverLeaksIntoErrorsOrPosts() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(self.secretToken)")
            XCTAssertFalse(request.url?.absoluteString.contains(self.secretToken) == true)
            return .init(status: 401, headers: [:], body: Data("denied \(self.secretToken)".utf8))
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        do {
            _ = try await fetcher.fetchPosts(for: source, limit: 10)
            XCTFail("expected unauthorized")
        } catch {
            assertDoesNotLeakToken(error)
        }

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 1)
        for post in posts {
            XCTAssertFalse(post.summary.contains(secretToken))
            XCTAssertFalse((post.body ?? "").contains(secretToken))
            XCTAssertFalse(post.authorName.contains(secretToken))
            XCTAssertFalse(post.authorHandle.contains(secretToken))
            XCTAssertFalse(post.url.absoluteString.contains(secretToken))
        }
    }

    func testAuthorExpansionAndFallbackWhenMetadataMissing() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.expansionAndFallbackPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "swift")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].authorName, "Ada Lovelace")
        XCTAssertEqual(posts[0].authorHandle, "@ada")
        XCTAssertEqual(posts[0].url.absoluteString, "https://x.com/ada/status/11")
        XCTAssertEqual(posts[1].authorName, "X")
        XCTAssertEqual(posts[1].authorHandle, "")
        XCTAssertEqual(posts[1].url.absoluteString, "https://x.com/i/status/12")

        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(candidates[0].author, "Ada Lovelace")
        XCTAssertNil(candidates[1].author)
    }

    func testFeedSourceFetcherDispatchesXOnlyWhenConfigured() async throws {
        let hn = FeedSource(kind: .hackernews, identifier: "Top")
        let x = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")

        MockURLProtocol.setHandler { request in
            let host = request.url?.host ?? ""
            if host == "hn.algolia.com" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"hits":[{"title":"HN Story","url":"https://example.com/hn","author":"pg","objectID":"1","created_at_i":10}]}"#.utf8)
                )
            }
            XCTFail("unconfigured X sources must not hit the network")
            return .init(status: 500, headers: [:], body: Data())
        }

        let unconfigured = FeedSourceFetcher(session: MockURLProtocol.makeSession())
        let skipped = try await unconfigured.fetchCandidates(from: [x, hn], limit: 10)
        XCTAssertEqual(skipped.candidates.map(\.title), ["HN Story"])
        XCTAssertEqual(skipped.errors.count, 1)
        XCTAssertEqual(skipped.errors[0].error, .unsupportedSource(.x))
        XCTAssertFalse(MockURLProtocol.recordedRequests.contains { ($0.request.url?.host ?? "").contains("x.com") })

        MockURLProtocol.reset()
        MockURLProtocol.setHandler { request in
            let host = request.url?.host ?? ""
            if host == "api.x.com" {
                try Self.assertSearchRequest(request, token: self.secretToken)
                XCTAssertEqual(Self.queryItems(request)["query"], "from:OpenAI -is:retweet")
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
            }
            if host == "hn.algolia.com" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"hits":[{"title":"HN Story","url":"https://example.com/hn","author":"pg","objectID":"1","created_at_i":10}]}"#.utf8)
                )
            }
            XCTFail("unexpected host \(host)")
            return .init(status: 500, headers: [:], body: Data())
        }

        let configured = FeedSourceFetcher(
            session: MockURLProtocol.makeSession(),
            xTokenProvider: StaticXBearerTokenProvider(token: secretToken),
            now: { self.clock }
        )
        let fetched = try await configured.fetchCandidates(from: [x, hn], limit: 10)
        XCTAssertEqual(fetched.candidates.map(\.title), ["Hello from OpenAI", "HN Story"])
        XCTAssertTrue(fetched.errors.isEmpty)
        XCTAssertTrue(MockURLProtocol.recordedRequests.contains { $0.request.url?.host == "api.x.com" })
    }

    func testKeychainHelperTrimsStoresAndDeletesWithoutUserDefaults() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.xBearerToken())
        try store.setXBearerToken("  \(secretToken)  ")
        XCTAssertEqual(try store.xBearerToken(), secretToken)
        try store.setXBearerToken("   ")
        XCTAssertNil(try store.xBearerToken())
        try store.setXBearerToken(secretToken)
        try store.removeXBearerToken()
        XCTAssertNil(try store.xBearerToken())

        let suite = "sift.x.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(defaults.string(forKey: XBearerToken.keychainAccount))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains(secretToken) })

        #if canImport(Security)
        let keychain = KeychainSecretStore(service: "com.yobrosoft.sift.x.tests.\(UUID().uuidString)")
        try keychain.deleteXBearerToken()
        try keychain.storeXBearerToken("  \(secretToken)\n")
        XCTAssertEqual(try keychain.readXBearerToken(), secretToken)
        try keychain.deleteXBearerToken()
        XCTAssertNil(try keychain.readXBearerToken())
        #endif
    }

    private func makeFetcher(dailyPostReadCap: Int = XFetchLimits.defaultDailyPostReadCap) -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticXBearerTokenProvider(token: secretToken),
            dailyPostReadCap: dailyPostReadCap,
            now: { self.clock }
        )
    }

    private func assertXError(
        _ fetcher: XSourceFetcher,
        source: FeedSource,
        expected: XSourceFetchError
    ) async {
        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 10)
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? XSourceFetchError, expected)
            assertDoesNotLeakToken(error)
        }
    }

    private func assertDoesNotLeakToken(_ error: Error) {
        let descriptions = [
            error.localizedDescription,
            String(describing: error),
            (error as? LocalizedError)?.errorDescription ?? "",
            (error as? XSourceFetchError)?.asSourceFetchError.localizedDescription ?? "",
        ]
        for text in descriptions {
            XCTAssertFalse(text.contains(secretToken), "token leaked in \(text)")
        }
    }

    private static func assertSearchRequest(_ request: URLRequest, token: String) throws {
        XCTAssertEqual(request.url?.host, "api.x.com")
        XCTAssertEqual(request.url?.path, "/2/tweets/search/recent")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(request.timeoutInterval, SourceFetchLimits.requestTimeout)
        XCTAssertFalse(request.url?.absoluteString.contains(token) == true)
    }

    private static func queryItems(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var values: [String: String] = [:]
        for item in items {
            values[item.name] = item.value
        }
        return values
    }

    private static let samplePayload = Data(
        """
        {
          "data": [
            {
              "id": "200",
              "text": "Hello from OpenAI",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42"
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ]
          },
          "meta": {"newest_id": "200", "oldest_id": "200", "result_count": 1}
        }
        """.utf8
    )

    private static let expansionAndFallbackPayload = Data(
        """
        {
          "data": [
            {
              "id": "11",
              "text": "Notes on Swift",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "7"
            },
            {
              "id": "12",
              "text": "Author metadata missing",
              "created_at": "2026-12-25T13:00:00.000Z",
              "author_id": "404"
            }
          ],
          "includes": {
            "users": [
              {"id": "7", "username": "ada", "name": "Ada Lovelace"}
            ]
          },
          "meta": {"newest_id": "12", "result_count": 2}
        }
        """.utf8
    )

    private static var tenTweetPayload: Data {
        let tweets = (1...10).map { index in
            """
            {"id":"\(1000 + index)","text":"Post \(index)","created_at":"2026-12-25T12:00:00.000Z","author_id":"42"}
            """
        }.joined(separator: ",")
        return Data(
            """
            {
              "data": [\(tweets)],
              "includes": {"users":[{"id":"42","username":"OpenAI","name":"OpenAI"}]},
              "meta": {"newest_id":"1010","result_count":10}
            }
            """.utf8
        )
    }
}

private struct StaticXBearerTokenProvider: XBearerTokenProviding {
    var token: String?

    func bearerToken() throws -> String? {
        token
    }
}
