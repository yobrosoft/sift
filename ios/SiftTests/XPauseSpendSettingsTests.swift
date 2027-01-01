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

final class XPauseSpendSettingsTests: XCTestCase {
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

    func testSpendSettingsDecodeMissingKeysToDefaults() throws {
        let decoded = try JSONDecoder().decode(XSpendSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, .default)
        XCTAssertFalse(decoded.paused)
        XCTAssertNil(decoded.dailyPostReadCap)
        XCTAssertEqual(decoded.postsPerBatch, 15)
        XCTAssertEqual(decoded.batchesPerRefresh, 4)
        XCTAssertEqual(decoded.maxGeneratedXSources, 5)
        XCTAssertTrue(decoded.includeReplyParents)
        XCTAssertTrue(decoded.includeMedia)

        let partial = try JSONDecoder().decode(
            XSpendSettings.self,
            from: Data(#"{"paused":true,"postsPerBatch":25}"#.utf8)
        )
        XCTAssertTrue(partial.paused)
        XCTAssertEqual(partial.postsPerBatch, 25)
        XCTAssertEqual(partial.batchesPerRefresh, 4)
        XCTAssertTrue(partial.includeReplyParents)
    }

    func testSpendSettingsPersistPerUserAndClampOutOfRangeValues() {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(
            persistence: persistence,
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        XCTAssertEqual(store.xSpendSettings(forUserID: "joel"), .default)

        store.saveXSpendSettings(
            XSpendSettings(
                paused: true,
                dailyPostReadCap: 200,
                postsPerBatch: 50,
                batchesPerRefresh: 2,
                maxGeneratedXSources: 0,
                includeReplyParents: false,
                includeMedia: false
            ),
            forUserID: "joel"
        )
        store.saveXSpendSettings(XSpendSettings(postsPerBatch: 10), forUserID: "ada")

        let joel = store.xSpendSettings(forUserID: "joel")
        XCTAssertTrue(joel.paused)
        XCTAssertEqual(joel.dailyPostReadCap, 200)
        XCTAssertEqual(joel.postsPerBatch, 50)
        XCTAssertEqual(joel.batchesPerRefresh, 2)
        XCTAssertEqual(joel.maxGeneratedXSources, 0)
        XCTAssertFalse(joel.includeReplyParents)
        XCTAssertFalse(joel.includeMedia)
        XCTAssertEqual(store.xSpendSettings(forUserID: "ada").postsPerBatch, 10)
        XCTAssertEqual(store.xSpendSettings(forUserID: "missing"), .default)

        XCTAssertEqual(XSpendSettings.clampedPostsPerBatch(3), 10)
        XCTAssertEqual(XSpendSettings.clampedPostsPerBatch(250), 100)
        XCTAssertEqual(XSpendSettings.clampedBatchesPerRefresh(0), 1)
        XCTAssertEqual(XSpendSettings.clampedBatchesPerRefresh(9), 4)
        XCTAssertEqual(XSpendSettings.clampedMaxGeneratedXSources(-4), 0)
        XCTAssertEqual(XSpendSettings.clampedMaxGeneratedXSources(99), 10)
        XCTAssertNil(XSpendSettings.resolvedDailyPostReadCap(75))
    }

    func testFetchStateDailyCountDecodesMissingKeysAndResetsOnUTCDayRollover() throws {
        let legacy = try JSONDecoder().decode(
            XFetchPersistedState.self,
            from: Data(#"{"sinceIDs":{"@openai":"99"}}"#.utf8)
        )
        XCTAssertEqual(legacy.dailyPostReadCount, 0)
        XCTAssertNil(legacy.dailyPostReadDay)
        XCTAssertEqual(legacy.resolvedDailyPostReadCount(now: clock), 0)

        var state = XFetchPersistedState(
            dailyPostReadCount: 12,
            dailyPostReadDay: "2026-12-26"
        )
        XCTAssertEqual(state.resolvedDailyPostReadCount(now: clock), 12)
        let nextDay = clock.addingTimeInterval(24 * 60 * 60)
        XCTAssertEqual(XDailyPostReads.utcDayKey(for: nextDay), "2026-12-27")
        XCTAssertEqual(state.resolvedDailyPostReadCount(now: nextDay), 0)
        state.resetDailyPostReadsIfNeeded(now: nextDay)
        XCTAssertEqual(state.dailyPostReadCount, 0)
        XCTAssertEqual(state.dailyPostReadDay, "2026-12-27")
    }

    func testCustomPostsPerBatchAndBatchesPerRefreshAreWiredAndClamped() async throws {
        var seenMaxResults: [String] = []
        MockURLProtocol.setHandler { request in
            seenMaxResults.append(Self.queryItems(request)["max_results"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let sources = (1...200).map { index in
            FeedSource(kind: .x, identifier: "@handle\(String(format: "%03d", index))")
        }
        let packed = try XQueryBuilder.packedBatches(from: sources.map(\.identifier))
        XCTAssertGreaterThan(packed.count, 4)

        let fetcher = makeFetcher(maxResults: 25, maxBatchesPerRefresh: 2)
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(seenMaxResults, ["25", "25"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)

        MockURLProtocol.reset()
        seenMaxResults = []
        MockURLProtocol.setHandler { request in
            seenMaxResults.append(Self.queryItems(request)["max_results"] ?? "")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        let clamped = makeFetcher(maxResults: 250, maxBatchesPerRefresh: 99)
        _ = try await clamped.fetchCandidates(from: [FeedSource(kind: .x, identifier: "@openai")], limit: 20)
        XCTAssertEqual(seenMaxResults, ["100"])
        XCTAssertEqual(XFetchLimits.clampedBatchesPerRefresh(99), 4)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(250), 100)
    }

    func testDailyCapStopsRemainingBatchesAndResumesAfterRaiseOrUTCRollover() async throws {
        let store = InMemoryXFetchStateStore()
        var requestCount = 0
        MockURLProtocol.setHandler { _ in
            requestCount += 1
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.postsPayload(count: 30, startingID: 1_000 + (requestCount * 40))
            )
        }

        let sources = (1...200).map { index in
            FeedSource(kind: .x, identifier: "@handle\(String(format: "%03d", index))")
        }
        let fetcher = makeFetcher(
            stateStore: store,
            maxResults: 15,
            maxBatchesPerRefresh: 4,
            dailyPostReadCap: 50
        )
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 2)
        XCTAssertEqual(store.load(userID: "user-a").resolvedDailyPostReadCount(now: clock), 60)

        MockURLProtocol.reset()
        requestCount = 0
        MockURLProtocol.setHandler { _ in
            requestCount += 1
            XCTFail("cap already reached must skip remaining X fetches")
            return .init(status: 500, headers: [:], body: Data())
        }
        let blocked = makeFetcher(
            stateStore: store,
            maxResults: 15,
            maxBatchesPerRefresh: 4,
            dailyPostReadCap: 50
        )
        _ = try await blocked.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 0)

        MockURLProtocol.reset()
        requestCount = 0
        MockURLProtocol.setHandler { _ in
            requestCount += 1
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.postsPayload(count: 30, startingID: 2_000 + (requestCount * 40))
            )
        }
        let raised = makeFetcher(
            stateStore: store,
            maxResults: 15,
            maxBatchesPerRefresh: 4,
            dailyPostReadCap: 200
        )
        _ = try await raised.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 4)
        XCTAssertEqual(store.load(userID: "user-a").resolvedDailyPostReadCount(now: clock), 180)

        clock = clock.addingTimeInterval(24 * 60 * 60)
        MockURLProtocol.reset()
        requestCount = 0
        MockURLProtocol.setHandler { _ in
            requestCount += 1
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.postsPayload(count: 30, startingID: 3_000 + (requestCount * 40))
            )
        }
        let rolled = makeFetcher(
            stateStore: store,
            maxResults: 15,
            maxBatchesPerRefresh: 1,
            dailyPostReadCap: 50
        )
        _ = try await rolled.fetchCandidates(from: sources, limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(store.load(userID: "user-a").dailyPostReadDay, "2026-12-27")
        XCTAssertEqual(store.load(userID: "user-a").resolvedDailyPostReadCount(now: clock), 30)

        store.clear(userID: "user-a")
        XCTAssertEqual(store.load(userID: "user-a"), .empty)
        XCTAssertEqual(store.load(userID: "user-a").resolvedDailyPostReadCount(now: clock), 0)
    }

    func testTurningDailyCapOffResumesFetches() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(dailyPostReadCount: 80, dailyPostReadDay: "2026-12-26"),
            userID: "user-a"
        )
        MockURLProtocol.setHandler { _ in
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Self.postsPayload(count: 1, startingID: 400)
            )
        }
        let capped = makeFetcher(stateStore: store, dailyPostReadCap: 50)
        _ = try await capped.fetchCandidates(from: [FeedSource(kind: .x, identifier: "@openai")], limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 0)

        let open = makeFetcher(stateStore: store, dailyPostReadCap: nil)
        _ = try await open.fetchCandidates(from: [FeedSource(kind: .x, identifier: "@openai")], limit: 20)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(store.load(userID: "user-a").resolvedDailyPostReadCount(now: clock), 81)
    }

    func testExpansionToggleCombinationsOnSearchURL() throws {
        let both = try queryItems(
            XSourceFetcher.searchURL(query: "from:OpenAI -is:retweet", maxResults: 15, sinceID: nil)
        )
        XCTAssertEqual(both["expansions"], XFetchLimits.expansions)
        XCTAssertEqual(both["tweet.fields"], XFetchLimits.tweetFields)
        XCTAssertEqual(both["media.fields"], XFetchLimits.mediaFields)
        XCTAssertTrue(both["expansions"]?.contains("author_id") == true)
        XCTAssertTrue(both["expansions"]?.contains("referenced_tweets.id.attachments.media_keys") == true)

        let replyOnly = try queryItems(
            XSourceFetcher.searchURL(
                query: "from:OpenAI -is:retweet",
                maxResults: 15,
                sinceID: nil,
                includeReplyParents: true,
                includeMedia: false
            )
        )
        XCTAssertEqual(replyOnly["expansions"], "author_id,referenced_tweets.id,referenced_tweets.id.author_id")
        XCTAssertEqual(replyOnly["tweet.fields"], "created_at,author_id,entities,note_tweet,referenced_tweets")
        XCTAssertNil(replyOnly["media.fields"])
        XCTAssertFalse(replyOnly["expansions"]?.contains("attachments.media_keys") == true)
        XCTAssertFalse(replyOnly["expansions"]?.contains("referenced_tweets.id.attachments.media_keys") == true)

        let mediaOnly = try queryItems(
            XSourceFetcher.searchURL(
                query: "from:OpenAI -is:retweet",
                maxResults: 15,
                sinceID: nil,
                includeReplyParents: false,
                includeMedia: true
            )
        )
        XCTAssertEqual(mediaOnly["expansions"], "author_id,attachments.media_keys")
        XCTAssertEqual(mediaOnly["tweet.fields"], "created_at,author_id,entities,note_tweet,attachments")
        XCTAssertEqual(mediaOnly["media.fields"], XFetchLimits.mediaFields)
        XCTAssertFalse(mediaOnly["expansions"]?.contains("referenced_tweets") == true)

        let neither = try queryItems(
            XSourceFetcher.searchURL(
                query: "from:OpenAI -is:retweet",
                maxResults: 15,
                sinceID: nil,
                includeReplyParents: false,
                includeMedia: false
            )
        )
        XCTAssertEqual(neither["expansions"], "author_id")
        XCTAssertEqual(neither["tweet.fields"], "created_at,author_id,entities,note_tweet")
        XCTAssertNil(neither["media.fields"])
        XCTAssertEqual(
            XFetchLimits.resolvedExpansions(includeReplyParents: true, includeMedia: true),
            XFetchLimits.expansions
        )
        XCTAssertEqual(
            XFetchLimits.resolvedTweetFields(includeReplyParents: true, includeMedia: true),
            XFetchLimits.tweetFields
        )
    }

    func testFetcherHonorsExpansionTogglesOnLiveSearchRequests() async throws {
        var seen: [[String: String]] = []
        MockURLProtocol.setHandler { request in
            seen.append(Self.queryItems(request))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }
        let source = FeedSource(kind: .x, identifier: "@openai")
        _ = try await makeFetcher(includeReplyParents: false, includeMedia: false)
            .fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(seen.last?["expansions"], "author_id")
        XCTAssertNil(seen.last?["media.fields"])
    }

    func testMaxGeneratedXSourcesZeroDisablesPromotionAndKeepsManualReadd() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        store.saveXSpendSettings(XSpendSettings(maxGeneratedXSources: 0), forUserID: "joel")
        XCTAssertThrowsError(
            try store.addSource(kind: .x, identifier: "@gen1", forUserID: "joel", origin: .generated)
        ) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }
        let manual = try store.addSource(kind: .x, identifier: "@manual", forUserID: "joel", origin: .manual)
        XCTAssertEqual(manual.origin, .manual)

        store.saveXSpendSettings(XSpendSettings(maxGeneratedXSources: 3), forUserID: "joel")
        for index in 1...3 {
            _ = try store.addSource(kind: .x, identifier: "@gen\(index)", forUserID: "joel", origin: .generated)
        }
        XCTAssertThrowsError(
            try store.addSource(kind: .x, identifier: "@gen4", forUserID: "joel", origin: .generated)
        )

        let archived = FeedSource(kind: .x, identifier: "@oldgen", origin: .generated, isArchived: true)
        try store.saveFeedSources(store.feedSources(forUserID: "joel") + [archived], forUserID: "joel")
        let revived = try store.addSource(kind: .x, identifier: "@oldgen", forUserID: "joel", origin: .manual)
        XCTAssertEqual(revived.origin, .manual)
        XCTAssertFalse(revived.isArchived)

        store.saveXSpendSettings(XSpendSettings(maxGeneratedXSources: 10), forUserID: "joel")
        XCTAssertEqual(store.maxGeneratedXSources(forUserID: "joel"), 10)
        XCTAssertTrue(
            LeadSourcePromotion.canPromote(
                currentSourceCount: 4,
                generatedSourceCount: 3,
                kind: .x,
                generatedXSourceCount: 3,
                maxGeneratedXSources: 10
            )
        )
        XCTAssertFalse(
            LeadSourcePromotion.canPromote(
                currentSourceCount: 4,
                generatedSourceCount: 0,
                kind: .x,
                generatedXSourceCount: 0,
                maxGeneratedXSources: 0
            )
        )
    }

    func testBlockedGeneratedXRestoreHonorsCustomCapBeforeMakeRoomForActive() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        store.saveXSpendSettings(XSpendSettings(maxGeneratedXSources: 3), forUserID: "joel")
        var sources: [FeedSource] = []
        for index in 1...3 {
            sources.append(FeedSource(kind: .x, identifier: "@gen\(index)", origin: .generated))
        }
        let fillerCount = FeedSource.maxActiveCount - 3
        for index in 0..<fillerCount {
            sources.append(FeedSource(kind: .hackernews, identifier: "topic-\(index)", origin: .manual))
        }
        let archived = FeedSource(
            kind: .x,
            identifier: "@restore",
            isEnabled: false,
            origin: .generated,
            isArchived: true
        )
        sources.append(archived)
        try store.saveFeedSources(sources, forUserID: "joel")

        XCTAssertThrowsError(try store.toggleSource(id: archived.id, forUserID: "joel")) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }
        let loaded = store.feedSources(forUserID: "joel")
        XCTAssertEqual(loaded.filter { !$0.isArchived }.count, FeedSource.maxActiveCount)
        XCTAssertTrue(loaded.contains(where: { $0.id == archived.id && $0.isArchived && !$0.isEnabled }))
        for source in sources where !source.isArchived {
            XCTAssertTrue(loaded.contains(where: { $0.id == source.id && !$0.isArchived }))
        }
    }

    private func makeFetcher(
        userID: String = "user-a",
        stateStore: any XFetchStateStoring = InMemoryXFetchStateStore(),
        maxResults: Int = XFetchLimits.defaultMaxResults,
        maxBatchesPerRefresh: Int = XFetchLimits.maxBatchesPerRefresh,
        dailyPostReadCap: Int? = nil,
        includeReplyParents: Bool = true,
        includeMedia: Bool = true
    ) -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: PauseSpendTokenProvider(token: secretToken),
            userID: userID,
            stateStore: stateStore,
            maxResults: maxResults,
            maxBatchesPerRefresh: maxBatchesPerRefresh,
            dailyPostReadCap: dailyPostReadCap,
            includeReplyParents: includeReplyParents,
            includeMedia: includeMedia,
            now: { self.clock }
        )
    }

    private func queryItems(_ url: URL) -> [String: String] {
        Self.queryItems(URLRequest(url: url))
    }

    private static func queryItems(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var values: [String: String] = [:]
        for item in items {
            values[item.name] = item.value
        }
        return values
    }

    private static func postsPayload(count: Int, startingID: Int) -> Data {
        let tweets = (0..<count).map { index in
            let id = startingID + index
            return #"{"id":"\#(id)","text":"Post \#(id)","created_at":"2026-12-25T12:00:00.000Z","author_id":"42"}"#
        }.joined(separator: ",")
        return Data(
            """
            {
              "data": [\(tweets)],
              "includes": {"users":[{"id":"42","username":"openai","name":"OpenAI"}]},
              "meta": {"newest_id":"\(startingID + count - 1)","result_count":\(count)}
            }
            """.utf8
        )
    }
}

@MainActor
final class XPauseSpendWiringTests: XCTestCase {
    private let secretToken = "super-secret-x-bearer-token-value"

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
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
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testPauseXSkipsManualAndBackgroundFetchesIncludingManualOnlyCadence() async throws {
        let clock = PauseSpendWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = PauseSpendFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)
        model.setXRefreshCadence(.manualOnly)
        model.setXFetchPaused(true)
        XCTAssertTrue(model.xSpendSettings.paused)

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
        XCTAssertFalse(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(12 * 60 * 60)
        await model.checkForNewPostsInBackground()
        kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
        XCTAssertFalse(kinds.contains(.x))

        model.setXFetchPaused(false)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
        XCTAssertTrue(kinds.contains(.hackernews))
    }

    func testDailyCapSkipsXOnManualAndBackgroundWhileOtherSourcesContinue() async throws {
        let clock = PauseSpendWallClock(now: Date(timeIntervalSince1970: 1_798_243_200))
        let fetcher = PauseSpendFeedSourceFetcher()
        let stateStore = InMemoryXFetchStateStore()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock, stateStore: stateStore)
        try saveToken(on: model)
        model.setXDailyPostReadCap(50)
        stateStore.save(
            XFetchPersistedState(dailyPostReadCount: 50, dailyPostReadDay: "2026-12-26"),
            userID: "joel"
        )
        model.reloadXCredentialState()
        XCTAssertEqual(model.xTodayPostReadCount, 50)
        XCTAssertEqual(model.xDailyPostReadSummary, "Today (UTC): 50 / 50 posts read")

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])

        clock.now = clock.now.addingTimeInterval(8 * 60 * 60)
        await model.checkForNewPostsInBackground()
        kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])

        model.setXDailyPostReadCap(100)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
        XCTAssertTrue(kinds.contains(.hackernews))

        model.setXDailyPostReadCap(nil)
        XCTAssertEqual(model.xDailyPostReadSummary, "Today (UTC): 50 posts read")
    }

    func testDailyCapUTCRolloverAllowsXFetchesAgain() async throws {
        let clock = PauseSpendWallClock(now: Date(timeIntervalSince1970: 1_798_243_200))
        let fetcher = PauseSpendFeedSourceFetcher()
        let stateStore = InMemoryXFetchStateStore()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock, stateStore: stateStore)
        try saveToken(on: model)
        model.setXDailyPostReadCap(50)
        stateStore.save(
            XFetchPersistedState(dailyPostReadCount: 50, dailyPostReadDay: "2026-12-26"),
            userID: "joel"
        )

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertFalse(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(24 * 60 * 60)
        model.reloadXCredentialState()
        XCTAssertEqual(model.xTodayPostReadCount, 0)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
    }

    func testSignOutClearsDailyPostReadCount() async throws {
        let clock = PauseSpendWallClock(now: Date(timeIntervalSince1970: 1_798_243_200))
        let fetcher = PauseSpendFeedSourceFetcher()
        let stateStore = InMemoryXFetchStateStore()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock, stateStore: stateStore)
        stateStore.save(
            XFetchPersistedState(
                sinceIDs: ["@openai": "42"],
                dailyPostReadCount: 12,
                dailyPostReadDay: "2026-12-26"
            ),
            userID: "joel"
        )
        XCTAssertEqual(stateStore.load(userID: "joel").dailyPostReadCount, 12)

        await model.signOut()
        XCTAssertEqual(stateStore.load(userID: "joel"), .empty)
        XCTAssertEqual(model.xTodayPostReadCount, 0)
        XCTAssertEqual(model.xSpendSettings, .default)
    }

    func testAppModelWiresCustomSpendSettingsIntoPersistedStore() async throws {
        let fetcher = PauseSpendFeedSourceFetcher()
        let model = try await makeReadyModel(
            fetcher: fetcher,
            clock: PauseSpendWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        )
        model.setXPostsPerBatch(25)
        model.setXBatchesPerRefresh(2)
        model.setXMaxGeneratedXSources(0)
        model.setXIncludeReplyParents(false)
        model.setXIncludeMedia(false)
        model.setXDailyPostReadCap(200)

        XCTAssertEqual(model.xSpendSettings.postsPerBatch, 25)
        XCTAssertEqual(model.xSpendSettings.batchesPerRefresh, 2)
        XCTAssertEqual(model.xSpendSettings.maxGeneratedXSources, 0)
        XCTAssertFalse(model.xSpendSettings.includeReplyParents)
        XCTAssertFalse(model.xSpendSettings.includeMedia)
        XCTAssertEqual(model.xSpendSettings.dailyPostReadCap, 200)
        XCTAssertEqual(model.settingsStore.xSpendSettings(forUserID: "joel").postsPerBatch, 25)
        XCTAssertEqual(model.settingsStore.maxGeneratedXSources(forUserID: "joel"), 0)
    }

    private func makeReadyModel(
        fetcher: PauseSpendFeedSourceFetcher,
        clock: PauseSpendWallClock,
        stateStore: InMemoryXFetchStateStore = InMemoryXFetchStateStore()
    ) async throws -> AppModel {
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            xFetchStateStore: stateStore,
            wallClockNow: { clock.now },
            decisionEngine: PauseSpendDecisionEngine()
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token"
        )
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .x, identifier: "@openai")
        model.setDecisionModelMode(.appleIntelligence)
        return model
    }

    private func saveToken(on model: AppModel) throws {
        XCTAssertTrue(model.saveXBearerToken(secretToken))
    }
}

private struct PauseSpendTokenProvider: XBearerTokenProviding {
    var token: String?

    func bearerToken() throws -> String? {
        token
    }
}

final class PauseSpendWallClock: @unchecked Sendable {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}

actor PauseSpendFeedSourceFetcher: FeedSourceFetching {
    private(set) var lastSources: [FeedSource] = []

    var lastKinds: [SourceKind] {
        lastSources.map(\.kind)
    }

    func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        lastSources = sources
        _ = limit
        return FeedSourceFetchResult(candidates: [], errors: [])
    }
}

actor PauseSpendDecisionEngine: PostDecisionEngine {
    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        _ = instructions
        return candidates.map { CandidateDecision(candidate: $0, keep: false, summary: "") }
    }
}
