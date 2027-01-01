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

final class FeedInterleaverTests: XCTestCase {
    func testFivePostLeadGlobAtTopIsInterleavedAndKeepsFreshestFirst() {
        let lead = (1...5).map { index in
            Self.post(
                id: "lead-\(index)",
                platform: .rss,
                url: "https://blog.example.com/p/\(index)",
                authorName: "Lead Blog",
                authorHandle: "leadblog"
            )
        }
        let others = [
            Self.post(id: "hn-1", platform: .hackernews, url: "https://news.example.org/story", authorName: "Ada", authorHandle: "ada"),
            Self.post(id: "x-1", platform: .x, url: "https://x.com/grace/status/1", authorName: "Grace", authorHandle: "@Grace"),
            Self.post(id: "jack-1", platform: .jack, url: "https://example.com/jack/1", authorName: "Jack", authorHandle: "jack"),
        ]
        let input = lead + others

        let interleaved = FeedInterleaver.interleave(input)

        XCTAssertEqual(interleaved.first?.id, "lead-1")
        XCTAssertEqual(
            interleaved.map(\.id),
            ["lead-1", "hn-1", "lead-2", "x-1", "lead-3", "jack-1", "lead-4", "lead-5"]
        )
        XCTAssertEqual(Set(interleaved.map(\.id)), Set(input.map(\.id)))
        XCTAssertEqual(interleaved.count, input.count)
        assertNoConsecutiveSameSource(interleaved, untilRemainderIsSingleSource: true)
    }

    func testSingleSourceFeedPreservesExactOrderWithNoDropsOrDuplicates() {
        let posts = (1...6).map { index in
            Self.post(
                id: "solo-\(index)",
                platform: .web,
                url: "https://solo.example.com/\(index)",
                authorName: "Solo",
                authorHandle: "solo"
            )
        }

        let interleaved = FeedInterleaver.interleave(posts)

        XCTAssertEqual(interleaved.map(\.id), posts.map(\.id))
        XCTAssertEqual(interleaved, posts)
    }

    func testWithinSourceRelativeOrderIsPreservedAsExactPermutation() {
        let posts = [
            Self.post(id: "a1", platform: .web, url: "https://alpha.example/1", authorName: "Alpha", authorHandle: "alpha"),
            Self.post(id: "a2", platform: .web, url: "https://alpha.example/2", authorName: "Alpha", authorHandle: "alpha"),
            Self.post(id: "b1", platform: .web, url: "https://beta.example/1", authorName: "Beta", authorHandle: "beta"),
            Self.post(id: "a3", platform: .web, url: "https://alpha.example/3", authorName: "Alpha", authorHandle: "alpha"),
            Self.post(id: "c1", platform: .rss, url: "https://gamma.example/1", authorName: "Gamma", authorHandle: "gamma"),
            Self.post(id: "b2", platform: .web, url: "https://beta.example/2", authorName: "Beta", authorHandle: "beta"),
            Self.post(id: "a4", platform: .web, url: "https://alpha.example/4", authorName: "Alpha", authorHandle: "alpha"),
        ]

        let interleaved = FeedInterleaver.interleave(posts)

        XCTAssertEqual(interleaved.count, posts.count)
        XCTAssertEqual(Set(interleaved.map(\.id)), Set(posts.map(\.id)))
        XCTAssertEqual(interleaved.map(\.id).count, Set(interleaved.map(\.id)).count)
        XCTAssertEqual(interleaved.first?.id, posts.first?.id)

        for key in Set(posts.map(FeedInterleaver.sourceKey(for:))) {
            XCTAssertEqual(
                interleaved.filter { FeedInterleaver.sourceKey(for: $0) == key }.map(\.id),
                posts.filter { FeedInterleaver.sourceKey(for: $0) == key }.map(\.id)
            )
        }
        XCTAssertEqual(FeedInterleaver.interleave(posts).map(\.id), interleaved.map(\.id))
    }

    func testSourceKeyNormalizationAcrossPlatforms() {
        let xHandle = Self.post(
            id: "x-handle",
            platform: .x,
            url: "https://x.com/Ada/status/1",
            authorName: "Ada Lovelace",
            authorHandle: "  @Ada  "
        )
        let xNameFallback = Self.post(
            id: "x-name",
            platform: .x,
            url: "https://x.com/i/status/2",
            authorName: "  Grace Hopper ",
            authorHandle: "   "
        )
        let xIDFallback = Self.post(
            id: "x-id-fallback",
            platform: .x,
            url: "https://x.com/i/status/3",
            authorName: "  ",
            authorHandle: "@"
        )
        XCTAssertEqual(FeedInterleaver.sourceKey(for: xHandle), "ada")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: xNameFallback), "grace hopper")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: xIDFallback), "x-id-fallback")

        let youtubeChannel = Self.post(
            id: "yt-channel",
            platform: .youtube,
            url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            authorName: "Sift Lab",
            authorHandle: "@siftlab",
            youtubeChannelID: "UCabcdefghijklmnopqrstuv"
        )
        let youtubeHandle = Self.post(
            id: "yt-handle",
            platform: .youtube,
            url: "https://www.youtube.com/watch?v=abcdefghijk",
            authorName: "Sift Lab",
            authorHandle: " @SiftLab "
        )
        let youtubeAuthor = Self.post(
            id: "yt-author",
            platform: .youtube,
            url: "https://www.youtube.com/watch?v=lmnopqrstuv",
            authorName: " Channel Name ",
            authorHandle: ""
        )
        XCTAssertEqual(FeedInterleaver.sourceKey(for: youtubeChannel), "ucabcdefghijklmnopqrstuv")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: youtubeHandle), "siftlab")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: youtubeAuthor), "channel name")

        let rss = Self.post(
            id: "rss-1",
            platform: .rss,
            url: "https://WWW.Blog.Example.COM./feed/item",
            authorName: "Blog",
            authorHandle: "blog"
        )
        let web = Self.post(
            id: "web-1",
            platform: .web,
            url: "https://News.Example.ORG/story",
            authorName: "News",
            authorHandle: "news"
        )
        XCTAssertEqual(FeedInterleaver.sourceKey(for: rss), "blog.example.com")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: web), "news.example.org")

        let hnExternalA = Self.post(
            id: "hn-ext-a",
            platform: .hackernews,
            url: "https://www.paulgraham.com/articles.html",
            authorName: "pg",
            authorHandle: "pg"
        )
        let hnExternalB = Self.post(
            id: "hn-ext-b",
            platform: .hackernews,
            url: "https://paulgraham.com/essays.html",
            authorName: "other",
            authorHandle: "other"
        )
        let hnExternalOther = Self.post(
            id: "hn-ext-other",
            platform: .hackernews,
            url: "https://example.net/item",
            authorName: "pg",
            authorHandle: "pg"
        )
        let hnSelfAda = Self.post(
            id: "hn-self-ada",
            platform: .hackernews,
            url: "https://news.ycombinator.com/item?id=1",
            authorName: "Ada Lovelace",
            authorHandle: "@Ada"
        )
        let hnSelfAdaAgain = Self.post(
            id: "hn-self-ada-2",
            platform: .hackernews,
            url: "https://www.news.ycombinator.com/item?id=2",
            authorName: "Ada Lovelace",
            authorHandle: "ada"
        )
        let hnSelfGrace = Self.post(
            id: "hn-self-grace",
            platform: .hackernews,
            url: "https://news.ycombinator.com/item?id=3",
            authorName: "Grace Hopper",
            authorHandle: "ghopper"
        )
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnExternalA), "paulgraham.com")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnExternalB), "paulgraham.com")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnExternalOther), "example.net")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnSelfAda), "ada")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnSelfAdaAgain), "ada")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: hnSelfGrace), "ghopper")

        let jackA = Self.post(id: "jack-a", platform: .jack, url: "https://example.com/jack/a", authorName: "Jack", authorHandle: "jack")
        let jackB = Self.post(id: "jack-b", platform: .jack, url: "https://other.example/jack/b", authorName: "Jack", authorHandle: "jack")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: jackA), "jack")
        XCTAssertEqual(FeedInterleaver.sourceKey(for: jackB), "jack")
    }

    func testEmptyAndSinglePostInputsAreUnchanged() {
        XCTAssertTrue(FeedInterleaver.interleave([]).isEmpty)
        let only = Self.post(id: "only", platform: .web, url: "https://example.com/only", authorName: "Ada", authorHandle: "ada")
        XCTAssertEqual(FeedInterleaver.interleave([only]).map(\.id), ["only"])
    }

    private func assertNoConsecutiveSameSource(_ posts: [Post], untilRemainderIsSingleSource: Bool) {
        guard posts.count > 1 else { return }
        for index in 1..<posts.count {
            let previous = FeedInterleaver.sourceKey(for: posts[index - 1])
            let current = FeedInterleaver.sourceKey(for: posts[index])
            if previous == current {
                if untilRemainderIsSingleSource {
                    let remainingKeys = Set(posts[index...].map(FeedInterleaver.sourceKey(for:)))
                    XCTAssertEqual(remainingKeys, [previous])
                } else {
                    XCTFail("consecutive same-source posts at \(index - 1) and \(index)")
                }
            }
        }
    }

    fileprivate static func post(
        id: String,
        platform: Platform,
        url: String,
        authorName: String,
        authorHandle: String,
        youtubeChannelID: String? = nil,
        leadID: String? = nil
    ) -> Post {
        Post(
            id: id,
            platform: platform,
            url: URL(string: url)!,
            authorName: authorName,
            authorHandle: authorHandle,
            youtubeChannelID: youtubeChannelID,
            summary: "Summary",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100),
            leadID: leadID,
            provenanceLabel: leadID == nil ? nil : "From a site you opened"
        )
    }
}

@MainActor
final class FeedInterleaverAppModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testPlatformFilteredViewsInterleaveInsideRecomputeVisiblePosts() {
        let model = makeModel()
        model.posts = [
            FeedInterleaverTests.post(id: "yt-a1", platform: .youtube, url: "https://www.youtube.com/watch?v=aaaaaaaaaaa", authorName: "A", authorHandle: "@alpha", youtubeChannelID: "UCaaaaaaaaaaaaaaaaaaaaaa"),
            FeedInterleaverTests.post(id: "yt-a2", platform: .youtube, url: "https://www.youtube.com/watch?v=bbbbbbbbbbb", authorName: "A", authorHandle: "@alpha", youtubeChannelID: "UCaaaaaaaaaaaaaaaaaaaaaa"),
            FeedInterleaverTests.post(id: "web-1", platform: .web, url: "https://example.com/1", authorName: "Web", authorHandle: "web"),
            FeedInterleaverTests.post(id: "yt-b1", platform: .youtube, url: "https://www.youtube.com/watch?v=ccccccccccc", authorName: "B", authorHandle: "@beta", youtubeChannelID: "UCbbbbbbbbbbbbbbbbbbbbbb"),
            FeedInterleaverTests.post(id: "yt-a3", platform: .youtube, url: "https://www.youtube.com/watch?v=ddddddddddd", authorName: "A", authorHandle: "@alpha", youtubeChannelID: "UCaaaaaaaaaaaaaaaaaaaaaa"),
        ]

        XCTAssertEqual(model.posts.map(\.id), ["yt-a1", "yt-a2", "web-1", "yt-b1", "yt-a3"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["yt-a1", "web-1", "yt-a2", "yt-b1", "yt-a3"])

        model.setFeedFilter(.platform(.youtube))
        XCTAssertEqual(model.posts.map(\.id), ["yt-a1", "yt-a2", "web-1", "yt-b1", "yt-a3"])
        XCTAssertEqual(model.visiblePosts.map(\.id), ["yt-a1", "yt-b1", "yt-a2", "yt-a3"])
        XCTAssertEqual(model.visiblePosts.first?.id, "yt-a1")
        XCTAssertEqual(
            model.visiblePosts.filter { $0.youtubeChannelID == "UCaaaaaaaaaaaaaaaaaaaaaa" }.map(\.id),
            ["yt-a1", "yt-a2", "yt-a3"]
        )
    }

    func testPerLeadKeptPostCapKeepsAtMostThreeNewestKeptItems() async throws {
        let candidates = (1...8).map { index in
            CandidatePost(
                platform: .rss,
                title: "Lead story \(index)",
                url: URL(string: "https://blog.example.com/lead-\(index)")!,
                author: "Lead Blog",
                publishedAt: Date(timeIntervalSince1970: TimeInterval(1_798_200_000 + (8 - index)))
            )
        }
        let leadFetcher = FixedExpansionLeadFetcher(
            result: ExpansionLeadFetchResult(candidates: candidates)
        )
        let engine = KeepAllLeadEngine()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            decisionEngine: engine,
            leadFetcher: leadFetcher,
            leadRelevanceFilter: engine
        )
        try await signIn(model)
        model.leadLedger.upsert(
            ExpansionLead(
                id: "rss:https://blog.example.com/feed.xml",
                kind: .rssFeed,
                value: "https://blog.example.com/feed.xml",
                provenancePostID: "p1",
                provenanceLabel: "example.com",
                weight: 1.0,
                lastEngagedAt: Date()
            )
        )

        await model.fetchLeadsDuringManualRefresh(session: model.settingsGeneration)

        XCTAssertEqual(AppModel.maxKeptPostsPerLeadFetch, 3)
        XCTAssertEqual(model.pendingPosts.count, 3)
        XCTAssertLessThanOrEqual(model.pendingPosts.count, AppModel.maxKeptPostsPerLeadFetch)
        XCTAssertEqual(
            model.pendingPosts.map(\.title),
            ["Lead story 1", "Lead story 2", "Lead story 3"]
        )
        XCTAssertTrue(model.posts.isEmpty)
    }
}

private struct KeepAllLeadEngine: PostDecisionEngine {
    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        _ = instructions
        return candidates.map { CandidateDecision(candidate: $0, keep: true, summary: $0.title) }
    }
}

private struct FixedExpansionLeadFetcher: ExpansionLeadFetching {
    let result: ExpansionLeadFetchResult

    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        _ = lead
        return Array(result.candidates.prefix(limit))
    }

    func fetchLead(for lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        _ = lead
        return ExpansionLeadFetchResult(
            candidates: Array(result.candidates.prefix(limit)),
            validators: result.validators,
            notModified: result.notModified
        )
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        return "<html></html>"
    }
}
