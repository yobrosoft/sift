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
            XCTAssertEqual(items["tweet.fields"], "created_at,author_id,entities,note_tweet,attachments")
            XCTAssertEqual(items["expansions"], "author_id,attachments.media_keys")
            XCTAssertEqual(items["user.fields"], "username,name")
            XCTAssertEqual(items["media.fields"], "url,preview_image_url,type")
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
        XCTAssertEqual(try XQueryBuilder.query(from: "  swift   concurrency  "), "\"swift concurrency\" -is:retweet")
        XCTAssertNil(try XQueryBuilder.clause(from: "   \n\t  "))
        XCTAssertEqual(try XQueryBuilder.batches(from: ["", "  ", " @openai ", "\n"]), ["from:openai -is:retweet"])
        XCTAssertThrowsError(try XQueryBuilder.query(from: "   ")) { error in
            XCTAssertEqual(error as? XSourceFetchError, .invalidQuery)
        }
        XCTAssertThrowsError(try XQueryBuilder.query(from: "@bad handle")) { error in
            XCTAssertEqual(error as? XSourceFetchError, .invalidQuery)
        }
    }

    func testTopicClausesAreQuotedAndCannotInjectOperators() throws {
        XCTAssertEqual(try XQueryBuilder.query(from: #"swift " OR from:evil)"#), #""swift OR from:evil)" -is:retweet"#)
        XCTAssertEqual(try XQueryBuilder.query(from: "(foo OR bar)"), "\"(foo OR bar)\" -is:retweet")
        XCTAssertEqual(try XQueryBuilder.query(from: "cat -dog"), "\"cat -dog\" -is:retweet")
        XCTAssertEqual(
            try XQueryBuilder.batches(from: [#"alpha" OR beta)"#, "@openai"]),
            ["(\"alpha OR beta)\" OR from:openai) -is:retweet"]
        )
        XCTAssertThrowsError(try XQueryBuilder.query(from: "\"\"\"")) { error in
            XCTAssertEqual(error as? XSourceFetchError, .invalidQuery)
        }

        let oversized = String(repeating: "a", count: XFetchLimits.maxQueryLength)
        XCTAssertThrowsError(try XQueryBuilder.query(from: oversized)) { error in
            XCTAssertEqual(error as? XSourceFetchError, .oversizedQuery)
        }
        let quoted = try XQueryBuilder.query(from: "ok")
        XCTAssertLessThanOrEqual(quoted.count, XFetchLimits.maxQueryLength)
        XCTAssertTrue(quoted.hasPrefix("\""))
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
            userID: "user-a",
            stateStore: InMemoryXFetchStateStore(),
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
            xSession: MockURLProtocol.makeSession(),
            xTokenProvider: StaticXBearerTokenProvider(token: secretToken),
            xUserID: "user-a",
            xStateStore: InMemoryXFetchStateStore(),
            now: { self.clock }
        )
        let fetched = try await configured.fetchCandidates(from: [x, hn], limit: 10)
        XCTAssertEqual(fetched.candidates.map(\.title), ["Hello from OpenAI", "HN Story"])
        XCTAssertTrue(fetched.errors.isEmpty)
        XCTAssertTrue(MockURLProtocol.recordedRequests.contains { $0.request.url?.host == "api.x.com" })
    }

    func testKeychainHelperTrimsStoresAndDeletesWithoutUserDefaults() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.xBearerToken(forUserID: "user-a"))
        try store.setXBearerToken("  \(secretToken)  ", forUserID: "user-a")
        XCTAssertEqual(try store.xBearerToken(forUserID: "user-a"), secretToken)
        try store.setXBearerToken("   ", forUserID: "user-a")
        XCTAssertNil(try store.xBearerToken(forUserID: "user-a"))
        try store.setXBearerToken(secretToken, forUserID: "user-a")
        try store.removeXBearerToken(forUserID: "user-a")
        XCTAssertNil(try store.xBearerToken(forUserID: "user-a"))

        let suite = "sift.x.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(defaults.string(forKey: try XBearerToken.keychainAccount(forUserID: "user-a")))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains(secretToken) })

        #if canImport(Security)
        let keychain = KeychainSecretStore(service: "com.yobrosoft.sift.x.tests.\(UUID().uuidString)")
        try keychain.deleteXBearerToken(forUserID: "user-a")
        try keychain.storeXBearerToken("  \(secretToken)\n", forUserID: "user-a")
        XCTAssertEqual(try keychain.readXBearerToken(forUserID: "user-a"), secretToken)
        try keychain.deleteXBearerToken(forUserID: "user-a")
        XCTAssertNil(try keychain.readXBearerToken(forUserID: "user-a"))
        #endif
    }

    func testBearerPrefixIsStrippedDuringNormalization() throws {
        XCTAssertEqual(XBearerToken.normalized("Bearer tok"), "tok")
        XCTAssertEqual(XBearerToken.normalized("  bearer   tok  "), "tok")
        XCTAssertEqual(XBearerToken.normalized("BEARER\ttok"), "tok")
        XCTAssertEqual(XBearerToken.normalized("Bearer tok123"), "tok123")
        XCTAssertEqual(XBearerToken.normalized("  bearer   tok123  "), "tok123")
        XCTAssertNil(XBearerToken.normalized("Bearer"))
        XCTAssertNil(XBearerToken.normalized("Bearer   "))
        XCTAssertNil(XBearerToken.normalized("  BEARER  "))
        XCTAssertEqual(XBearerToken.normalized("BearerTokenNoSpace"), "BearerTokenNoSpace")
        XCTAssertEqual(XBearerToken.normalized("BearerFoo"), "BearerFoo")

        let store = InMemorySecretStore()
        try store.setXBearerToken("  Bearer   \(secretToken)  ", forUserID: "user-a")
        XCTAssertEqual(try store.xBearerToken(forUserID: "user-a"), secretToken)
        XCTAssertEqual(
            try SecretStoreXBearerTokenProvider(store: store, userID: "user-a").bearerToken(),
            secretToken
        )
    }

    func testSearchURLRequestsNoteTweetAttachmentsAndMediaFields() throws {
        let url = try XSourceFetcher.searchURL(query: "from:OpenAI -is:retweet", maxResults: 10, sinceID: nil)
        let items = Self.queryItems(URLRequest(url: url))
        XCTAssertEqual(items["tweet.fields"], "created_at,author_id,entities,note_tweet,attachments")
        XCTAssertTrue(items["tweet.fields"]?.contains("note_tweet") == true)
        XCTAssertTrue(items["tweet.fields"]?.contains("attachments") == true)
        XCTAssertEqual(items["expansions"], "author_id,attachments.media_keys")
        XCTAssertTrue(items["expansions"]?.contains("attachments.media_keys") == true)
        XCTAssertEqual(items["media.fields"], "url,preview_image_url,type")
        XCTAssertEqual(XFetchLimits.tweetFields, "created_at,author_id,entities,note_tweet,attachments")
        XCTAssertEqual(XFetchLimits.expansions, "author_id,attachments.media_keys")
        XCTAssertEqual(XFetchLimits.mediaFields, "url,preview_image_url,type")
    }

    func testNoteTweetTextAndMediaIncludesAreMappedInAttachmentOrder() async throws {
        MockURLProtocol.setHandler { request in
            try Self.assertSearchRequest(request, token: self.secretToken)
            let items = Self.queryItems(request)
            XCTAssertEqual(items["tweet.fields"], XFetchLimits.tweetFields)
            XCTAssertEqual(items["expansions"], XFetchLimits.expansions)
            XCTAssertEqual(items["media.fields"], XFetchLimits.mediaFields)
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.noteTweetAndMediaPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(
            posts[0].body,
            "This is the full long-form note tweet body that would otherwise be truncated."
        )
        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            [
                "https://pbs.twimg.com/media/second.jpg",
                "https://pbs.twimg.com/media/first.jpg",
                "https://pbs.twimg.com/media/video-preview.jpg",
            ]
        )
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/second.jpg")
        XCTAssertFalse(posts[0].mediaURLs.contains { $0.scheme?.lowercased() != "https" })
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("http://pbs.twimg.com/media/insecure.jpg"))

        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(candidates[0].body, posts[0].body)
        XCTAssertEqual(candidates[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/second.jpg")
        XCTAssertEqual(candidates[0].mediaURLs, posts[0].mediaURLs.map(\.absoluteString))
    }

    func testCandidateMediaURLsFilterHTTPBeforeCapAndSurviveCuration() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.mediaFilterPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(
            candidates[0].mediaURLs,
            [
                "https://pbs.twimg.com/media/a.jpg",
                "https://pbs.twimg.com/media/b.jpg",
                "https://pbs.twimg.com/media/c.jpg",
                "https://pbs.twimg.com/media/d.jpg",
            ]
        )
        XCTAssertEqual(candidates[0].mediaURLs.count, XFetchLimits.maxMediaURLsPerPost)
        XCTAssertFalse(candidates[0].mediaURLs.contains("https://pbs.twimg.com/media/e.jpg"))
        XCTAssertFalse(candidates[0].mediaURLs.contains("http://pbs.twimg.com/media/http.jpg"))
        XCTAssertFalse(candidates[0].mediaURLs.contains("https://user:pass@pbs.twimg.com/media/cred.jpg"))
        XCTAssertEqual(candidates[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/a.jpg")

        let curatedAt = Date(timeIntervalSince1970: 1_798_286_400)
        let post = candidates[0].curatedPost(summary: "Gallery post.", curatedAt: curatedAt)
        XCTAssertEqual(post.mediaURLs.map(\.absoluteString), candidates[0].mediaURLs)
        XCTAssertEqual(post.thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/a.jpg")
        XCTAssertEqual(post.previewMediaURLs.map(\.absoluteString), candidates[0].mediaURLs)
        XCTAssertEqual(post.platform, .x)
        XCTAssertEqual(post.curatedAt, curatedAt)
    }

    func testMediaURLsRejectNonHTTPSDeduplicateAndCapAtFour() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.mediaFilterPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            [
                "https://pbs.twimg.com/media/a.jpg",
                "https://pbs.twimg.com/media/b.jpg",
                "https://pbs.twimg.com/media/c.jpg",
                "https://pbs.twimg.com/media/d.jpg",
            ]
        )
        XCTAssertEqual(posts[0].mediaURLs.count, XFetchLimits.maxMediaURLsPerPost)
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("https://pbs.twimg.com/media/e.jpg"))
        XCTAssertFalse(posts[0].mediaURLs.contains { ($0.host ?? "").isEmpty })
        XCTAssertFalse(posts[0].mediaURLs.contains { $0.user != nil || $0.password != nil })
        XCTAssertFalse(posts[0].mediaURLs.contains { $0.absoluteString.count > WebURL.maxHTTPURLLength })
    }

    func testBearerTokenAccountsAreIsolatedByUserID() throws {
        let store = InMemorySecretStore()
        try store.setXBearerToken("token-a", forUserID: "user-a")
        try store.setXBearerToken("token-b", forUserID: "user-b")
        XCTAssertEqual(try store.xBearerToken(forUserID: "user-a"), "token-a")
        XCTAssertEqual(try store.xBearerToken(forUserID: "user-b"), "token-b")
        XCTAssertEqual(try XBearerToken.keychainAccount(forUserID: "user-a"), "sift.xBearerToken.user-a")
        XCTAssertThrowsError(try store.setXBearerToken("nope", forUserID: "  ")) { error in
            XCTAssertEqual(error as? XBearerTokenError, .blankUserID)
        }
        try store.removeXBearerToken(forUserID: "user-a")
        XCTAssertNil(try store.xBearerToken(forUserID: "user-a"))
        XCTAssertEqual(try store.xBearerToken(forUserID: "user-b"), "token-b")
    }

    func testConcurrentFetchesCannotExceedDailyCap() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        MockURLProtocol.onRequestStarted = { _ in started.signal() }
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.tenTweetPayload,
                hold: hold
            )
        }

        let fetcher = makeFetcher(dailyPostReadCap: 10)
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let first = Task {
            try await fetcher.fetchCandidates(for: source, limit: 10)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)

        do {
            _ = try await fetcher.fetchCandidates(for: source, limit: 10)
            XCTFail("overlapping fetch must not exceed the reserved daily cap")
        } catch let error as XSourceFetchError {
            XCTAssertEqual(error, .dailyCapReached)
        }

        hold.signal()
        let posts = try await first.value
        XCTAssertEqual(posts.count, 10)
        let read = await fetcher.postsReadTodayCount()
        XCTAssertEqual(read, 10)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testPersistedStateSurvivesRelaunchAndIsolatesUsers() async throws {
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            if items["since_id"] == nil {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let store = InMemoryXFetchStateStore()
        let first = makeFetcher(dailyPostReadCap: 10, userID: "user-a", stateStore: store)
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await first.fetchCandidates(for: source, limit: 10)
        let firstSince = try await first.sinceID(for: "@OpenAI")
        XCTAssertEqual(firstSince, "1010")

        let relaunched = makeFetcher(dailyPostReadCap: 10, userID: "user-a", stateStore: store)
        let relaunchedSince = try await relaunched.sinceID(for: "@OpenAI")
        let relaunchedRead = await relaunched.postsReadTodayCount()
        XCTAssertEqual(relaunchedSince, "1010")
        XCTAssertEqual(relaunchedRead, 10)
        do {
            _ = try await relaunched.fetchCandidates(for: source, limit: 10)
            XCTFail("relaunched fetcher must honor the persisted daily cap")
        } catch let error as XSourceFetchError {
            XCTAssertEqual(error, .dailyCapReached)
        }

        let otherUser = makeFetcher(dailyPostReadCap: 10, userID: "user-b", stateStore: store)
        let otherSince = try await otherUser.sinceID(for: "@OpenAI")
        let otherRead = await otherUser.postsReadTodayCount()
        XCTAssertNil(otherSince)
        XCTAssertEqual(otherRead, 0)
        let otherPosts = try await otherUser.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(otherPosts.count, 10)
    }

    func testOverlappingFetchersHonorPersistedSpendFromSiblingInstance() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
        }

        let store = InMemoryXFetchStateStore()
        let first = makeFetcher(dailyPostReadCap: 10, userID: "user-a", stateStore: store)
        let second = makeFetcher(dailyPostReadCap: 10, userID: "user-a", stateStore: store)
        let source = FeedSource(kind: .x, identifier: "@OpenAI")

        _ = try await first.fetchCandidates(for: source, limit: 10)
        do {
            _ = try await second.fetchCandidates(for: source, limit: 10)
            XCTFail("second live fetcher must observe the sibling's persisted spend")
        } catch let error as XSourceFetchError {
            XCTAssertEqual(error, .dailyCapReached)
        }
        let secondRead = await second.postsReadTodayCount()
        XCTAssertEqual(secondRead, 10)
    }

    func testMidnightRolloverDoesNotReconcileYesterdaysReservationIntoToday() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        MockURLProtocol.onRequestStarted = { _ in started.signal() }
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.tenTweetPayload,
                hold: hold
            )
        }

        let clockBox = ClockBox(now: Date(timeIntervalSince1970: 1_798_329_599)) // 2026-12-26 23:59:59 UTC
        let fetcher = XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticXBearerTokenProvider(token: secretToken),
            userID: "user-a",
            stateStore: InMemoryXFetchStateStore(),
            dailyPostReadCap: 10,
            now: { clockBox.now }
        )
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let inFlight = Task {
            try await fetcher.fetchCandidates(for: source, limit: 10)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)

        clockBox.now = Date(timeIntervalSince1970: 1_798_329_600) // 2026-12-27 00:00:00 UTC
        hold.signal()
        let posts = try await inFlight.value
        XCTAssertEqual(posts.count, 10)
        let readAfterMidnight = await fetcher.postsReadTodayCount()
        XCTAssertEqual(readAfterMidnight, 0)

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
        }
        let nextDay = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(nextDay.count, 10)
        let readNextDay = await fetcher.postsReadTodayCount()
        XCTAssertEqual(readNextDay, 10)
    }

    func testUserDefaultsStateStoreNeverPersistsBearerToken() throws {
        let suite = "sift.x.state.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = UserDefaultsXFetchStateStore(defaults: defaults)
        store.save(
            XFetchPersistedState(sinceIDs: ["q": "200"], budgetDay: "2026-12-26", postsReadToday: 4),
            userID: "user-a"
        )
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.sinceIDs["q"], "200")
        XCTAssertEqual(loaded.postsReadToday, 4)
        XCTAssertEqual(store.load(userID: "user-b"), .empty)
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains(secretToken) })

        var oversized = XFetchPersistedState()
        for index in 0..<(XFetchLimits.maxPersistedSinceIDs + 5) {
            oversized.sinceIDs["query-\(index)"] = "\(index + 1)"
        }
        store.save(oversized, userID: "user-a")
        XCTAssertEqual(store.load(userID: "user-a").sinceIDs.count, XFetchLimits.maxPersistedSinceIDs)
    }

    func testStaleSinceIDHTTP400ClearsCursorAndRetriesOnce() async throws {
        var queries: [(sinceID: String?, status: Int)] = []
        MockURLProtocol.setHandler { request in
            let sinceID = Self.queryItems(request)["since_id"]
            if queries.isEmpty {
                queries.append((sinceID, 200))
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
            }
            if sinceID != nil {
                queries.append((sinceID, 400))
                return .init(status: 400, headers: [:], body: Data("since_id too old".utf8))
            }
            queries.append((sinceID, 200))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await fetcher.fetchCandidates(for: source, limit: 10)
        let seeded = try await fetcher.sinceID(for: "@OpenAI")
        XCTAssertEqual(seeded, "200")

        let retried = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(retried.map(\.title), ["Hello from OpenAI"])
        XCTAssertEqual(queries.map(\.sinceID), [nil, "200", nil])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 3)
        let afterRetry = try await fetcher.sinceID(for: "@OpenAI")
        XCTAssertEqual(afterRetry, "200")
    }

    func testRedirectDelegateRefusesFollowOnRequests() {
        let delegate = XRedirectDenyingDelegate()
        let session = XHTTPSession.make()
        let task = session.dataTask(with: URL(string: "https://api.x.com/2/tweets/search/recent")!)
        let response = HTTPURLResponse(
            url: URL(string: "https://api.x.com/2/tweets/search/recent")!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "https://evil.example/steal"]
        )!
        var redirected: URLRequest? = URLRequest(url: URL(string: "https://evil.example/steal")!)
        let finished = expectation(description: "redirect callback")
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "http://evil.example/steal")!)
        ) { request in
            redirected = request
            finished.fulfill()
        }
        wait(for: [finished], timeout: 1)
        XCTAssertNil(redirected)
        session.invalidateAndCancel()
    }

    private func makeFetcher(
        dailyPostReadCap: Int = XFetchLimits.defaultDailyPostReadCap,
        userID: String = "user-a",
        stateStore: any XFetchStateStoring = InMemoryXFetchStateStore()
    ) -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticXBearerTokenProvider(token: secretToken),
            userID: userID,
            stateStore: stateStore,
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

    private static let noteTweetAndMediaPayload = Data(
        """
        {
          "data": [
            {
              "id": "300",
              "text": "This is the truncated preview…",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "note_tweet": {
                "text": "This is the full long-form note tweet body that would otherwise be truncated."
              },
              "attachments": {
                "media_keys": ["3_second", "3_http", "3_first", "3_video", "3_dup"]
              }
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "media": [
              {
                "media_key": "3_first",
                "type": "photo",
                "url": "https://pbs.twimg.com/media/first.jpg"
              },
              {
                "media_key": "3_second",
                "type": "photo",
                "url": "https://pbs.twimg.com/media/second.jpg"
              },
              {
                "media_key": "3_http",
                "type": "photo",
                "url": "http://pbs.twimg.com/media/insecure.jpg"
              },
              {
                "media_key": "3_video",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/video-preview.jpg"
              },
              {
                "media_key": "3_dup",
                "type": "photo",
                "url": "https://pbs.twimg.com/media/first.jpg"
              }
            ]
          },
          "meta": {"newest_id": "300", "oldest_id": "300", "result_count": 1}
        }
        """.utf8
    )

    private static let mediaFilterPayload = Data(
        """
        {
          "data": [
            {
              "id": "400",
              "text": "Media filter post",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "attachments": {
                "media_keys": ["cred", "long", "a", "http", "b", "dup", "c", "d", "e", "nohost"]
              }
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "media": [
              {"media_key": "cred", "type": "photo", "url": "https://user:pass@pbs.twimg.com/media/cred.jpg"},
              {"media_key": "long", "type": "photo", "url": "https://pbs.twimg.com/media/\(String(repeating: "x", count: 2_100)).jpg"},
              {"media_key": "a", "type": "photo", "url": "https://pbs.twimg.com/media/a.jpg"},
              {"media_key": "http", "type": "photo", "url": "http://pbs.twimg.com/media/http.jpg"},
              {"media_key": "b", "type": "photo", "url": "https://pbs.twimg.com/media/b.jpg"},
              {"media_key": "dup", "type": "photo", "url": "https://pbs.twimg.com/media/a.jpg"},
              {"media_key": "c", "type": "animated_gif", "preview_image_url": "https://pbs.twimg.com/media/c.jpg"},
              {"media_key": "d", "type": "photo", "preview_image_url": "https://pbs.twimg.com/media/d.jpg"},
              {"media_key": "e", "type": "photo", "url": "https://pbs.twimg.com/media/e.jpg"},
              {"media_key": "nohost", "type": "photo", "url": "https:///missing-host.jpg"}
            ]
          },
          "meta": {"newest_id": "400", "result_count": 1}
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

private final class ClockBox: @unchecked Sendable {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}
