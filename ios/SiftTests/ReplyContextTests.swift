import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ReplyContextTests: XCTestCase {
    private let sourceID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    private let secretToken = "SUPER_SECRET_X_BEARER_TOKEN_xyz"
    private let clock = Date(timeIntervalSince1970: 1_798_243_200)

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testQueryBuilderExpandsReferencedTweetAuthorIDs() throws {
        XCTAssertTrue(XFetchLimits.expansions.split(separator: ",").contains("referenced_tweets.id.author_id"))
        XCTAssertEqual(
            XFetchLimits.expansions,
            "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id"
        )

        let url = try XSourceFetcher.searchURL(query: "from:OpenAI -is:retweet", maxResults: 10, sinceID: nil)
        let items = Self.queryItems(URLRequest(url: url))
        XCTAssertEqual(items["expansions"], XFetchLimits.expansions)
        XCTAssertTrue(items["expansions"]?.contains("referenced_tweets.id.author_id") == true)
    }

    func testReplyExpansionLooksUpParentTweetAuthorAndCanonicalURL() async throws {
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            XCTAssertEqual(items["expansions"], XFetchLimits.expansions)
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.replyExpansionPayload)
        }

        let posts = try await makeFetcher().fetchPosts(
            for: FeedSource(id: sourceID, kind: .x, identifier: "@ada"),
            limit: 10
        )
        XCTAssertEqual(posts.map(\.id), ["42", "43", "44", "45", "46"])

        let reply = try XCTUnwrap(posts[0].replyTo)
        XCTAssertEqual(reply.authorName, "Grace Hopper")
        XCTAssertEqual(reply.authorHandle, "@ghopper")
        XCTAssertEqual(reply.formattedAuthorHandle, "@ghopper")
        XCTAssertEqual(
            reply.text,
            "Keep ranking on device so the original claims stay intact."
        )
        XCTAssertEqual(reply.url, "https://x.com/i/status/41")
        XCTAssertEqual(reply.replyLabel, "Replying to @ghopper")
        XCTAssertEqual(reply.distinctAuthorName, "Grace Hopper")
        XCTAssertEqual(posts[0].body, "The ranking notes match what we measured on device.")

        let noteParent = try XCTUnwrap(posts[1].replyTo)
        XCTAssertEqual(
            noteParent.text,
            "This is the full long-form parent note that would otherwise be truncated."
        )
        XCTAssertEqual(noteParent.authorName, "Alan Turing")
        XCTAssertEqual(noteParent.authorHandle, "@turing")
        XCTAssertEqual(noteParent.url, "https://x.com/i/status/47")

        XCTAssertNil(posts[2].replyTo, "missing parent tweets must not create a reply block")
        XCTAssertNil(posts[3].replyTo, "empty parent text must not create a reply block")
        XCTAssertNil(posts[4].replyTo, "non-reply posts stay without parent context")

        let candidates = try await makeFetcher().fetchCandidates(
            for: FeedSource(id: sourceID, kind: .x, identifier: "@ada"),
            limit: 10
        )
        XCTAssertEqual(candidates[0].replyTo, posts[0].replyTo)
        XCTAssertNil(candidates[2].replyTo)
    }

    func testReplyParentTextIsTrimmedAndBoundedToBodyLimit() {
        let long = String(repeating: "word ", count: 120)
        let tweet = XTweet(
            id: "41",
            text: "  \(long)  ",
            createdAt: nil,
            authorID: "7",
            noteTweet: nil,
            attachments: nil,
            referencedTweets: nil,
            entities: nil
        )
        let bounded = XSourceFetcher.boundedParentText(from: tweet)
        XCTAssertFalse(bounded.isEmpty)
        XCTAssertLessThanOrEqual(bounded.count, DecisionEngineLimits.maxBodyLength)
        XCTAssertFalse(bounded.hasPrefix(" "))
        XCTAssertFalse(bounded.hasSuffix(" "))
        XCTAssertNil(XSourceFetcher.canonicalStatusURL(tweetID: ""))
        XCTAssertNil(XSourceFetcher.canonicalStatusURL(tweetID: "abc"))
        XCTAssertEqual(XSourceFetcher.canonicalStatusURL(tweetID: "41"), "https://x.com/i/status/41")
    }

    func testLegacyPostJSONWithoutReplyToDecodesAsNil() throws {
        let json = """
        {
          "id": "legacy-1",
          "platform": "x",
          "url": "https://x.com/ada/status/42",
          "author_name": "Ada Lovelace",
          "author_handle": "@ada",
          "summary": "A saved reply.",
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertEqual(post.id, "legacy-1")
        XCTAssertNil(post.replyTo)
        XCTAssertEqual(post.authorHandle, "@ada")
    }

    func testPostRoundTripPreservesReplyToFields() throws {
        let reply = ReplyContext(
            authorName: "Grace Hopper",
            authorHandle: "ghopper",
            text: "Keep ranking on device so the original claims stay intact.",
            url: "https://x.com/i/status/41"
        )
        let original = Post(
            id: "reply-1",
            platform: .x,
            url: URL(string: "https://x.com/ada/status/42")!,
            authorName: "Ada Lovelace",
            authorHandle: "@ada",
            title: "The ranking notes match what we measured on device.",
            summary: "The ranking notes match what we measured on device.",
            body: "The ranking notes match what we measured on device.",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_286_400),
            replyTo: reply
        )

        let encoded = try JSONEncoder.sift.encode(original)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let encodedReply = try XCTUnwrap(object?["reply_to"] as? [String: Any])
        XCTAssertEqual(encodedReply["author_name"] as? String, "Grace Hopper")
        XCTAssertEqual(encodedReply["author_handle"] as? String, "@ghopper")
        XCTAssertEqual(encodedReply["text"] as? String, reply.text)
        XCTAssertEqual(encodedReply["url"] as? String, "https://x.com/i/status/41")

        let decoded = try JSONDecoder.sift.decode(Post.self, from: encoded)
        XCTAssertEqual(decoded.replyTo, original.replyTo)
        XCTAssertEqual(decoded.replyTo?.authorName, "Grace Hopper")
        XCTAssertEqual(decoded.replyTo?.authorHandle, "@ghopper")
        XCTAssertEqual(decoded.replyTo?.text, reply.text)
        XCTAssertEqual(decoded.replyTo?.url, "https://x.com/i/status/41")
        XCTAssertEqual(decoded, original)
    }

    func testEmptyPersistedReplyToDecodesAsNil() throws {
        let json = """
        {
          "id": "empty-reply",
          "platform": "x",
          "url": "https://x.com/ada/status/42",
          "author_name": "Ada Lovelace",
          "author_handle": "@ada",
          "summary": "A saved reply.",
          "published_at": "2026-12-25T12:00:00Z",
          "curated_at": "2026-12-26T02:20:00Z",
          "reply_to": {
            "author_name": "Grace Hopper",
            "author_handle": "@ghopper",
            "text": "   ",
            "url": "https://x.com/i/status/41"
          }
        }
        """.data(using: .utf8)!

        let post = try JSONDecoder.sift.decode(Post.self, from: json)
        XCTAssertNil(post.replyTo)
    }

    func testAppleIntelligenceCurationPreservesReplyTo() async throws {
        let reply = ReplyContext(
            authorName: "Grace Hopper",
            authorHandle: "@ghopper",
            text: "Keep ranking on device so the original claims stay intact.",
            url: "https://x.com/i/status/41"
        )
        let candidate = CandidatePost(
            platform: .x,
            title: "The ranking notes match what we measured on device.",
            url: URL(string: "https://x.com/ada/status/42")!,
            author: "Ada Lovelace",
            authorHandle: "@ada",
            body: "The ranking notes match what we measured on device.",
            replyTo: reply
        )
        let engine = AppleIntelligenceDecisionEngine(
            availabilityProvider: { .available },
            candidateEvaluator: { candidate, _ in
                CandidateDecision(candidate: candidate, keep: true, summary: "Kept Ada's reply.")
            }
        )

        let decisions = try await engine.decide(candidates: [candidate], instructions: "Keep useful posts.")
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions[0].candidate.replyTo, reply)

        let curatedAt = Date(timeIntervalSince1970: 1_798_286_400)
        let post = decisions[0].candidate.curatedPost(summary: decisions[0].summary, curatedAt: curatedAt)
        XCTAssertEqual(post.replyTo, reply)
        XCTAssertEqual(post.replyTo?.authorHandle, "@ghopper")
        XCTAssertEqual(post.replyTo?.url, "https://x.com/i/status/41")
    }

    func testDeterministicDecisionEnginePreservesReplyTo() async throws {
        let reply = ReplyContext(
            authorName: "Grace Hopper",
            authorHandle: "@ghopper",
            text: "Keep ranking on device so the original claims stay intact.",
            url: "https://x.com/i/status/41"
        )
        let candidate = CandidatePost(
            platform: .x,
            title: "The ranking notes match what we measured on device.",
            url: URL(string: "https://x.com/ada/status/42")!,
            author: "Ada Lovelace",
            authorHandle: "@ada",
            body: "The ranking notes match what we measured on device.",
            replyTo: reply
        )

        let decisions = try await DeterministicDecisionEngine().decide(
            candidates: [candidate],
            instructions: "Keep ranking notes."
        )
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions[0].candidate.replyTo, reply)

        let post = decisions[0].candidate.curatedPost(summary: decisions[0].summary)
        XCTAssertEqual(post.replyTo, reply)
        XCTAssertEqual(post.authorHandle, "@ada")
    }

    func testReplyLabelFallsBackToAuthorNameWhenHandleIsEmpty() {
        let named = ReplyContext(authorName: "Grace Hopper", authorHandle: "", text: "Parent text.")
        XCTAssertEqual(named.replyLabel, "Replying to Grace Hopper")
        XCTAssertNil(named.distinctAuthorName)

        let handleOnly = ReplyContext(authorName: "ghopper", authorHandle: "ghopper", text: "Parent text.")
        XCTAssertEqual(handleOnly.replyLabel, "Replying to @ghopper")
        XCTAssertNil(handleOnly.distinctAuthorName)
    }

    private func makeFetcher() -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: StaticReplyBearerTokenProvider(token: secretToken),
            userID: "user-a",
            stateStore: InMemoryXFetchStateStore(),
            now: { self.clock }
        )
    }

    private static func queryItems(_ request: URLRequest) -> [String: String] {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var items: [String: String] = [:]
        for item in components.queryItems ?? [] {
            items[item.name] = item.value
        }
        return items
    }

    private static let replyExpansionPayload = Data(
        """
        {
          "data": [
            {
              "id": "42",
              "text": "The ranking notes match what we measured on device.",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "1",
              "referenced_tweets": [{"type": "replied_to", "id": "41"}]
            },
            {
              "id": "43",
              "text": "Note parent reply",
              "created_at": "2026-12-25T12:01:00.000Z",
              "author_id": "1",
              "referenced_tweets": [{"type": "replied_to", "id": "47"}]
            },
            {
              "id": "44",
              "text": "Parent was deleted",
              "created_at": "2026-12-25T12:02:00.000Z",
              "author_id": "1",
              "referenced_tweets": [{"type": "replied_to", "id": "99"}]
            },
            {
              "id": "45",
              "text": "Parent text is blank",
              "created_at": "2026-12-25T12:03:00.000Z",
              "author_id": "1",
              "referenced_tweets": [{"type": "replied_to", "id": "48"}]
            },
            {
              "id": "46",
              "text": "A regular post",
              "created_at": "2026-12-25T12:04:00.000Z",
              "author_id": "1"
            }
          ],
          "includes": {
            "users": [
              {"id": "1", "username": "ada", "name": "Ada Lovelace"},
              {"id": "7", "username": "ghopper", "name": "Grace Hopper"},
              {"id": "8", "username": "turing", "name": "Alan Turing"}
            ],
            "tweets": [
              {
                "id": "41",
                "text": "  Keep ranking on device so the original claims stay intact.  ",
                "author_id": "7"
              },
              {
                "id": "47",
                "text": "truncated parent",
                "author_id": "8",
                "note_tweet": {"text": "This is the full long-form parent note that would otherwise be truncated."}
              },
              {
                "id": "48",
                "text": "   ",
                "author_id": "7"
              }
            ]
          },
          "meta": {"newest_id": "46", "result_count": 5}
        }
        """.utf8
    )
}

private struct StaticReplyBearerTokenProvider: XBearerTokenProviding {
    var token: String?

    func bearerToken() throws -> String? {
        token
    }
}
