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
            XCTAssertEqual(items["max_results"], "15")
            XCTAssertEqual(items["tweet.fields"], "created_at,author_id,entities,note_tweet,attachments,referenced_tweets")
            XCTAssertEqual(items["expansions"], "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id")
            XCTAssertEqual(items["user.fields"], "username,name")
            XCTAssertEqual(items["media.fields"], "url,preview_image_url,type,variants")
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
        XCTAssertEqual(posts[0].authorHandle, "@OpenAI")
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

        let many = (1...400).map { "@u\($0)" }
        let manyBatches = try XQueryBuilder.batches(from: many)
        XCTAssertGreaterThan(manyBatches.count, XFetchLimits.maxBatchCount)
        XCTAssertLessThanOrEqual(manyBatches.count, XFetchLimits.maxPackedBatchCount)
        for batch in manyBatches {
            XCTAssertLessThanOrEqual(batch.count, XFetchLimits.maxQueryLength)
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

    func testMaxResultsDefaultsToFifteenAndCapsToAPIBounds() async throws {
        var seen: [String] = []
        MockURLProtocol.setHandler { request in
            seen.append(Self.queryItems(request)["max_results"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 0)
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 3)
        _ = try await makeFetcher().fetchCandidates(for: source, limit: 250)
        XCTAssertEqual(seen, ["15", "15", "15"])
        XCTAssertEqual(XFetchLimits.clampedMaxResults(0), 15)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(3), 10)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(250), 100)
    }

    func testRepeatedFetchesContinueAfterTenPosts() async throws {
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            if items["since_id"] == nil {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.tenTweetPayload
            )
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let first = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(first.count, 10)
        let second = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(second.count, 10)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertEqual(XFetchLimits.maxQueryLength, 512)
        XCTAssertEqual(XFetchLimits.maxBatchCount, 8)
        XCTAssertEqual(XFetchLimits.maxBatchesPerRefresh, 4)
        XCTAssertEqual(XFetchLimits.minMaxResults, 10)
        XCTAssertEqual(XFetchLimits.maxMaxResults, 100)
        XCTAssertEqual(XFetchLimits.multiSourceMaxResults, 15)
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
        XCTAssertEqual(candidates[0].authorHandle, "@ada")
        XCTAssertNil(candidates[1].author)
        XCTAssertEqual(candidates[1].authorHandle, "")

        let curatedAt = Date(timeIntervalSince1970: 1_798_286_400)
        let curated = candidates[0].curatedPost(summary: "Ada posted.", curatedAt: curatedAt)
        XCTAssertEqual(curated.authorName, "Ada Lovelace")
        XCTAssertEqual(curated.authorHandle, "@ada")
        XCTAssertEqual(curated.formattedAuthorHandle, "@ada")

        let missingAuthor = candidates[1].curatedPost(summary: "Unknown author.", curatedAt: curatedAt)
        XCTAssertEqual(missingAuthor.authorHandle, "")
        XCTAssertEqual(missingAuthor.formattedAuthorHandle, "")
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
        XCTAssertEqual(items["tweet.fields"], "created_at,author_id,entities,note_tweet,attachments,referenced_tweets")
        XCTAssertTrue(items["tweet.fields"]?.contains("note_tweet") == true)
        XCTAssertTrue(items["tweet.fields"]?.contains("attachments") == true)
        XCTAssertTrue(items["tweet.fields"]?.contains("referenced_tweets") == true)
        XCTAssertEqual(items["expansions"], "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id")
        XCTAssertTrue(items["expansions"]?.contains("attachments.media_keys") == true)
        XCTAssertTrue(items["expansions"]?.contains("referenced_tweets.id") == true)
        XCTAssertTrue(items["expansions"]?.contains("referenced_tweets.id.attachments.media_keys") == true)
        XCTAssertTrue(items["expansions"]?.contains("referenced_tweets.id.author_id") == true)
        XCTAssertEqual(items["media.fields"], "url,preview_image_url,type,variants")
        XCTAssertEqual(XFetchLimits.tweetFields, "created_at,author_id,entities,note_tweet,attachments,referenced_tweets")
        XCTAssertEqual(XFetchLimits.expansions, "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id")
        XCTAssertEqual(XFetchLimits.mediaFields, "url,preview_image_url,type,variants")
        XCTAssertTrue(XFetchLimits.mediaFields.contains("variants"))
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

    func testPersistedStateSurvivesRelaunchAndIsolatesUsers() async throws {
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            if items["since_id"] == nil {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.tenTweetPayload)
            }
            XCTAssertEqual(items["since_id"], "1010")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let store = InMemoryXFetchStateStore()
        let first = makeFetcher(userID: "user-a", stateStore: store)
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await first.fetchCandidates(for: source, limit: 10)
        let firstSince = try await first.sinceID(for: "@OpenAI")
        XCTAssertEqual(firstSince, "1010")

        let relaunched = makeFetcher(userID: "user-a", stateStore: store)
        let relaunchedSince = try await relaunched.sinceID(for: "@OpenAI")
        XCTAssertEqual(relaunchedSince, "1010")
        let relaunchedPosts = try await relaunched.fetchCandidates(for: source, limit: 10)
        XCTAssertTrue(relaunchedPosts.isEmpty)

        let otherUser = makeFetcher(userID: "user-b", stateStore: store)
        let otherSince = try await otherUser.sinceID(for: "@OpenAI")
        XCTAssertNil(otherSince)
        let otherPosts = try await otherUser.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(otherPosts.count, 10)
    }

    func testLegacyPersistedStateJSONDecodesIgnoringBudgetKeys() throws {
        let json = Data(
            """
            {"sinceIDs":{"from:openai -is:retweet":"99"},"postsReadToday":3,"budgetDay":"2026-12-29"}
            """.utf8
        )
        let decoded = try JSONDecoder().decode(XFetchPersistedState.self, from: json)
        XCTAssertEqual(decoded.sinceIDs["from:openai -is:retweet"], "99")
        XCTAssertEqual(decoded, XFetchPersistedState(sinceIDs: ["from:openai -is:retweet": "99"]))

        let suite = "sift.x.legacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = try XCTUnwrap(UserDefaultsXFetchStateStore.storageKey(forUserID: "user-a"))
        defaults.set(json, forKey: key)

        let store = UserDefaultsXFetchStateStore(defaults: defaults)
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.sinceIDs["from:openai -is:retweet"], "99")
        XCTAssertEqual(loaded, decoded)
    }

    func testUserDefaultsStateStoreNeverPersistsBearerToken() throws {
        let suite = "sift.x.state.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = UserDefaultsXFetchStateStore(defaults: defaults)
        store.save(
            XFetchPersistedState(sinceIDs: ["q": "200"]),
            userID: "user-a"
        )
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.sinceIDs["q"], "200")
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

    func testQueryBuilderRequestsVideoVariantsQuotedTweetsAndMediaExpansions() throws {
        XCTAssertTrue(XFetchLimits.mediaFields.split(separator: ",").contains("variants"))
        XCTAssertTrue(XFetchLimits.tweetFields.split(separator: ",").contains("referenced_tweets"))
        XCTAssertTrue(XFetchLimits.expansions.contains("referenced_tweets.id"))
        XCTAssertTrue(XFetchLimits.expansions.contains("referenced_tweets.id.attachments.media_keys"))
        XCTAssertTrue(XFetchLimits.expansions.contains("referenced_tweets.id.author_id"))

        let url = try XSourceFetcher.searchURL(query: "from:OpenAI -is:retweet", maxResults: 10, sinceID: nil)
        let items = Self.queryItems(URLRequest(url: url))
        XCTAssertEqual(items["media.fields"], XFetchLimits.mediaFields)
        XCTAssertEqual(items["tweet.fields"], XFetchLimits.tweetFields)
        XCTAssertEqual(items["expansions"], XFetchLimits.expansions)
    }

    func testVideoAndAnimatedGIFVariantsPreferHTTPSMP4AndKeepPreviewThumbnail() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.videoVariantsPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 3)

        let videoURL = "https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/720x1280/abc.mp4?tag=12"
        XCTAssertEqual(posts[0].mediaURLs.map(\.absoluteString), [videoURL])
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/video-preview.jpg")
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("https://video.twimg.com/high.mp4"))
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("http://video.twimg.com/insecure.mp4"))
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("https://video.twimg.com/playlist.m3u8"))

        let classified = MediaClassifier.classify(posts[0])
        XCTAssertEqual(classified.directVideoURL?.absoluteString, videoURL)
        XCTAssertEqual(classified.posterURL?.absoluteString, "https://pbs.twimg.com/media/video-preview.jpg")
        XCTAssertTrue(classified.imageURLs.isEmpty)
        XCTAssertTrue(MediaClassifier.isDirectVideoURL(videoURL))

        XCTAssertEqual(
            posts[1].mediaURLs.map(\.absoluteString),
            ["https://video.twimg.com/tweet_video/gif.mp4"]
        )
        XCTAssertEqual(posts[1].thumbnailURL?.absoluteString, "https://pbs.twimg.com/tweet_video_thumb/gif.jpg")
        XCTAssertEqual(
            MediaClassifier.classify(posts[1]).directVideoURL?.absoluteString,
            "https://video.twimg.com/tweet_video/gif.mp4"
        )

        XCTAssertEqual(
            posts[2].mediaURLs.map(\.absoluteString),
            ["https://pbs.twimg.com/media/fallback-preview.jpg"]
        )
        XCTAssertEqual(posts[2].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/fallback-preview.jpg")
        XCTAssertNil(MediaClassifier.classify(posts[2]).directVideoURL)

        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(candidates[0].mediaURLs, [videoURL])
        XCTAssertEqual(candidates[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/video-preview.jpg")
        let curated = candidates[0].curatedPost(summary: "Playable video.", curatedAt: clock)
        XCTAssertEqual(curated.mediaURLs.map(\.absoluteString), [videoURL])
        XCTAssertEqual(curated.thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/video-preview.jpg")
        XCTAssertEqual(MediaClassifier.classify(curated).posterURL, curated.thumbnailURL)
    }

    func testVideoVariantSelectionUsesMobileBitrateCapAndLowestAboveCap() {
        let underCap = XMedia(
            mediaKey: "under",
            type: "video",
            url: nil,
            previewImageURL: nil,
            variants: [
                XMediaVariant(bitRate: 832_000, contentType: "video/mp4", url: "https://video.twimg.com/low.mp4"),
                XMediaVariant(bitRate: 2_176_000, contentType: "video/mp4", url: "https://video.twimg.com/mid.mp4"),
                XMediaVariant(bitRate: 2_500_000, contentType: "video/mp4", url: "https://video.twimg.com/cap.mp4"),
                XMediaVariant(bitRate: 8_000_000, contentType: "video/mp4", url: "https://video.twimg.com/high.mp4"),
                XMediaVariant(bitRate: nil, contentType: "application/x-mpegURL", url: "https://video.twimg.com/playlist.m3u8"),
            ]
        )
        XCTAssertEqual(
            XSourceFetcher.selectedPlayableVideoURL(for: underCap)?.absoluteString,
            "https://video.twimg.com/cap.mp4"
        )

        let aboveCap = XMedia(
            mediaKey: "above",
            type: "video",
            url: nil,
            previewImageURL: nil,
            variants: [
                XMediaVariant(bitRate: 3_200_000, contentType: "video/mp4", url: "https://video.twimg.com/over-low.mp4"),
                XMediaVariant(bitRate: 8_000_000, contentType: "video/mp4", url: "https://video.twimg.com/over-high.mp4"),
            ]
        )
        XCTAssertEqual(
            XSourceFetcher.selectedPlayableVideoURL(for: aboveCap)?.absoluteString,
            "https://video.twimg.com/over-low.mp4"
        )

        let gif = XMedia(
            mediaKey: "gif",
            type: "animated_gif",
            url: nil,
            previewImageURL: nil,
            variants: [
                XMediaVariant(bitRate: 0, contentType: "video/mp4", url: "https://video.twimg.com/tweet_video/gif.mp4"),
            ]
        )
        XCTAssertEqual(
            XSourceFetcher.selectedPlayableVideoURL(for: gif)?.absoluteString,
            "https://video.twimg.com/tweet_video/gif.mp4"
        )
    }

    func testQuotedTweetMediaFallbackIsSingleHopAndIgnoredWhenDirectMediaExists() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.quotedTweetMediaPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.id), ["501", "502", "503"])

        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            ["https://video.twimg.com/quoted/clip.mp4?tag=12"]
        )
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/quoted-preview.jpg")
        XCTAssertEqual(
            MediaClassifier.classify(posts[0]).directVideoURL?.absoluteString,
            "https://video.twimg.com/quoted/clip.mp4?tag=12"
        )

        XCTAssertEqual(
            posts[1].mediaURLs.map(\.absoluteString),
            ["https://pbs.twimg.com/media/direct.jpg"]
        )
        XCTAssertEqual(posts[1].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/direct.jpg")
        XCTAssertFalse(posts[1].mediaURLs.map(\.absoluteString).contains("https://pbs.twimg.com/media/quoted-photo.jpg"))

        XCTAssertTrue(posts[2].mediaURLs.isEmpty)
        XCTAssertNil(posts[2].thumbnailURL)
    }

    func testLinkCardPreviewImagesFallbackRequiresMissingDirectAndQuotedMedia() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.linkCardPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.id), ["601", "602", "603"])

        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            [
                "https://cdn.example.com/card-a-large.jpg",
                "https://cdn.example.com/card-b.jpg",
                "https://cdn.example.com/card-c.jpg",
                "https://cdn.example.com/card-d.jpg",
            ]
        )
        XCTAssertEqual(posts[0].mediaURLs.count, XFetchLimits.maxMediaURLsPerPost)
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://cdn.example.com/card-a-large.jpg")
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("https://cdn.example.com/card-a-small.jpg"))
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("https://cdn.example.com/card-e.jpg"))
        XCTAssertFalse(posts[0].mediaURLs.map(\.absoluteString).contains("http://cdn.example.com/insecure.jpg"))
        XCTAssertFalse(posts[0].mediaURLs.contains { $0.user != nil || $0.password != nil })

        XCTAssertEqual(posts[1].mediaURLs.map(\.absoluteString), ["https://pbs.twimg.com/media/direct-card.jpg"])
        XCTAssertFalse(posts[1].mediaURLs.map(\.absoluteString).contains("https://cdn.example.com/ignored.jpg"))

        XCTAssertEqual(posts[2].mediaURLs.map(\.absoluteString), ["https://pbs.twimg.com/media/quoted-card.jpg"])
        XCTAssertFalse(posts[2].mediaURLs.map(\.absoluteString).contains("https://cdn.example.com/also-ignored.jpg"))
    }

    func testVideoWithoutPreviewKeepsMP4AndNilImageThumbnail() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.videoWithoutPreviewPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            ["https://video.twimg.com/ext_tw_video/99/pu/vid/avc1/720x1280/nopreview.mp4?tag=12"]
        )
        XCTAssertNil(posts[0].thumbnailURL)
        XCTAssertEqual(
            MediaClassifier.classify(posts[0]).directVideoURL?.absoluteString,
            "https://video.twimg.com/ext_tw_video/99/pu/vid/avc1/720x1280/nopreview.mp4?tag=12"
        )

        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(
            candidates[0].mediaURLs,
            ["https://video.twimg.com/ext_tw_video/99/pu/vid/avc1/720x1280/nopreview.mp4?tag=12"]
        )
        XCTAssertNil(candidates[0].thumbnailURL)
        let curated = candidates[0].curatedPost(summary: "No preview video.", curatedAt: clock)
        XCTAssertNil(curated.thumbnailURL)
        XCTAssertEqual(curated.mediaURLs.map(\.absoluteString), candidates[0].mediaURLs)
    }

    func testMixedPhotoAndVideoKeepsOrderAndImageThumbnail() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.mixedPhotoAndVideoPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(id: sourceID, kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.count, 2)

        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            [
                "https://pbs.twimg.com/media/mixed-photo.jpg",
                "https://video.twimg.com/ext_tw_video/77/pu/vid/avc1/1280x720/mixed.mp4?tag=12",
            ]
        )
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/mixed-photo.jpg")
        XCTAssertFalse(MediaClassifier.isDirectVideoURL(posts[0].thumbnailURL!))

        XCTAssertEqual(
            posts[1].mediaURLs.map(\.absoluteString),
            [
                "https://video.twimg.com/ext_tw_video/78/pu/vid/avc1/1280x720/lead.mp4?tag=12",
                "https://pbs.twimg.com/media/after-video.jpg",
            ]
        )
        XCTAssertEqual(posts[1].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/lead-preview.jpg")
        XCTAssertFalse(posts[1].thumbnailURL.map(MediaClassifier.isDirectVideoURL) ?? true)

        let candidates = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(candidates[0].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/mixed-photo.jpg")
        XCTAssertEqual(candidates[1].thumbnailURL?.absoluteString, "https://pbs.twimg.com/media/lead-preview.jpg")
        XCTAssertFalse(candidates.contains { candidate in
            candidate.thumbnailURL.map(MediaClassifier.isDirectVideoURL) ?? false
        })
    }

    func testMissingQuotedTweetFallsThroughToLinkCardPreview() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.missingQuotedTweetPayload)
        }

        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        let posts = try await fetcher.fetchPosts(for: source, limit: 10)
        XCTAssertEqual(posts.map(\.id), ["801", "802"])
        XCTAssertEqual(
            posts[0].mediaURLs.map(\.absoluteString),
            ["https://cdn.example.com/missing-quote-card.jpg"]
        )
        XCTAssertEqual(posts[0].thumbnailURL?.absoluteString, "https://cdn.example.com/missing-quote-card.jpg")
        XCTAssertTrue(posts[1].mediaURLs.isEmpty)
        XCTAssertNil(posts[1].thumbnailURL)
    }

    func testMultiHandleORPackingUsesTwoQueriesForThirtyHandles() async throws {
        let handles = (1...30).map { "@user\($0)" }
        let packed = try XQueryBuilder.packedBatches(from: handles + ["@USER1", "  @user2  "])
        XCTAssertLessThanOrEqual(packed.count, 2)
        XCTAssertEqual(packed.flatMap(\.identifiers).count, 30)
        for batch in packed {
            XCTAssertLessThanOrEqual(batch.query.count, XFetchLimits.maxQueryLength)
            XCTAssertTrue(batch.query.hasSuffix(" -is:retweet"))
            if batch.identifiers.count > 1 {
                XCTAssertTrue(batch.query.hasPrefix("("))
                XCTAssertTrue(batch.query.contains(" OR "))
            }
        }

        MockURLProtocol.setHandler { request in
            try Self.assertSearchRequest(request, token: self.secretToken)
            let query = Self.queryItems(request)["query"] ?? ""
            XCTAssertLessThanOrEqual(query.count, XFetchLimits.maxQueryLength)
            XCTAssertTrue(query.contains(" OR "))
            XCTAssertEqual(Self.queryItems(request)["max_results"], "15")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let sources = handles.enumerated().map { index, handle in
            FeedSource(id: UUID(), kind: .x, identifier: handle)
        }
        let result = try await makeFetcher().fetchCandidates(from: sources, limit: 20)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertLessThanOrEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertGreaterThan(MockURLProtocol.recordedRequests.count, 0)
        XCTAssertLessThan(MockURLProtocol.recordedRequests.count, sources.count)
    }

    func testMixedHandleAndTopicQueriesKeepORPrecedence() async throws {
        let packed = try XQueryBuilder.packedBatches(from: ["@openai", "swift concurrency", "@apple"])
        XCTAssertEqual(packed.count, 1)
        XCTAssertEqual(
            packed[0].query,
            "(from:openai OR \"swift concurrency\" OR from:apple) -is:retweet"
        )
        XCTAssertLessThanOrEqual(packed[0].query.count, XFetchLimits.maxQueryLength)

        MockURLProtocol.setHandler { request in
            XCTAssertEqual(
                Self.queryItems(request)["query"],
                "(from:openai OR \"swift concurrency\" OR from:apple) -is:retweet"
            )
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.mixedAuthorPayload)
        }

        let openai = FeedSource(kind: .x, identifier: "@openai")
        let topic = FeedSource(kind: .x, identifier: "swift concurrency")
        let apple = FeedSource(kind: .x, identifier: "@apple")
        let result = try await makeFetcher().fetchCandidates(from: [openai, topic, apple], limit: 20)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)

        let bySource = Dictionary(grouping: result.candidates, by: \.sourceID)
        XCTAssertEqual(bySource[openai.id]?.map(\.title), ["Hello from OpenAI"])
        XCTAssertEqual(bySource[apple.id]?.map(\.title), ["Hello from Apple"])
        XCTAssertEqual(bySource[topic.id]?.map(\.title), ["Notes on swift concurrency"])
        XCTAssertEqual(bySource[openai.id]?.first?.authorHandle, "@OpenAI")
    }

    func testColdSourcesArePackedSeparatelyFromWarmSources() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(XFetchPersistedState(sinceIDs: ["@openai": "200"]), userID: "user-a")

        var queries: [(query: String, sinceID: String?)] = []
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            queries.append((items["query"] ?? "", items["since_id"]))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let warm = FeedSource(kind: .x, identifier: "@OpenAI")
        let cold = FeedSource(kind: .x, identifier: "@apple")
        let fetcher = makeFetcher(stateStore: store)
        _ = try await fetcher.fetchCandidates(from: [warm, cold], limit: 20)

        XCTAssertEqual(queries.count, 2)
        XCTAssertEqual(queries[0].query, "from:apple -is:retweet")
        XCTAssertNil(queries[0].sinceID)
        XCTAssertEqual(queries[1].query, "from:OpenAI -is:retweet")
        XCTAssertEqual(queries[1].sinceID, "200")
        let warmSince = try await fetcher.sinceID(for: "@OpenAI")
        XCTAssertEqual(warmSince, "200")
    }

    func testWarmBatchUsesLowestNumericSinceIDAndUpdatesMonotonically() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "9", "@ccc": "50"]),
            userID: "user-a"
        )

        var seenSinceIDs: [String?] = []
        MockURLProtocol.setHandler { request in
            seenSinceIDs.append(Self.queryItems(request)["since_id"])
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.numericWatermarkPayload)
        }

        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
            FeedSource(kind: .x, identifier: "@ccc"),
        ]
        let fetcher = makeFetcher(stateStore: store)
        let first = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(seenSinceIDs, ["9"])
        XCTAssertEqual(Set(first.candidates.map(\.title)), Set(["Older aaa", "Newer bbb"]))
        XCTAssertFalse(first.candidates.map(\.title).contains("Already seen ccc"))
        let aaa = try await fetcher.sinceID(for: "@aaa")
        let bbb = try await fetcher.sinceID(for: "@bbb")
        let ccc = try await fetcher.sinceID(for: "@ccc")
        XCTAssertEqual(aaa, "12")
        XCTAssertEqual(bbb, "12")
        XCTAssertEqual(ccc, "50")

        MockURLProtocol.reset()
        MockURLProtocol.setHandler { request in
            seenSinceIDs.append(Self.queryItems(request)["since_id"])
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"data":[{"id":"8","text":"stale","author_id":"1"}],"includes":{"users":[{"id":"1","username":"aaa","name":"A"}]},"meta":{"newest_id":"8","result_count":1}}"#.utf8)
            )
        }
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        let aaaAfter = try await fetcher.sinceID(for: "@aaa")
        XCTAssertEqual(aaaAfter, "12")
        XCTAssertEqual(seenSinceIDs.last, "12")
    }

    func testPerSourceSinceIDSurvivesChangingBatchMembership() async throws {
        MockURLProtocol.setHandler { request in
            let query = Self.queryItems(request)["query"] ?? ""
            if query.contains("from:aaa") && query.contains("from:bbb") {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.membershipFirstPayload)
            }
            XCTAssertEqual(Self.queryItems(request)["since_id"], "40")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let fetcher = makeFetcher()
        let aaa = FeedSource(kind: .x, identifier: "@aaa")
        let bbb = FeedSource(kind: .x, identifier: "@bbb")
        let ccc = FeedSource(kind: .x, identifier: "@ccc")
        _ = try await fetcher.fetchCandidates(from: [aaa, bbb], limit: 20)
        let aaaSince = try await fetcher.sinceID(for: "@aaa")
        let bbbSince = try await fetcher.sinceID(for: "@bbb")
        XCTAssertEqual(aaaSince, "40")
        XCTAssertEqual(bbbSince, "40")

        MockURLProtocol.reset()
        var secondRequests: [(query: String, sinceID: String?)] = []
        MockURLProtocol.setHandler { request in
            secondRequests.append((Self.queryItems(request)["query"] ?? "", Self.queryItems(request)["since_id"]))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        _ = try await fetcher.fetchCandidates(from: [aaa, ccc], limit: 20)
        XCTAssertEqual(secondRequests.count, 2)
        XCTAssertEqual(secondRequests[0].query, "from:ccc -is:retweet")
        XCTAssertNil(secondRequests[0].sinceID)
        XCTAssertEqual(secondRequests[1].query, "from:aaa -is:retweet")
        XCTAssertEqual(secondRequests[1].sinceID, "40")
        let aaaAfter = try await fetcher.sinceID(for: "@aaa")
        XCTAssertEqual(aaaAfter, "40")
    }

    func testBatchedStaleSinceIDHTTP400ClearsCursorsAndRetriesOnce() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "20"]),
            userID: "user-a"
        )

        var queries: [(sinceID: String?, status: Int)] = []
        MockURLProtocol.setHandler { request in
            let sinceID = Self.queryItems(request)["since_id"]
            if sinceID == "10" {
                queries.append((sinceID, 400))
                return .init(status: 400, headers: [:], body: Data("since_id too old".utf8))
            }
            queries.append((sinceID, 200))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.membershipFirstPayload)
        }

        let fetcher = makeFetcher(stateStore: store)
        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
        ]
        let result = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(queries.map(\.sinceID), ["10", nil])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertEqual(Set(result.candidates.map(\.title)), Set(["aaa 30", "bbb 40"]))
        let aaa = try await fetcher.sinceID(for: "@aaa")
        let bbb = try await fetcher.sinceID(for: "@bbb")
        XCTAssertEqual(aaa, "40")
        XCTAssertEqual(bbb, "40")
    }

    func testRefreshCapsAtFourBatchesAndRotatesAcrossRefreshes() async throws {
        let sources = (1...200).map { index in
            FeedSource(kind: .x, identifier: "@handle\(String(format: "%03d", index))")
        }
        var seenQueries: [String] = []
        MockURLProtocol.setHandler { request in
            let query = Self.queryItems(request)["query"] ?? ""
            seenQueries.append(query)
            XCTAssertLessThanOrEqual(query.count, XFetchLimits.maxQueryLength)
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let packed = try XQueryBuilder.packedBatches(from: sources.map(\.identifier))
        XCTAssertGreaterThan(packed.count, XFetchLimits.maxBatchesPerRefresh)

        let fetcher = makeFetcher()
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 4)
        let firstRound = seenQueries
        XCTAssertEqual(firstRound.count, 4)
        let cursorAfterFirst = await fetcher.rotationCursorValue()
        XCTAssertEqual(cursorAfterFirst, 4)

        MockURLProtocol.reset()
        seenQueries = []
        MockURLProtocol.setHandler { request in
            seenQueries.append(Self.queryItems(request)["query"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 4)
        XCTAssertNotEqual(seenQueries, firstRound)
        XCTAssertTrue(Set(seenQueries).isDisjoint(with: Set(firstRound)))
    }

    func testRotationCursorWrapsWhenSourceListShrinks() async throws {
        let many = (1...200).map { FeedSource(kind: .x, identifier: "@handle\(String(format: "%03d", $0))") }
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let store = InMemoryXFetchStateStore()
        let fetcher = makeFetcher(stateStore: store)
        _ = try await fetcher.fetchCandidates(from: many, limit: 20)
        let cursor = await fetcher.rotationCursorValue()
        XCTAssertEqual(cursor, 4)
        _ = try await fetcher.fetchCandidates(from: many, limit: 20)

        let shrunk = Array(many.prefix(3))
        MockURLProtocol.reset()
        MockURLProtocol.setHandler { request in
            let query = Self.queryItems(request)["query"] ?? ""
            XCTAssertTrue(query.contains("from:handle001") || query.contains("from:handle002") || query.contains("from:handle003"))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        let result = try await fetcher.fetchCandidates(from: shrunk, limit: 20)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        let wrapped = await fetcher.rotationCursorValue()
        XCTAssertEqual(wrapped, 0)

        let relaunched = makeFetcher(stateStore: store)
        let relaunchedCursor = await relaunched.rotationCursorValue()
        XCTAssertEqual(relaunchedCursor, 0)
    }

    func testUnmatchedMixedBatchPostGoesToTopicNotHandle() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.unmatchedMixedPayload)
        }

        let handle = FeedSource(kind: .x, identifier: "@openai")
        let topic = FeedSource(kind: .x, identifier: "swift concurrency")
        let fetcher = makeFetcher()
        let result = try await fetcher.fetchCandidates(from: [handle, topic], limit: 20)
        XCTAssertTrue(result.errors.isEmpty)

        let bySource = Dictionary(grouping: result.candidates, by: \.sourceID)
        XCTAssertEqual(bySource[handle.id]?.map(\.title) ?? [], ["Hello from OpenAI"])
        XCTAssertEqual(bySource[topic.id]?.map(\.title), ["Unmatched stranger post"])
        XCTAssertFalse((bySource[handle.id] ?? []).contains { $0.title == "Unmatched stranger post" })
        let handleSince = try await fetcher.sinceID(for: "@openai")
        XCTAssertEqual(handleSince, "201")
        XCTAssertNotEqual(handleSince, "299")
    }

    func testHandleOnlyBatchDropsUnmatchedAuthor() async throws {
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.unmatchedHandleOnlyPayload)
        }

        let aaa = FeedSource(kind: .x, identifier: "@aaa")
        let bbb = FeedSource(kind: .x, identifier: "@bbb")
        let fetcher = makeFetcher()
        let result = try await fetcher.fetchCandidates(from: [aaa, bbb], limit: 20)
        XCTAssertTrue(result.candidates.isEmpty)
        let aaaSince = try await fetcher.sinceID(for: "@aaa")
        let bbbSince = try await fetcher.sinceID(for: "@bbb")
        XCTAssertNil(aaaSince)
        XCTAssertNil(bbbSince)
    }

    func testRateLimitStopsRefreshWithoutSkippingUnattemptedBatches() async throws {
        let sources = (1...200).map { index in
            FeedSource(kind: .x, identifier: "@handle\(String(format: "%03d", index))")
        }
        let packed = try XQueryBuilder.packedBatches(from: sources.map(\.identifier))
        XCTAssertGreaterThan(packed.count, XFetchLimits.maxBatchesPerRefresh)

        var requestCount = 0
        MockURLProtocol.setHandler { _ in
            requestCount += 1
            return .init(status: 429, headers: [:], body: Data())
        }

        let fetcher = makeFetcher()
        let result = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(requestCount, 1)
        XCTAssertFalse(result.errors.isEmpty)
        let cursor = await fetcher.rotationCursorValue()
        XCTAssertEqual(cursor, 1)

        MockURLProtocol.reset()
        var secondQueries: [String] = []
        MockURLProtocol.setHandler { request in
            secondQueries.append(Self.queryItems(request)["query"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(secondQueries.first, packed[1].query)
        XCTAssertFalse(secondQueries.contains(packed[0].query))
    }

    func testStaleSinceIDHTTP400ClearsOnlySourcesMatchingSentCursor() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "20"]),
            userID: "user-a"
        )

        var seenSinceIDs: [String?] = []
        MockURLProtocol.setHandler { request in
            let sinceID = Self.queryItems(request)["since_id"]
            seenSinceIDs.append(sinceID)
            if sinceID == "10" {
                return .init(status: 400, headers: [:], body: Data("since_id too old".utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.staleRetryKeepsHigherWatermarkPayload)
        }

        let fetcher = makeFetcher(stateStore: store)
        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
        ]
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(seenSinceIDs, ["10", nil])
        let aaa = try await fetcher.sinceID(for: "@aaa")
        let bbb = try await fetcher.sinceID(for: "@bbb")
        XCTAssertEqual(aaa, "30")
        XCTAssertEqual(bbb, "20")
    }

    func testStaleSinceIDRetryOmitsSinceIDWhenMultipleWatermarksAreStale() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "20", "@ccc": "30"]),
            userID: "user-a"
        )

        var seenSinceIDs: [String?] = []
        MockURLProtocol.setHandler { request in
            let sinceID = Self.queryItems(request)["since_id"]
            seenSinceIDs.append(sinceID)
            if sinceID != nil {
                return .init(status: 400, headers: [:], body: Data("since_id too old".utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.multiStaleRetryPayload)
        }

        let fetcher = makeFetcher(stateStore: store)
        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
            FeedSource(kind: .x, identifier: "@ccc"),
        ]
        let result = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(seenSinceIDs, ["10", nil])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(Set(result.candidates.map(\.title)), Set(["aaa 11", "ccc 40"]))
        XCTAssertFalse(result.candidates.map(\.title).contains("bbb 15"))
        let aaa = try await fetcher.sinceID(for: "@aaa")
        let bbb = try await fetcher.sinceID(for: "@bbb")
        let ccc = try await fetcher.sinceID(for: "@ccc")
        XCTAssertEqual(aaa, "40")
        XCTAssertEqual(bbb, "40")
        XCTAssertEqual(ccc, "40")
    }

    func testQuietBatchMembersAdvanceToNewestIDWhenResponseIsNotTruncated() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "12"]),
            userID: "user-a"
        )
        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.quietMemberPayload)
        }

        let fetcher = makeFetcher(stateStore: store)
        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
        ]
        let result = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(result.candidates.map(\.title), ["aaa 20"])
        let aaa = try await fetcher.sinceID(for: "@aaa")
        let bbb = try await fetcher.sinceID(for: "@bbb")
        XCTAssertEqual(aaa, "20")
        XCTAssertEqual(bbb, "20")
    }

    func testRotationCursorSurvivesTwoHundredWatermarkCap() async throws {
        var seeded: [String: String] = [:]
        for index in 0..<XFetchLimits.maxPersistedSinceIDs {
            seeded["@user\(index)"] = "\(index + 1)"
        }
        let store = InMemoryXFetchStateStore()
        store.save(XFetchPersistedState(sinceIDs: seeded), userID: "user-a")

        MockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let fetcher = makeFetcher(stateStore: store)
        _ = try await fetcher.fetchCandidates(for: FeedSource(kind: .x, identifier: "@OpenAI"), limit: 10)
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.sinceIDs[XSourceFetcher.rotationCursorKey], "0")
        XCTAssertLessThanOrEqual(loaded.sinceIDs.count, XFetchLimits.maxPersistedSinceIDs)

        let relaunched = makeFetcher(stateStore: store)
        let cursor = await relaunched.rotationCursorValue()
        XCTAssertEqual(cursor, 0)
        XCTAssertEqual(store.load(userID: "user-a").sinceIDs[XSourceFetcher.rotationCursorKey], "0")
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
        userID: String = "user-a",
        stateStore: any XFetchStateStoring = InMemoryXFetchStateStore()
    ) -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticXBearerTokenProvider(token: secretToken),
            userID: userID,
            stateStore: stateStore,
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

    private static let videoVariantsPayload = Data(
        """
        {
          "data": [
            {
              "id": "701",
              "text": "Playable video post",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["v1"]}
            },
            {
              "id": "702",
              "text": "Animated gif post",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["g1"]}
            },
            {
              "id": "703",
              "text": "Video without mp4 variants",
              "created_at": "2026-12-25T12:02:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["v2"]}
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "media": [
              {
                "media_key": "v1",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/video-preview.jpg",
                "variants": [
                  {"bit_rate": 832000, "content_type": "video/mp4", "url": "https://video.twimg.com/low.mp4"},
                  {"bit_rate": 2176000, "content_type": "VIDEO/MP4", "url": "https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/720x1280/abc.mp4?tag=12"},
                  {"bit_rate": 8320000, "content_type": "video/mp4", "url": "https://video.twimg.com/high.mp4"},
                  {"content_type": "application/x-mpegURL", "url": "https://video.twimg.com/playlist.m3u8"},
                  {"bit_rate": 256000, "content_type": "video/mp4", "url": "http://video.twimg.com/insecure.mp4"}
                ]
              },
              {
                "media_key": "g1",
                "type": "animated_gif",
                "preview_image_url": "https://pbs.twimg.com/tweet_video_thumb/gif.jpg",
                "variants": [
                  {"bit_rate": 0, "content_type": "video/mp4", "url": "https://video.twimg.com/tweet_video/gif.mp4"}
                ]
              },
              {
                "media_key": "v2",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/fallback-preview.jpg",
                "variants": [
                  {"content_type": "application/x-mpegURL", "url": "https://video.twimg.com/only-playlist.m3u8"},
                  {"bit_rate": 256000, "content_type": "video/mp4", "url": "http://video.twimg.com/only-http.mp4"}
                ]
              }
            ]
          },
          "meta": {"newest_id": "703", "result_count": 3}
        }
        """.utf8
    )

    private static let quotedTweetMediaPayload = Data(
        """
        {
          "data": [
            {
              "id": "501",
              "text": "Quoting a video",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "referenced_tweets": [{"type": "quoted", "id": "900"}]
            },
            {
              "id": "502",
              "text": "Direct media wins over quote",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["direct"]},
              "referenced_tweets": [{"type": "quoted", "id": "901"}]
            },
            {
              "id": "503",
              "text": "Reply should not inherit media",
              "created_at": "2026-12-25T12:02:00.000Z",
              "author_id": "42",
              "referenced_tweets": [{"type": "replied_to", "id": "901"}]
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "tweets": [
              {
                "id": "900",
                "text": "Quoted video",
                "attachments": {"media_keys": ["quoted_video"]},
                "referenced_tweets": [{"type": "quoted", "id": "902"}]
              },
              {
                "id": "901",
                "text": "Quoted photo",
                "attachments": {"media_keys": ["quoted_photo"]}
              },
              {
                "id": "902",
                "text": "Nested quote must not be followed",
                "attachments": {"media_keys": ["nested"]}
              }
            ],
            "media": [
              {
                "media_key": "quoted_video",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/quoted-preview.jpg",
                "variants": [
                  {"bit_rate": 832000, "content_type": "video/mp4", "url": "https://video.twimg.com/quoted/clip.mp4?tag=12"}
                ]
              },
              {"media_key": "direct", "type": "photo", "url": "https://pbs.twimg.com/media/direct.jpg"},
              {"media_key": "quoted_photo", "type": "photo", "url": "https://pbs.twimg.com/media/quoted-photo.jpg"},
              {"media_key": "nested", "type": "photo", "url": "https://pbs.twimg.com/media/nested.jpg"}
            ]
          },
          "meta": {"newest_id": "503", "result_count": 3}
        }
        """.utf8
    )

    private static let linkCardPayload = Data(
        """
        {
          "data": [
            {
              "id": "601",
              "text": "Link card only",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "entities": {
                "urls": [
                  {
                    "images": [
                      {"url": "https://cdn.example.com/card-a-small.jpg", "width": 150, "height": 150},
                      {"url": "http://cdn.example.com/insecure.jpg", "width": 2000, "height": 2000},
                      {"url": "https://user:pass@cdn.example.com/cred.jpg", "width": 1800, "height": 1800},
                      {"url": "https://cdn.example.com/card-a-large.jpg", "width": 1128, "height": 600},
                      {"url": "https://cdn.example.com/card-a-small.jpg", "width": 150, "height": 150}
                    ]
                  },
                  {
                    "images": [
                      {"url": "https://cdn.example.com/card-b.jpg", "width": 800, "height": 418}
                    ]
                  },
                  {
                    "images": [
                      {"url": "https://cdn.example.com/card-c.jpg"}
                    ]
                  },
                  {
                    "images": [
                      {"url": "https://cdn.example.com/card-d.jpg", "width": 0, "height": 600},
                      {"url": "https://cdn.example.com/card-d.jpg"}
                    ]
                  },
                  {
                    "images": [
                      {"url": "https://cdn.example.com/card-e.jpg", "width": 640, "height": 360}
                    ]
                  }
                ]
              }
            },
            {
              "id": "602",
              "text": "Direct media beats link card",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["direct_card"]},
              "entities": {
                "urls": [
                  {"images": [{"url": "https://cdn.example.com/ignored.jpg"}]}
                ]
              }
            },
            {
              "id": "603",
              "text": "Quoted media beats link card",
              "created_at": "2026-12-25T12:02:00.000Z",
              "author_id": "42",
              "referenced_tweets": [{"type": "quoted", "id": "910"}],
              "entities": {
                "urls": [
                  {"images": [{"url": "https://cdn.example.com/also-ignored.jpg"}]}
                ]
              }
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "tweets": [
              {
                "id": "910",
                "text": "Quoted card source",
                "attachments": {"media_keys": ["quoted_card"]}
              }
            ],
            "media": [
              {"media_key": "direct_card", "type": "photo", "url": "https://pbs.twimg.com/media/direct-card.jpg"},
              {"media_key": "quoted_card", "type": "photo", "url": "https://pbs.twimg.com/media/quoted-card.jpg"}
            ]
          },
          "meta": {"newest_id": "603", "result_count": 3}
        }
        """.utf8
    )

    private static let videoWithoutPreviewPayload = Data(
        """
        {
          "data": [
            {
              "id": "704",
              "text": "Video without a preview image",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["nopreview"]}
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "media": [
              {
                "media_key": "nopreview",
                "type": "video",
                "variants": [
                  {"bit_rate": 832000, "content_type": "video/mp4", "url": "https://video.twimg.com/ext_tw_video/99/pu/vid/avc1/720x1280/nopreview.mp4?tag=12"}
                ]
              }
            ]
          },
          "meta": {"newest_id": "704", "result_count": 1}
        }
        """.utf8
    )

    private static let mixedPhotoAndVideoPayload = Data(
        """
        {
          "data": [
            {
              "id": "705",
              "text": "Photo then video",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["mixed_photo", "mixed_video"]}
            },
            {
              "id": "706",
              "text": "Video then photo",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "42",
              "attachments": {"media_keys": ["lead_video", "after_video"]}
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ],
            "media": [
              {"media_key": "mixed_photo", "type": "photo", "url": "https://pbs.twimg.com/media/mixed-photo.jpg"},
              {
                "media_key": "mixed_video",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/mixed-preview.jpg",
                "variants": [
                  {"bit_rate": 832000, "content_type": "video/mp4", "url": "https://video.twimg.com/ext_tw_video/77/pu/vid/avc1/1280x720/mixed.mp4?tag=12"}
                ]
              },
              {
                "media_key": "lead_video",
                "type": "video",
                "preview_image_url": "https://pbs.twimg.com/media/lead-preview.jpg",
                "variants": [
                  {"bit_rate": 832000, "content_type": "video/mp4", "url": "https://video.twimg.com/ext_tw_video/78/pu/vid/avc1/1280x720/lead.mp4?tag=12"}
                ]
              },
              {"media_key": "after_video", "type": "photo", "url": "https://pbs.twimg.com/media/after-video.jpg"}
            ]
          },
          "meta": {"newest_id": "706", "result_count": 2}
        }
        """.utf8
    )

    private static let missingQuotedTweetPayload = Data(
        """
        {
          "data": [
            {
              "id": "801",
              "text": "Quote missing from includes",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42",
              "referenced_tweets": [{"type": "quoted", "id": "999"}],
              "entities": {
                "urls": [
                  {
                    "images": [
                      {"url": "https://cdn.example.com/missing-quote-small.jpg", "width": 150, "height": 150},
                      {"url": "https://cdn.example.com/missing-quote-card.jpg", "width": 1128, "height": 600}
                    ]
                  }
                ]
              }
            },
            {
              "id": "802",
              "text": "Quote missing and no link card",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "42",
              "referenced_tweets": [{"type": "quoted", "id": "998"}]
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ]
          },
          "meta": {"newest_id": "802", "result_count": 2}
        }
        """.utf8
    )

    private static let mixedAuthorPayload = Data(
        """
        {
          "data": [
            {"id": "201", "text": "Hello from OpenAI", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "42"},
            {"id": "202", "text": "Hello from Apple", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "43"},
            {"id": "203", "text": "Notes on swift concurrency", "created_at": "2026-12-25T12:02:00.000Z", "author_id": "44"}
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"},
              {"id": "43", "username": "Apple", "name": "Apple"},
              {"id": "44", "username": "writer", "name": "Writer"}
            ]
          },
          "meta": {"newest_id": "203", "result_count": 3}
        }
        """.utf8
    )

    private static let numericWatermarkPayload = Data(
        """
        {
          "data": [
            {"id": "11", "text": "Older aaa", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"},
            {"id": "12", "text": "Newer bbb", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "2"},
            {"id": "9", "text": "Already seen ccc", "created_at": "2026-12-25T12:02:00.000Z", "author_id": "3"}
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "aaa", "name": "A"},
              {"id": "2", "username": "bbb", "name": "B"},
              {"id": "3", "username": "ccc", "name": "C"}
            ]
          },
          "meta": {"newest_id": "12", "result_count": 3}
        }
        """.utf8
    )

    private static let unmatchedMixedPayload = Data(
        """
        {
          "data": [
            {"id": "201", "text": "Hello from OpenAI", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "42"},
            {"id": "299", "text": "Unmatched stranger post", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "99"}
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"},
              {"id": "99", "username": "stranger", "name": "Stranger"}
            ]
          },
          "meta": {"newest_id": "299", "result_count": 100}
        }
        """.utf8
    )

    private static let unmatchedHandleOnlyPayload = Data(
        """
        {
          "data": [
            {"id": "77", "text": "Not from these handles", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "99"}
          ],
          "includes": {
            "users": [
              {"id": "99", "username": "stranger", "name": "Stranger"}
            ]
          },
          "meta": {"newest_id": "77", "result_count": 100}
        }
        """.utf8
    )

    private static let staleRetryKeepsHigherWatermarkPayload = Data(
        """
        {
          "data": [
            {"id": "30", "text": "aaa 30", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"},
            {"id": "15", "text": "bbb 15", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "2"}
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "aaa", "name": "A"},
              {"id": "2", "username": "bbb", "name": "B"}
            ]
          },
          "meta": {"newest_id": "30", "result_count": 100}
        }
        """.utf8
    )

    private static let multiStaleRetryPayload = Data(
        """
        {
          "data": [
            {"id": "11", "text": "aaa 11", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"},
            {"id": "15", "text": "bbb 15", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "2"},
            {"id": "40", "text": "ccc 40", "created_at": "2026-12-25T12:02:00.000Z", "author_id": "3"}
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "aaa", "name": "A"},
              {"id": "2", "username": "bbb", "name": "B"},
              {"id": "3", "username": "ccc", "name": "C"}
            ]
          },
          "meta": {"newest_id": "40", "result_count": 3}
        }
        """.utf8
    )

    private static let quietMemberPayload = Data(
        """
        {
          "data": [
            {"id": "20", "text": "aaa 20", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"}
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "aaa", "name": "A"}
            ]
          },
          "meta": {"newest_id": "20", "result_count": 1}
        }
        """.utf8
    )

    private static let membershipFirstPayload = Data(
        """
        {
          "data": [
            {"id": "30", "text": "aaa 30", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"},
            {"id": "40", "text": "bbb 40", "created_at": "2026-12-25T12:01:00.000Z", "author_id": "2"}
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "aaa", "name": "A"},
              {"id": "2", "username": "bbb", "name": "B"}
            ]
          },
          "meta": {"newest_id": "40", "result_count": 2}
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
