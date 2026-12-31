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

    func testFastBatchMergesBeforeSlowBatchCompletes() async throws {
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

        let fast = CandidatePost(
            platform: .hackernews,
            title: "Fast story",
            url: URL(string: "https://example.com/fast")!,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
        let slow = CandidatePost(
            platform: .youtube,
            title: "Slow story",
            url: URL(string: "https://example.com/slow")!,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_200)
        )
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [
                FeedSourceFetchResult(candidates: [fast], errors: []),
                FeedSourceFetchResult(candidates: [slow], errors: []),
            ],
            holdLastBatch: true
        )
        let engine = ProgressiveMockDecisionEngine()
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .youtube, identifier: "@mkbhd")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            model.posts.contains(where: { $0.title == "Fast story" })
        }
        XCTAssertEqual(model.posts.map(\.title), ["Fast story"])
        XCTAssertTrue(model.isRefreshing)
        XCTAssertFalse(model.posts.contains(where: { $0.title == "Slow story" }))

        await fetcher.releaseLastBatch()
        await refresh.value

        XCTAssertEqual(Set(model.posts.map(\.title)), Set(["Fast story", "Slow story"]))
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.bannerError)
    }

    func testCancellationRestoresLoadingStateCleanly() async throws {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let candidate = CandidatePost(
            platform: .hackernews,
            title: "Held story",
            url: URL(string: "https://example.com/held")!
        )
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: [candidate], errors: [])],
            holdLastBatch: true
        )
        let engine = ProgressiveMockDecisionEngine()
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let started = await fetcher.startedCount
            return started == 1 && model.isRefreshing
        }

        model.cancelOnDeviceRefresh(clearStatus: true)
        await fetcher.releaseLastBatch()
        await refresh.value

        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.refreshStatus)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testSignOutInvalidatesInFlightProgressiveBatches() async throws {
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

        let fast = CandidatePost(
            platform: .hackernews,
            title: "Fast story",
            url: URL(string: "https://example.com/fast")!
        )
        let stale = CandidatePost(
            platform: .youtube,
            title: "Stale story",
            url: URL(string: "https://example.com/stale")!
        )
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [
                FeedSourceFetchResult(candidates: [fast], errors: []),
                FeedSourceFetchResult(candidates: [stale], errors: []),
            ],
            holdLastBatch: true
        )
        let engine = ProgressiveMockDecisionEngine()
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .youtube, identifier: "@mkbhd")
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            model.posts.contains(where: { $0.title == "Fast story" })
        }

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertTrue(model.posts.isEmpty)

        await fetcher.releaseLastBatch()
        await refresh.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertFalse(model.posts.contains(where: { $0.title == "Stale story" }))
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)
    }

    func testModelInputIsCappedBeforeDecisionEngine() async throws {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let sourceID = UUID()
        let candidates = (0..<30).map { index in
            CandidatePost(
                platform: .hackernews,
                title: "Story \(index)",
                url: URL(string: "https://example.com/story-\(index)")!,
                publishedAt: Date(timeIntervalSince1970: TimeInterval(1_798_200_000 + index)),
                sourceID: sourceID
            )
        }
        let fetcher = ProgressiveMockFeedSourceFetcher(
            batches: [FeedSourceFetchResult(candidates: candidates, errors: [])]
        )
        let engine = ProgressiveMockDecisionEngine()
        let model = makeModel(fetcher: fetcher, engine: engine)
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        let seen = await engine.lastCandidateCount
        XCTAssertEqual(seen, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertLessThanOrEqual(seen, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertFalse(model.isRefreshing)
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
    private let holdLastBatch: Bool
    private(set) var startedCount = 0
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(batches: [FeedSourceFetchResult], holdLastBatch: Bool = false) {
        self.batches = batches
        self.holdLastBatch = holdLastBatch
    }

    func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        try await fetchCandidates(from: sources, limit: limit, onBatch: nil)
    }

    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int,
        onBatch: (@Sendable (FeedSourceFetchResult) async -> Void)?
    ) async throws -> FeedSourceFetchResult {
        startedCount += 1
        _ = sources
        _ = limit
        var combinedCandidates: [CandidatePost] = []
        var combinedErrors: [SourceFetchFailure] = []
        for (index, batch) in batches.enumerated() {
            if holdLastBatch, index == batches.count - 1 {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if released || Task.isCancelled {
                            continuation.resume()
                            return
                        }
                        self.continuation = continuation
                    }
                } onCancel: {
                    Task { await self.releaseLastBatch() }
                }
                try Task.checkCancellation()
            }
            if let onBatch {
                await onBatch(batch)
            }
            combinedCandidates.append(contentsOf: batch.candidates)
            combinedErrors.append(contentsOf: batch.errors)
        }
        return FeedSourceFetchResult(
            candidates: FeedSourceFetcher.deduplicated(combinedCandidates),
            errors: combinedErrors
        )
    }

    func releaseLastBatch() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

actor ProgressiveMockDecisionEngine: PostDecisionEngine {
    private(set) var lastCandidateCount = 0
    private(set) var decideCount = 0

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        decideCount += 1
        lastCandidateCount = candidates.count
        _ = instructions
        return candidates.map {
            CandidateDecision(candidate: $0, keep: true, summary: $0.title)
        }
    }
}
