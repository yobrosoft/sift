import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ConditionalHTTPTests: XCTestCase {
    private let channelID = "UCBJycsmduvYEL83R_U4JriQ"
    private let sourceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testSanitizerRejectsNewlinesAndOverlongValidators() {
        XCTAssertEqual(SourceHTTPValidators.sanitized("  \"abc\"  "), "\"abc\"")
        XCTAssertNil(SourceHTTPValidators.sanitized("bad\rvalue"))
        XCTAssertNil(SourceHTTPValidators.sanitized("bad\nvalue"))
        XCTAssertNil(SourceHTTPValidators.sanitized(String(repeating: "a", count: 513)))
        XCTAssertEqual(
            SourceHTTPValidators.sanitized(String(repeating: "b", count: 512))?.count,
            512
        )
        XCTAssertNil(SourceHTTPValidators.sanitized("   "))
    }

    func testFeedSourceDecodesWithoutValidatorsAndRoundTripsSanitizedValues() throws {
        let legacy = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "kind": "youtube",
          "identifier": "UCBJycsmduvYEL83R_U4JriQ",
          "isEnabled": true
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(FeedSource.self, from: legacy)
        XCTAssertNil(decoded.etag)
        XCTAssertNil(decoded.lastModified)

        var source = FeedSource(
            id: sourceID,
            kind: .youtube,
            identifier: channelID,
            etag: "\"v1\"",
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT"
        )
        source.etag = SourceHTTPValidators.sanitized("\"v1\"")
        let encoded = try JSONEncoder().encode(source)
        let roundTrip = try JSONDecoder().decode(FeedSource.self, from: encoded)
        XCTAssertEqual(roundTrip.etag, "\"v1\"")
        XCTAssertEqual(roundTrip.lastModified, "Wed, 21 Oct 2015 07:28:00 GMT")

        let dirty = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "kind": "youtube",
          "identifier": "UCBJycsmduvYEL83R_U4JriQ",
          "isEnabled": true,
          "etag": "bad\\nvalue",
          "lastModified": "\(String(repeating: "x", count: 600))"
        }
        """.data(using: .utf8)!
        let sanitized = try JSONDecoder().decode(FeedSource.self, from: dirty)
        XCTAssertNil(sanitized.etag)
        XCTAssertNil(sanitized.lastModified)
    }

    func testYouTubeFetchSendsConditionalHeadersAndSkipsParseOn304() async throws {
        var sawConditional = false
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"feed-v1\"",
               request.value(forHTTPHeaderField: "If-Modified-Since") == "Wed, 21 Oct 2015 07:28:00 GMT" {
                sawConditional = true
                return .init(
                    status: 304,
                    headers: ["ETag": "\"feed-v1\""],
                    body: Data("this is not xml".utf8)
                )
            }
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/atom+xml",
                    "ETag": "\"feed-v1\"",
                    "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT",
                ],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let fetcher = YouTubeSourceFetcher(session: MockURLProtocol.makeSession())
        var source = FeedSource(id: sourceID, kind: .youtube, identifier: channelID)
        let first = try await fetcher.fetchPayload(for: source, limit: 5)
        XCTAssertEqual(first.candidates.map(\.title), ["First video"])
        XCTAssertEqual(first.validators.etag, "\"feed-v1\"")
        XCTAssertEqual(first.validators.lastModified, "Wed, 21 Oct 2015 07:28:00 GMT")
        XCTAssertFalse(first.notModified)

        source.applyHTTPValidators(first.validators)
        let second = try await fetcher.fetchPayload(for: source, limit: 5)
        XCTAssertTrue(sawConditional)
        XCTAssertTrue(second.notModified)
        XCTAssertTrue(second.candidates.isEmpty)
        XCTAssertEqual(second.validators.etag, "\"feed-v1\"")
        XCTAssertEqual(second.validators.lastModified, "Wed, 21 Oct 2015 07:28:00 GMT")
    }

    func testHTTP200ReplacesValidatorsAndClearsOmittedHeaders() async throws {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/atom+xml",
                    "ETag": "\"feed-v2\"",
                ],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let fetcher = YouTubeSourceFetcher(session: MockURLProtocol.makeSession())
        let source = FeedSource(
            id: sourceID,
            kind: .youtube,
            identifier: channelID,
            etag: "\"feed-v1\"",
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT"
        )
        let payload = try await fetcher.fetchPayload(for: source, limit: 5)
        XCTAssertEqual(payload.validators.etag, "\"feed-v2\"")
        XCTAssertNil(payload.validators.lastModified)
        XCTAssertEqual(payload.candidates.count, 1)
    }

    func testRSSLeadFetchSendsValidatorsAndTreats304AsEmptySuccess() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"rss-1\"")
            return .init(status: 304, headers: [:], body: Data("not-xml".utf8))
        }

        let fetcher = ExpansionLeadFetcher(session: MockURLProtocol.makeSession())
        let lead = ExpansionLead(
            id: "rss:https://blog.example.com/feed.xml",
            kind: .rssFeed,
            value: "https://blog.example.com/feed.xml",
            provenancePostID: "p1",
            provenanceLabel: "example.com",
            weight: 0.4,
            lastEngagedAt: Date(timeIntervalSince1970: 1_798_200_000),
            etag: "\"rss-1\"",
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT"
        )
        let result = try await fetcher.fetchLead(for: lead, limit: 5)
        XCTAssertTrue(result.notModified)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertEqual(result.validators.etag, "\"rss-1\"")
        XCTAssertEqual(result.validators.lastModified, "Wed, 21 Oct 2015 07:28:00 GMT")
    }

    func testSourceRemovalAndResetClearPersistedValidators() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let added = try store.addSource(kind: .youtube, identifier: channelID, forUserID: "user-a")
        try store.applySuccessfulFetches(
            ids: [added.id],
            validatorsBySourceID: [
                added.id: SourceHTTPValidators(etag: "\"keep\"", lastModified: "Wed, 21 Oct 2015 07:28:00 GMT"),
            ],
            at: Date(timeIntervalSince1970: 1_798_200_100),
            forUserID: "user-a"
        )
        XCTAssertEqual(store.feedSources(forUserID: "user-a").first?.etag, "\"keep\"")

        try store.deleteSource(id: added.id, forUserID: "user-a")
        XCTAssertTrue(store.feedSources(forUserID: "user-a").isEmpty)

        let again = try store.addSource(kind: .youtube, identifier: channelID, forUserID: "user-a")
        try store.applySuccessfulFetches(
            ids: [again.id],
            validatorsBySourceID: [again.id: SourceHTTPValidators(etag: "\"again\"")],
            at: Date(),
            forUserID: "user-a"
        )
        try store.clearSourceHTTPValidators(forUserID: "user-a")
        XCTAssertNil(store.feedSources(forUserID: "user-a").first?.etag)
        XCTAssertNil(store.feedSources(forUserID: "user-a").first?.lastModified)
    }

    @MainActor
    func testNotModifiedRefreshMarksSourceFetchedAndPreservesExistingPosts() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            }
            if request.url?.path.hasPrefix("/v1/auth") == true {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"token","refresh_token":"refresh","expires_in":3600,"user_id":"user-1"}"#.utf8)
                )
            }
            if request.url?.path == "/feeds/videos.xml" {
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"yt-1\"" {
                    return .init(status: 304, headers: ["ETag": "\"yt-1\""], body: Data("nope".utf8))
                }
                return .init(
                    status: 200,
                    headers: [
                        "Content-Type": "application/atom+xml",
                        "ETag": "\"yt-1\"",
                        "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT",
                    ],
                    body: Data(Self.sampleFeed.utf8)
                )
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"posts":[],"next_cursor":null}"#.utf8))
        }

        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let candidate = CandidatePost(
            platform: .youtube,
            title: "First video",
            url: URL(string: "https://www.youtube.com/watch?v=abc123")!,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000)
        )
        let engine = RecordingDecisionEngine(
            decisions: [CandidateDecision(candidate: candidate, keep: true, summary: "A useful video.")]
        )
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            sourceSession: MockURLProtocol.makeSession(),
            decisionEngine: engine
        )
        try await signIn(model)
        try model.addSource(kind: .youtube, identifier: channelID)
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()
        XCTAssertEqual(model.posts.map(\.title), ["First video"])
        XCTAssertEqual(model.feedSources.first?.etag, "\"yt-1\"")
        let firstFetchCount = model.feedSources.first?.fetchCount ?? 0
        XCTAssertGreaterThan(firstFetchCount, 0)

        await model.requestRefresh()
        XCTAssertEqual(model.posts.map(\.title), ["First video"])
        XCTAssertEqual(model.feedSources.first?.etag, "\"yt-1\"")
        XCTAssertEqual(model.feedSources.first?.fetchCount, firstFetchCount + 1)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.bannerError)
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
        <author><name>MKBHD</name></author>
        <published>2026-12-25T12:00:00+00:00</published>
        <media:group>
          <media:thumbnail url="https://i.ytimg.com/vi/abc123/hqdefault.jpg"/>
          <media:description>A short description of the video.</media:description>
        </media:group>
      </entry>
    </feed>
    """
}

private actor RecordingDecisionEngine: PostDecisionEngine {
    private let stored: [CandidateDecision]

    init(decisions: [CandidateDecision]) {
        self.stored = decisions
    }

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        _ = instructions
        let keys = Set(candidates.map { LocalPostID.canonicalKey(for: $0.url) })
        return stored.filter { keys.contains(LocalPostID.canonicalKey(for: $0.candidate.url)) }
    }
}
