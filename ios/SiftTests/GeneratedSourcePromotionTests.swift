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

@MainActor
final class GeneratedSourcePromotionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testLegacyFeedSourceJSONWithoutOriginDecodesAsManual() throws {
        let json = """
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "kind": "x",
          "identifier": "@openai",
          "isEnabled": true
        }
        """
        let decoded = try JSONDecoder().decode(FeedSource.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.identifier, "@openai")
        XCTAssertEqual(decoded.origin, .manual)
        XCTAssertFalse(decoded.isGenerated)

        let generated = FeedSource(kind: .youtube, identifier: "@mkbhd", origin: .generated)
        let encoded = try JSONEncoder().encode(generated)
        let roundTrip = try JSONDecoder().decode(FeedSource.self, from: encoded)
        XCTAssertEqual(roundTrip.origin, .generated)
        XCTAssertTrue(roundTrip.isGenerated)
    }

    func testLegacySavedSourcesWithoutOriginLoadAsManual() throws {
        let suite = "sift.sources.origin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let legacy = """
        [
          {
            "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            "kind": "hackernews",
            "identifier": "Top",
            "isEnabled": true
          }
        ]
        """
        defaults.set(Data(legacy.utf8), forKey: UserDefaultsSettingsPersistence.feedSourcesKey(forUserID: "joel"))
        let store = SettingsStore(
            persistence: UserDefaultsSettingsPersistence(defaults: defaults),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let loaded = store.feedSources(forUserID: "joel")
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].identifier, "Top")
        XCTAssertEqual(loaded[0].origin, .manual)
    }

    func testPromotionRequiresTwoDistinctPosts() {
        let onePost = ExpansionLead(
            id: "x:openai",
            kind: .xAuthor,
            value: "openai",
            provenancePostID: "p1",
            provenanceLabel: "From an X author you engaged with",
            weight: 0.70,
            lastEngagedAt: Date()
        )
        XCTAssertFalse(LeadSourcePromotion.shouldPromote(onePost))

        var twoPosts = onePost
        twoPosts.provenancePostIDs = ["p1", "p2"]
        XCTAssertTrue(LeadSourcePromotion.shouldPromote(twoPosts))

        var repeated = onePost
        repeated.provenancePostIDs = ["p1", "p1"]
        XCTAssertFalse(LeadSourcePromotion.shouldPromote(repeated))

        let github = ExpansionLead(
            id: "github:yobrosoft/sift",
            kind: .githubRepo,
            value: "yobrosoft/sift",
            provenancePostID: "p1",
            provenanceLabel: "From a GitHub link you opened",
            weight: 0.70,
            lastEngagedAt: Date(),
            provenancePostIDs: ["p1", "p2"]
        )
        XCTAssertFalse(LeadSourcePromotion.shouldPromote(github))
    }

    func testXAuthorLeadExtractsAndPromotesAfterTwoDistinctPosts() async throws {
        let fetcher = RecordingExpansionLeadFetcher()
        let model = try await makeSignedInModel(leadFetcher: fetcher)

        model.recordEngagementForTesting(Self.xPost(id: "x-1", handle: "@OpenAI"), kind: .openedLink)
        await waitUntil {
            model.expansionLeadsForTesting.contains(where: { $0.id == "x:openai" })
        }
        XCTAssertEqual(model.expansionLeadsForTesting.first(where: { $0.id == "x:openai" })?.provenancePostIDs, ["x-1"])
        XCTAssertFalse(model.feedSources.contains(where: { $0.identifier == "@openai" }))

        model.recordEngagementForTesting(Self.xPost(id: "x-1", handle: "@OpenAI"), kind: .boost)
        await waitUntil { model.engagementEventsForTesting.count == 2 }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(model.feedSources.contains(where: { $0.kind == .x && $0.identifier == "@openai" }))

        model.recordEngagementForTesting(Self.xPost(id: "x-2", handle: "OpenAI"), kind: .dwell)
        await waitUntil {
            model.feedSources.contains(where: { $0.kind == .x && $0.identifier == "@openai" && $0.origin == .generated })
        }
        XCTAssertEqual(
            model.feedSources.first(where: { $0.identifier == "@openai" })?.origin,
            .generated
        )
        XCTAssertEqual(
            Set(model.expansionLeadsForTesting.first(where: { $0.id == "x:openai" })?.provenancePostIDs ?? []),
            Set(["x-1", "x-2"])
        )
    }

    func testReplyParentAuthorLeadIsCreatedOnEngagement() async throws {
        let model = try await makeSignedInModel(leadFetcher: RecordingExpansionLeadFetcher())
        let post = Post(
            id: "x-reply-1",
            platform: .x,
            url: URL(string: "https://x.com/ada/status/9")!,
            authorName: "Ada Lovelace",
            authorHandle: "@ada",
            summary: "Reply",
            publishedAt: Date(),
            curatedAt: Date(),
            replyTo: ReplyContext(
                authorName: "Grace Hopper",
                authorHandle: "@GHopper",
                text: "Keep ranking on device."
            )
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await waitUntil {
            let ids = Set(model.expansionLeadsForTesting.map(\.id))
            return ids.contains("x:ada") && ids.contains("x:ghopper")
        }
        XCTAssertTrue(model.expansionLeadsForTesting.contains(where: { $0.id == "x:ghopper" && $0.kind == .xAuthor }))
    }

    func testBrandNewLeadIsTrickleFetchedAheadOfOlderDueLeads() async throws {
        let fetcher = RecordingExpansionLeadFetcher()
        let model = try await makeSignedInModel(leadFetcher: fetcher)
        let now = Date()
        for index in 0..<EngagementLimits.maxLeadsPerFetchCycle {
            model.leadLedger.upsert(
                ExpansionLead(
                    id: "github:owner/old\(index)",
                    kind: .githubRepo,
                    value: "owner/old\(index)",
                    provenancePostID: "old-\(index)",
                    provenanceLabel: "From a GitHub link you opened",
                    weight: 1.0,
                    lastEngagedAt: now
                )
            )
        }

        let post = Post(
            id: "gh-new",
            platform: .web,
            url: URL(string: "https://github.com/yobrosoft/sift")!,
            authorName: "Yobrosoft",
            authorHandle: "yobrosoft",
            summary: "Repo",
            publishedAt: now,
            curatedAt: now
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        await waitUntilAsync {
            await fetcher.fetchedLeadIDs.contains("github:yobrosoft/sift")
        }
        let fetched = await fetcher.fetchedLeadIDs
        XCTAssertTrue(fetched.contains("github:yobrosoft/sift"))
        XCTAssertLessThanOrEqual(fetched.count, EngagementLimits.maxLeadsPerFetchCycle)
    }

    func testManualRefreshFetchesDueLeads() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let leadFetcher = RecordingExpansionLeadFetcher()
        let sourceFetcher = MockFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [], errors: [])
        )
        let engine = MockDecisionEngine(decisions: [])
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
            feedSourceFetcher: sourceFetcher,
            decisionEngine: engine,
            leadFetcher: leadFetcher,
            leadRelevanceFilter: engine
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "joel"
        )
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
        model.leadLedger.upsert(
            ExpansionLead(
                id: "github:yobrosoft/sift",
                kind: .githubRepo,
                value: "yobrosoft/sift",
                provenancePostID: "p1",
                provenanceLabel: "From a GitHub link you opened",
                weight: 1.0,
                lastEngagedAt: Date()
            )
        )

        await model.requestRefresh()
        await waitUntilAsync {
            await leadFetcher.fetchedLeadIDs.contains("github:yobrosoft/sift")
        }
        let fetched = await leadFetcher.fetchedLeadIDs
        XCTAssertTrue(fetched.contains("github:yobrosoft/sift"))
        XCTAssertFalse(model.isRefreshing)
    }

    func testManualRemovalOfGeneratedSourceSuppressesReaddition() async throws {
        let model = try await makeSignedInModel(leadFetcher: RecordingExpansionLeadFetcher())
        model.recordEngagementForTesting(Self.xPost(id: "x-a", handle: "@sama"), kind: .openedLink)
        model.recordEngagementForTesting(Self.xPost(id: "x-b", handle: "@sama"), kind: .boost)
        await waitUntil {
            model.feedSources.contains(where: { $0.identifier == "@sama" && $0.origin == .generated })
        }
        guard let generated = model.feedSources.first(where: { $0.identifier == "@sama" }) else {
            return XCTFail("expected generated source")
        }

        model.deleteSource(id: generated.id)
        XCTAssertFalse(model.feedSources.contains(where: { $0.identifier == "@sama" }))
        XCTAssertTrue(model.leadLedger.isDismissed("x:sama"))

        model.recordEngagementForTesting(Self.xPost(id: "x-c", handle: "@sama"), kind: .openedLink)
        model.recordEngagementForTesting(Self.xPost(id: "x-d", handle: "@sama"), kind: .boost)
        await waitUntil { model.engagementEventsForTesting.count >= 4 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(model.feedSources.contains(where: { $0.identifier == "@sama" }))

        let manual = try model.addSource(kind: .x, identifier: "@sama")
        XCTAssertEqual(manual.origin, .manual)
        XCTAssertEqual(model.feedSources.first(where: { $0.identifier == "@sama" })?.origin, .manual)
    }

    private func makeSignedInModel(
        leadFetcher: any ExpansionLeadFetching
    ) async throws -> AppModel {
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
            leadFetcher: leadFetcher,
            leadRelevanceFilter: MockDecisionEngine(decisions: [])
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "joel"
        )
        return model
    }

    private static func xPost(id: String, handle: String) -> Post {
        Post(
            id: id,
            platform: .x,
            url: URL(string: "https://x.com/\(handle.replacingOccurrences(of: "@", with: ""))/status/\(id)")!,
            authorName: handle,
            authorHandle: handle,
            summary: "Post \(id)",
            publishedAt: Date(),
            curatedAt: Date()
        )
    }
}

private actor RecordingExpansionLeadFetcher: ExpansionLeadFetching {
    private(set) var fetchedLeadIDs: [String] = []

    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        _ = limit
        fetchedLeadIDs.append(lead.id)
        return []
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        return "<html></html>"
    }
}

@MainActor
private func waitUntilAsync(
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        await Task.yield()
    }
    let passed = await condition()
    XCTAssertTrue(passed, file: file, line: line)
}
