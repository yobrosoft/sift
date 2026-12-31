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
final class ProgressiveRefreshTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testFirstDecisionChunkMergesBeforeLaterChunkCompletes() async throws {
        stubEmptyBackend()

        let first = candidate(title: "First story", url: "https://example.com/first", publishedAt: 1_798_200_200)
        let second = candidate(title: "Second story", url: "https://example.com/second", publishedAt: 1_798_200_100)
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: [first, second], errors: [])]
        )
        let engine = ProgressiveMockDecisionEngine(holdAfterDecideCount: 1)
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            model.posts.contains(where: { $0.title == "First story" })
        }
        XCTAssertEqual(model.posts.map(\.title), ["First story"])
        XCTAssertTrue(model.isRefreshing)
        XCTAssertFalse(model.posts.contains(where: { $0.title == "Second story" }))

        await engine.release()
        await refresh.value

        XCTAssertEqual(Set(model.posts.map(\.title)), Set(["First story", "Second story"]))
        XCTAssertEqual(Set(model.posts.map(\.curatedAt)).count, 1)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.bannerError)
    }

    func testCancellationAfterMergedChunkKeepsPostsAndRestoresLock() async throws {
        stubEmptyBackend()

        let first = candidate(title: "Kept story", url: "https://example.com/kept")
        let second = candidate(title: "Held story", url: "https://example.com/held")
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: [first, second], errors: [])]
        )
        let engine = ProgressiveMockDecisionEngine(holdAfterDecideCount: 1)
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            model.posts.contains(where: { $0.title == "Kept story" })
        }

        model.cancelOnDeviceRefresh(clearStatus: true)
        await engine.release()
        await refresh.value

        XCTAssertEqual(model.posts.map(\.title), ["Kept story"])
        XCTAssertFalse(model.posts.contains(where: { $0.title == "Held story" }))
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.refreshStatus)
    }

    func testSignOutInvalidatesInFlightProgressiveDecisions() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let first = candidate(title: "Fast story", url: "https://example.com/fast")
        let stale = candidate(title: "Stale story", url: "https://example.com/stale")
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: [first, stale], errors: [])]
        )
        let engine = ProgressiveMockDecisionEngine(holdAfterDecideCount: 1)
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            model.posts.contains(where: { $0.title == "Fast story" })
                || model.posts.contains(where: { $0.title == "Stale story" })
        }

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertTrue(model.posts.isEmpty)

        await engine.release()
        await refresh.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)
    }

    func testPlatformCapAndAffinityBudgetAreAppliedGloballyBeforeDecisions() async throws {
        stubEmptyBackend()

        let high = FeedSource(
            kind: .hackernews,
            identifier: "Top",
            affinityScore: 900_000
        )
        let lowA = FeedSource(
            kind: .youtube,
            identifier: "UCaaaaaaaaaaaaaaaaaaaaaa",
            affinityScore: 100_000
        )
        let lowB = FeedSource(
            kind: .youtube,
            identifier: "UCbbbbbbbbbbbbbbbbbbbbbb",
            affinityScore: 100_000
        )
        let lowC = FeedSource(
            kind: .youtube,
            identifier: "UCcccccccccccccccccccccc",
            affinityScore: 100_000
        )

        var candidates: [CandidatePost] = []
        for source in [lowA, lowB, lowC] {
            for index in 0..<4 {
                candidates.append(
                    CandidatePost(
                        platform: .youtube,
                        title: "YT \(source.identifier.suffix(2)) \(index)",
                        url: URL(string: "https://example.com/\(source.identifier)-\(index)")!,
                        publishedAt: Date(timeIntervalSince1970: TimeInterval(1_798_200_000 + index)),
                        sourceID: source.id
                    )
                )
            }
        }
        for index in 0..<8 {
            candidates.append(
                CandidatePost(
                    platform: .hackernews,
                    title: "HN \(index)",
                    url: URL(string: "https://example.com/hn-\(index)")!,
                    publishedAt: Date(timeIntervalSince1970: TimeInterval(1_798_100_000 + index)),
                    sourceID: high.id
                )
            )
        }

        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [
                FeedSourceFetchResult(candidates: Array(candidates.prefix(12)), errors: []),
                FeedSourceFetchResult(candidates: Array(candidates.suffix(8)), errors: []),
            ]
        )
        let engine = ProgressiveMockDecisionEngine()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        try store.saveFeedSources([high, lowA, lowB, lowC], forUserID: "joel")
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            decisionEngine: engine
        )
        try await signIn(model)
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let seen = await engine.seenCandidates
        XCTAssertEqual(seen.count, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertEqual(seen.filter { $0.platform == .youtube }.count, FeedDiversityLimits.maxCandidatesPerPlatform)
        XCTAssertEqual(seen.filter { $0.platform == .hackernews }.count, 8)
        XCTAssertEqual(seen.prefix(4).map(\.platform), Array(repeating: Platform.hackernews, count: 4))
        XCTAssertTrue(seen.contains(where: { $0.title.hasPrefix("HN") }))
        XCTAssertFalse(model.isRefreshing)
    }

    func testProgressiveRefreshDoesNotAbortOverlappingLeadFetch() async throws {
        stubEmptyBackend()

        let refreshCandidate = candidate(title: "Refresh story", url: "https://example.com/refresh")
        let leadCandidate = CandidatePost(
            platform: .rss,
            title: "Lead story",
            url: URL(string: "https://blog.example.com/lead")!,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_300)
        )
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: [refreshCandidate], errors: [])]
        )
        let engine = ProgressiveMockDecisionEngine()
        let leadFetcher = HoldableExpansionLeadFetcher(
            result: ExpansionLeadFetchResult(
                candidates: [leadCandidate],
                validators: SourceHTTPValidators(etag: "\"lead-1\"", lastModified: "Wed, 21 Oct 2015 07:28:00 GMT")
            )
        )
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
            feedSourceFetcher: fetcher,
            decisionEngine: engine,
            leadFetcher: leadFetcher,
            leadRelevanceFilter: engine
        )
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)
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

        await leadFetcher.setHoldUntilReleased(true)
        let session = model.settingsGeneration
        let leadTask = Task { await model.fetchLeadsDuringManualRefresh(session: session) }
        await waitUntilAsync {
            await leadFetcher.started
        }

        await model.requestRefresh()
        XCTAssertTrue(model.posts.contains(where: { $0.title == "Refresh story" }))

        await leadFetcher.release()
        await leadTask.value

        let lead = model.leadLedger.lead(id: "rss:https://blog.example.com/feed.xml")
        XCTAssertEqual(lead?.etag, "\"lead-1\"")
        XCTAssertEqual(lead?.lastModified, "Wed, 21 Oct 2015 07:28:00 GMT")
        XCTAssertTrue(
            model.pendingPosts.contains(where: { $0.title == "Lead story" })
                || model.posts.contains(where: { $0.title == "Lead story" })
        )
    }

    private func stubEmptyBackend() {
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
    }

    private func candidate(
        title: String,
        url: String,
        publishedAt: TimeInterval = 1_798_200_000
    ) -> CandidatePost {
        CandidatePost(
            platform: .hackernews,
            title: title,
            url: URL(string: url)!,
            publishedAt: Date(timeIntervalSince1970: publishedAt)
        )
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        _ condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            await Task.yield()
        }
        let matched = await condition()
        XCTAssertTrue(matched)
    }
}

actor ProgressiveMockFeedSourceFetcher: FeedSourceFetching {
    private let batches: [FeedSourceFetchResult]
    private(set) var fetchCount = 0

    init(batches: [FeedSourceFetchResult]) {
        self.batches = batches
    }

    func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        fetchCount += 1
        _ = sources
        _ = limit
        try Task.checkCancellation()
        var candidates: [CandidatePost] = []
        var errors: [SourceFetchFailure] = []
        for batch in batches {
            candidates.append(contentsOf: batch.candidates)
            errors.append(contentsOf: batch.errors)
        }
        return FeedSourceFetchResult(
            candidates: FeedSourceFetcher.deduplicated(candidates),
            errors: errors
        )
    }
}

actor ProgressiveMockDecisionEngine: PostDecisionEngine {
    private let holdAfterDecideCount: Int?
    private(set) var decideCount = 0
    private(set) var seenCandidates: [CandidatePost] = []
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(holdAfterDecideCount: Int? = nil) {
        self.holdAfterDecideCount = holdAfterDecideCount
    }

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        decideCount += 1
        seenCandidates.append(contentsOf: candidates)
        _ = instructions
        if let holdAfterDecideCount, decideCount > holdAfterDecideCount {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if released || Task.isCancelled {
                        continuation.resume()
                        return
                    }
                    self.continuation = continuation
                }
            } onCancel: {
                Task { await self.release() }
            }
            try Task.checkCancellation()
        }
        return candidates.map {
            CandidateDecision(candidate: $0, keep: true, summary: $0.title)
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

actor HoldableExpansionLeadFetcher: ExpansionLeadFetching {
    private let result: ExpansionLeadFetchResult
    private(set) var started = false
    private var holdUntilReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(result: ExpansionLeadFetchResult) {
        self.result = result
    }

    func setHoldUntilReleased(_ hold: Bool) {
        holdUntilReleased = hold
    }

    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        try await fetchLead(for: lead, limit: limit).candidates
    }

    func fetchLead(for lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        _ = lead
        _ = limit
        started = true
        if holdUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if !holdUntilReleased || Task.isCancelled {
                        continuation.resume()
                        return
                    }
                    self.continuation = continuation
                }
            } onCancel: {
                Task { await self.release() }
            }
        }
        try Task.checkCancellation()
        return result
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        return "<html></html>"
    }

    func release() {
        holdUntilReleased = false
        continuation?.resume()
        continuation = nil
    }
}
