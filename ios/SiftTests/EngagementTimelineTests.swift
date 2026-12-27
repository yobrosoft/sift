import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class EngagementTimelineTests: XCTestCase {
    func testGitHubRSSAndYouTubeLeadExtraction() {
        let github = LeadExtractor.githubRepo(
            from: URL(string: "https://github.com/Yobrosoft/Sift.git/issues/41")!
        )
        XCTAssertEqual(github, "yobrosoft/sift")
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/settings/profile")!))
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/topics/swift")!))
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/explore")!))
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/orgs/apple")!))
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/search?q=sift")!))
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com/yobrosoft")!))

        let html = """
        <html><head>
        <link href="/feed.xml" type="application/rss+xml" rel="alternate">
        <link rel='alternate' type='application/atom+xml' href='https://cdn.example.com/atom.xml'>
        </head></html>
        """
        let pageURL = URL(string: "https://blog.example.com/posts/hello")!
        let feed = LeadExtractor.discoverFeedURL(in: html, pageURL: pageURL)
        XCTAssertEqual(feed?.absoluteString, "https://blog.example.com/feed.xml")

        let reversed = """
        <link type="application/atom+xml; charset=utf-8" href="../atom.xml" rel="alternate">
        """
        XCTAssertEqual(
            LeadExtractor.discoverFeedURL(in: reversed, pageURL: pageURL)?.absoluteString,
            "https://blog.example.com/atom.xml"
        )

        XCTAssertEqual(
            LeadExtractor.youtubeChannel(from: URL(string: "https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ")!),
            "UCBJycsmduvYEL83R_U4JriQ"
        )
        XCTAssertEqual(
            LeadExtractor.youtubeChannel(from: URL(string: "https://www.youtube.com/@MKBHD")!),
            "@mkbhd"
        )
        XCTAssertEqual(
            LeadExtractor.youtubeChannel(fromHTML: #"<meta itemprop="channelId" content="UCBJycsmduvYEL83R_U4JriQ"><script>"channelId":"UCBJycsmduvYEL83R_U4JriQ"</script>"#),
            "UCBJycsmduvYEL83R_U4JriQ"
        )

        let post = Self.post(
            id: "p1",
            url: "https://github.com/yobrosoft/sift/releases",
            body: "Watch https://www.youtube.com/@mkbhd and read the notes."
        )
        let leads = LeadExtractor.leads(from: post, html: html, pageURL: pageURL)
        XCTAssertEqual(Set(leads.map(\.kind)), Set([.githubRepo, .rssFeed, .youtubeChannel]))
    }

    func testDeterministicLeadIDs() {
        XCTAssertEqual(LeadExtractor.githubLeadID(ownerRepo: "Yobrosoft/Sift"), "github:yobrosoft/sift")
        XCTAssertEqual(
            LeadExtractor.githubLeadID(ownerRepo: LeadExtractor.githubRepo(from: URL(string: "https://github.com/yobrosoft/sift/")!)!),
            "github:yobrosoft/sift"
        )

        let feed = URL(string: "https://Blog.Example.com/feed.xml/")!
        XCTAssertEqual(LeadExtractor.rssLeadID(feedURL: feed), "rss:https://blog.example.com/feed.xml")

        XCTAssertEqual(LeadExtractor.youtubeLeadID(channel: "UCBJycsmduvYEL83R_U4JriQ"), "youtube:UCBJycsmduvYEL83R_U4JriQ")
        XCTAssertEqual(LeadExtractor.youtubeLeadID(channel: "@MKBHD"), "youtube:@mkbhd")
        XCTAssertEqual(LeadExtractor.youtubeLeadID(channel: "mkbhd"), "youtube:@mkbhd")
    }

    func testDismissedLeadGuardBlocksRediscovery() {
        var ledger = LeadLedger()
        let lead = ExpansionLead(
            id: "github:yobrosoft/sift",
            kind: .githubRepo,
            value: "yobrosoft/sift",
            provenancePostID: "p1",
            provenanceLabel: "From a GitHub link you opened",
            weight: 0.70,
            lastEngagedAt: Date(timeIntervalSince1970: 1_798_200_000)
        )
        XCTAssertEqual(ledger.upsert(lead)?.dismissed, false)
        ledger.dismiss(id: lead.id, seed: lead)
        XCTAssertTrue(ledger.isDismissed(lead.id))
        XCTAssertEqual(ledger.lead(id: lead.id)?.dismissed, true)
        XCTAssertEqual(ledger.lead(id: lead.id)?.weight, 0)

        var revived = lead
        revived.dismissed = false
        revived.weight = 1.0
        let after = ledger.upsert(revived)
        XCTAssertEqual(after?.dismissed, true)
        XCTAssertEqual(ledger.lead(id: lead.id)?.dismissed, true)
        XCTAssertEqual(ledger.lead(id: lead.id)?.weight, 0)
        XCTAssertTrue(ledger.activeLeads.isEmpty)
    }

    func testEngagementWeightsAndFastScrollIgnore() {
        XCTAssertEqual(EngagementKind.openedLink.weight, 0.70)
        XCTAssertEqual(EngagementKind.watchedVideo.weight, 0.60)
        XCTAssertEqual(EngagementKind.dwell.weight, 0.30)
        XCTAssertEqual(EngagementKind.lightboxZoom.weight, 0.30)
        XCTAssertEqual(EngagementKind.boost.weight, 1.00)
        XCTAssertNil(EngagementKind.dismiss.weight)

        XCTAssertNil(EngagementCapture.dwellKind(visibleDuration: 0.4))
        XCTAssertNil(EngagementCapture.dwellKind(visibleDuration: 0.99))
        XCTAssertTrue(EngagementCapture.shouldCancelDwell(visibleDuration: 0.5))
        XCTAssertNil(EngagementCapture.dwellKind(visibleDuration: 4))
        XCTAssertEqual(EngagementCapture.dwellKind(visibleDuration: 10), .dwell)
        XCTAssertNil(EngagementCapture.videoKind(playDuration: 15))
        XCTAssertEqual(EngagementCapture.videoKind(playDuration: 15.1), .watchedVideo)
    }

    func testFilterGateAndCanonicalDedupeBeforePendingPosts() async throws {
        let lead = ExpansionLead(
            id: "rss:https://blog.example.com/feed.xml",
            kind: .rssFeed,
            value: "https://blog.example.com/feed.xml",
            provenancePostID: "p1",
            provenanceLabel: "From a site you opened",
            weight: 0.70,
            lastEngagedAt: Date()
        )
        let visible = Self.post(id: "visible", url: "https://blog.example.com/kept")
        let local = Self.post(id: "local-1", url: "https://blog.example.com/local")
        let pending = Self.post(id: "pending-1", url: "https://blog.example.com/pending")
        let candidates = [
            Self.candidate(title: "Already visible", url: "https://blog.example.com/kept?utm_source=rss"),
            Self.candidate(title: "Already local", url: "https://blog.example.com/local"),
            Self.candidate(title: "Already pending", url: "https://blog.example.com/pending"),
            Self.candidate(title: "Rejected", url: "https://blog.example.com/skip"),
            Self.candidate(title: "Fresh match", url: "https://blog.example.com/fresh"),
        ]
        let engine = RecordingDecisionEngine { candidate, _ in
            CandidateDecision(
                candidate: candidate,
                keep: candidate.title == "Fresh match",
                summary: candidate.title
            )
        }

        let nextPending = try await LeadFilterGate.enqueueFiltered(
            candidates: candidates,
            lead: lead,
            instructions: "Keep fresh match posts.",
            visible: [visible],
            localPosts: [local],
            pendingPosts: [pending],
            engine: engine
        )
        XCTAssertEqual(nextPending.map(\.url.absoluteString), [
            "https://blog.example.com/fresh",
            "https://blog.example.com/pending",
        ])
        let decided = await engine.titles
        XCTAssertEqual(Set(decided), Set(["Rejected", "Fresh match"]))

        var dismissed = lead
        dismissed.dismissed = true
        let blocked = try await LeadFilterGate.enqueueFiltered(
            candidates: candidates,
            lead: dismissed,
            instructions: "Keep fresh match posts.",
            visible: [visible],
            localPosts: [local],
            pendingPosts: [pending],
            engine: engine
        )
        XCTAssertEqual(blocked.map(\.id), ["pending-1"])
        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 1)
    }

    func testDeterministicFallbackWhenPrimaryUnavailable() async throws {
        let filter = LeadRelevanceFilter(
            primary: UnavailableDecisionEngine(),
            fallback: DeterministicDecisionEngine()
        )
        let candidate = Self.candidate(title: "On-device curator notes", url: "https://example.com/curator")
        let decisions = try await filter.decide(
            candidates: [candidate],
            instructions: "Keep posts about curator tools."
        )
        XCTAssertEqual(decisions.count, 1)
        XCTAssertTrue(decisions[0].keep)
    }

    func testEngagementPersistenceIsIsolatedPerUser() throws {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence)
        let event = EngagementEvent(
            postID: "p1",
            canonicalURL: "https://example.com/p1",
            kind: .openedLink
        )
        try store.saveEngagementSnapshot(
            EngagementSnapshot(events: [event], leads: [], dismissedPostIDs: ["p1"]),
            forUserID: "joel"
        )
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").events.count, 1)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "other").events.isEmpty)
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["p1"])
    }

    func testRSSAndAtomFeedParsing() throws {
        let rss = """
        <?xml version="1.0"?>
        <rss version="2.0"><channel>
          <item>
            <title>Hello RSS</title>
            <link>https://blog.example.com/hello</link>
            <description>First post</description>
            <pubDate>Fri, 25 Dec 2026 12:00:00 +0000</pubDate>
          </item>
        </channel></rss>
        """
        let rssPosts = try RSSFeedParser.parse(Data(rss.utf8), sourceID: nil, limit: 5)
        XCTAssertEqual(rssPosts.first?.title, "Hello RSS")
        XCTAssertEqual(rssPosts.first?.url.absoluteString, "https://blog.example.com/hello")
        XCTAssertEqual(rssPosts.first?.platform, .rss)

        let atom = """
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>Hello Atom</title>
            <link rel="alternate" href="https://blog.example.com/atom-hello"/>
            <updated>2026-12-25T12:00:00Z</updated>
            <summary>Atom post</summary>
          </entry>
        </feed>
        """
        let atomPosts = try RSSFeedParser.parse(Data(atom.utf8), sourceID: nil, limit: 5)
        XCTAssertEqual(atomPosts.first?.title, "Hello Atom")
        XCTAssertEqual(atomPosts.first?.url.absoluteString, "https://blog.example.com/atom-hello")
    }

    private static func post(id: String, url: String, body: String? = nil) -> Post {
        Post(
            id: id,
            platform: .web,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            body: body,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
    }

    private static func candidate(title: String, url: String) -> CandidatePost {
        CandidatePost(
            platform: .rss,
            title: title,
            url: URL(string: url)!,
            body: title
        )
    }
}

private actor RecordingDecisionEngine: PostDecisionEngine {
    private let handler: @Sendable (CandidatePost, String) -> CandidateDecision
    private(set) var titles: [String] = []
    private(set) var decideCount = 0

    init(handler: @escaping @Sendable (CandidatePost, String) -> CandidateDecision) {
        self.handler = handler
    }

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        decideCount += 1
        titles.append(contentsOf: candidates.map(\.title))
        return candidates.map { handler($0, instructions) }
    }
}

private struct UnavailableDecisionEngine: PostDecisionEngine {
    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        throw DecisionEngineError.unavailable(reason: "Apple Intelligence is turned off on this device.")
    }
}
