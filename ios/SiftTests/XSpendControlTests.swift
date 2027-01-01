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

final class XSpendControlTests: XCTestCase {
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

    func testMaxResultsIsFifteenForMultiSourceAndCappedForSingleSource() async throws {
        var seen: [(query: String, maxResults: String)] = []
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            seen.append((items["query"] ?? "", items["max_results"] ?? ""))
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let single = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await makeFetcher().fetchCandidates(for: single, limit: 3)
        _ = try await makeFetcher().fetchCandidates(for: single, limit: 12)
        _ = try await makeFetcher().fetchCandidates(for: single, limit: 250)

        let batch = [
            FeedSource(kind: .x, identifier: "@openai"),
            FeedSource(kind: .x, identifier: "@apple"),
        ]
        _ = try await makeFetcher().fetchCandidates(from: batch, limit: 20)

        XCTAssertEqual(seen.map(\.maxResults), ["15", "15", "15", "15"])
        XCTAssertTrue(seen[3].query.contains(" OR "))
        XCTAssertEqual(XFetchLimits.minMaxResults, 10)
        XCTAssertEqual(XFetchLimits.maxMaxResults, 100)
        XCTAssertEqual(XFetchLimits.multiSourceMaxResults, 15)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(12), 12)
        XCTAssertEqual(XFetchLimits.clampedMaxResults(250), 100)
    }

    func testUnsetCadenceDefaultsToEightHoursAndPreservesSavedPreference() {
        XCTAssertEqual(XRefreshCadence.default, .eightHours)
        XCTAssertEqual(XRefreshCadence.resolved(from: nil), .eightHours)
        XCTAssertEqual(XRefreshCadence.resolved(from: "4h"), .fourHours)
        XCTAssertEqual(XRefreshCadence.resolved(from: "2h"), .twoHours)
        XCTAssertEqual(XRefreshCadence.resolved(from: "manual"), .manualOnly)

        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(
            persistence: persistence,
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        XCTAssertEqual(store.xRefreshCadence(forUserID: "joel"), .eightHours)
        store.saveXRefreshCadence(.fourHours, forUserID: "joel")
        XCTAssertEqual(store.xRefreshCadence(forUserID: "joel"), .fourHours)
        XCTAssertEqual(persistence.xRefreshCadenceRawValue(forUserID: "joel"), "4h")
    }

    func testColdFetchAndStaleWatermarkRetrySendTwentyFourHourStartTime() async throws {
        var requests: [(sinceID: String?, startTime: String?)] = []
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            requests.append((items["since_id"], items["start_time"]))
            if items["since_id"] != nil {
                return .init(status: 400, headers: [:], body: Data("since_id too old".utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Self.samplePayload)
        }

        let expectedColdStart = RFC3339.string(from: clock.addingTimeInterval(-XFetchLimits.coldLookback))
        let fetcher = makeFetcher()
        let source = FeedSource(kind: .x, identifier: "@OpenAI")
        _ = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(requests.count, 1)
        XCTAssertNil(requests[0].sinceID)
        XCTAssertEqual(requests[0].startTime, expectedColdStart)
        XCTAssertTrue(expectedColdStart.hasSuffix("Z"))

        _ = try await fetcher.fetchCandidates(for: source, limit: 10)
        XCTAssertEqual(requests.map(\.sinceID), [nil, "200", nil])
        XCTAssertEqual(requests[0].startTime, expectedColdStart)
        XCTAssertNil(requests[1].startTime)
        XCTAssertEqual(requests[2].startTime, expectedColdStart)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 3)
    }

    func testQuietColdSourceRecordsLastCheckedAtAndAdvancesNextStartTime() async throws {
        let store = InMemoryXFetchStateStore()
        var startTimes: [String?] = []
        MockURLProtocol.setHandler { request in
            startTimes.append(Self.queryItems(request)["start_time"])
            XCTAssertNil(Self.queryItems(request)["since_id"])
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let fetcher = makeFetcher(stateStore: store)
        let source = FeedSource(kind: .x, identifier: "@quiet")
        _ = try await fetcher.fetchCandidates(for: source, limit: 10)

        let firstChecked = RFC3339.string(from: clock)
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.lastCheckedAt["@quiet"], firstChecked)
        let since = try await fetcher.sinceID(for: "@quiet")
        XCTAssertNil(since)

        clock = clock.addingTimeInterval(2 * 60 * 60)
        let relaunched = makeFetcher(stateStore: store)
        _ = try await relaunched.fetchCandidates(for: source, limit: 10)

        XCTAssertEqual(startTimes.count, 2)
        XCTAssertEqual(
            startTimes[0],
            RFC3339.string(from: Date(timeIntervalSince1970: 1_798_243_200).addingTimeInterval(-XFetchLimits.coldLookback))
        )
        XCTAssertEqual(startTimes[1], firstChecked)
        XCTAssertEqual(store.load(userID: "user-a").lastCheckedAt["@quiet"], RFC3339.string(from: clock))
    }

    func testLegacyPersistedStateJSONDecodesWithoutLastCheckedAt() throws {
        let json = Data(#"{"sinceIDs":{"@openai":"99"}}"#.utf8)
        let decoded = try JSONDecoder().decode(XFetchPersistedState.self, from: json)
        XCTAssertEqual(decoded.sinceIDs["@openai"], "99")
        XCTAssertTrue(decoded.lastCheckedAt.isEmpty)

        let suite = "sift.x.lastChecked.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = try XCTUnwrap(UserDefaultsXFetchStateStore.storageKey(forUserID: "user-a"))
        defaults.set(json, forKey: key)
        let loaded = UserDefaultsXFetchStateStore(defaults: defaults).load(userID: "user-a")
        XCTAssertEqual(loaded.sinceIDs["@openai"], "99")
        XCTAssertTrue(loaded.lastCheckedAt.isEmpty)
    }

    func testLaggingWarmSourceIsIsolatedFromFreshWarmBatch() async throws {
        let now = clock
        let freshID = Self.snowflakeID(at: now.addingTimeInterval(-60 * 60))
        let laggingID = Self.snowflakeID(at: now.addingTimeInterval(-48 * 60 * 60))
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@fresh": freshID, "@lagging": laggingID]),
            userID: "user-a"
        )

        var requests: [(query: String, sinceID: String?)] = []
        MockURLProtocol.setHandler { request in
            let items = Self.queryItems(request)
            requests.append((items["query"] ?? "", items["since_id"]))
            XCTAssertNil(items["start_time"])
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"meta":{"result_count":0}}"#.utf8))
        }

        let sources = [
            FeedSource(kind: .x, identifier: "@fresh"),
            FeedSource(kind: .x, identifier: "@lagging"),
        ]
        _ = try await makeFetcher(stateStore: store).fetchCandidates(from: sources, limit: 20)

        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].query, "from:fresh -is:retweet")
        XCTAssertEqual(requests[0].sinceID, freshID)
        XCTAssertEqual(requests[1].query, "from:lagging -is:retweet")
        XCTAssertEqual(requests[1].sinceID, laggingID)
        XCTAssertFalse(requests.contains { ($0.query.contains("OR")) })
    }

    func testQuietWarmBatchMemberAdvancesToBatchNewestID() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "12"]),
            userID: "user-a"
        )
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(
                    """
                    {
                      "data": [
                        {"id": "20", "text": "aaa 20", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"}
                      ],
                      "includes": {"users": [{"id": "1", "username": "aaa", "name": "A"}]},
                      "meta": {"newest_id": "20", "result_count": 1}
                    }
                    """.utf8
                )
            )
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

    func testTruncatedWarmBatchDoesNotAdvanceQuietMemberToNewestID() async throws {
        let store = InMemoryXFetchStateStore()
        store.save(
            XFetchPersistedState(sinceIDs: ["@aaa": "10", "@bbb": "12"]),
            userID: "user-a"
        )
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(
                    """
                    {
                      "data": [
                        {"id": "20", "text": "aaa 20", "created_at": "2026-12-25T12:00:00.000Z", "author_id": "1"}
                      ],
                      "includes": {"users": [{"id": "1", "username": "aaa", "name": "A"}]},
                      "meta": {"newest_id": "20", "result_count": 15}
                    }
                    """.utf8
                )
            )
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
        XCTAssertEqual(bbb, "12")
    }

    func testTruncatedColdBatchDoesNotStampLastCheckedAtForQuietMember() async throws {
        let store = InMemoryXFetchStateStore()
        let tweets = (1...15).map { index in
            """
            {"id":"\(100 + index)","text":"aaa \(index)","created_at":"2026-12-25T12:00:00.000Z","author_id":"1"}
            """
        }.joined(separator: ",")
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(
                    """
                    {
                      "data": [\(tweets)],
                      "includes": {"users": [{"id": "1", "username": "aaa", "name": "A"}]},
                      "meta": {"newest_id": "115", "result_count": 15}
                    }
                    """.utf8
                )
            )
        }

        let fetcher = makeFetcher(stateStore: store)
        let sources = [
            FeedSource(kind: .x, identifier: "@aaa"),
            FeedSource(kind: .x, identifier: "@bbb"),
        ]
        _ = try await fetcher.fetchCandidates(from: sources, limit: 20)
        let loaded = store.load(userID: "user-a")
        XCTAssertEqual(loaded.lastCheckedAt["@aaa"], RFC3339.string(from: clock))
        XCTAssertNil(loaded.lastCheckedAt["@bbb"])
        let bbbSince = try await fetcher.sinceID(for: "@bbb")
        XCTAssertNil(bbbSince)
    }

    func testGeneratedXPromotionCapLeavesManualAndFreeSourcesUnaffected() throws {
        XCTAssertEqual(LeadSourcePromotion.maxGeneratedXSources, 5)
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )

        for index in 1...LeadSourcePromotion.maxGeneratedXSources {
            _ = try store.addSource(
                kind: .x,
                identifier: "@gen\(index)",
                forUserID: "joel",
                origin: .generated
            )
        }
        XCTAssertEqual(
            store.feedSources(forUserID: "joel").filter { $0.kind == .x && $0.origin == .generated && !$0.isArchived }.count,
            5
        )
        XCTAssertThrowsError(
            try store.addSource(kind: .x, identifier: "@gen6", forUserID: "joel", origin: .generated)
        ) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }

        let manual = try store.addSource(kind: .x, identifier: "@manual", forUserID: "joel", origin: .manual)
        XCTAssertEqual(manual.origin, .manual)
        let youtube = try store.addSource(
            kind: .youtube,
            identifier: "@mkbhd",
            forUserID: "joel",
            origin: .generated
        )
        XCTAssertEqual(youtube.origin, .generated)
        let hn = try store.addSource(
            kind: .hackernews,
            identifier: "swift",
            forUserID: "joel",
            origin: .generated
        )
        XCTAssertEqual(hn.kind, .hackernews)

        let active = store.feedSources(forUserID: "joel").filter { !$0.isArchived }
        XCTAssertEqual(active.filter { $0.kind == .x && $0.origin == .generated }.count, 5)
        XCTAssertTrue(active.contains(where: { $0.identifier == "@manual" && $0.origin == .manual }))
        XCTAssertTrue(active.contains(where: { $0.kind == .youtube && $0.origin == .generated }))
        XCTAssertTrue(active.contains(where: { $0.kind == .hackernews && $0.origin == .generated }))
        XCTAssertFalse(
            LeadSourcePromotion.canPromote(
                currentSourceCount: active.count,
                generatedSourceCount: active.filter(\.isGenerated).count,
                kind: .x,
                generatedXSourceCount: 5
            )
        )
        XCTAssertTrue(
            LeadSourcePromotion.canPromote(
                currentSourceCount: active.count,
                generatedSourceCount: active.filter(\.isGenerated).count,
                kind: .youtube,
                generatedXSourceCount: 5
            )
        )
    }

    func testManualReaddOfArchivedGeneratedXSucceedsWhenGeneratedXCapIsFull() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        for index in 1...LeadSourcePromotion.maxGeneratedXSources {
            _ = try store.addSource(
                kind: .x,
                identifier: "@gen\(index)",
                forUserID: "joel",
                origin: .generated
            )
        }
        let archived = FeedSource(kind: .x, identifier: "@oldgen", origin: .generated, isArchived: true)
        try store.saveFeedSources(store.feedSources(forUserID: "joel") + [archived], forUserID: "joel")

        let revived = try store.addSource(kind: .x, identifier: "@oldgen", forUserID: "joel", origin: .manual)
        XCTAssertEqual(revived.id, archived.id)
        XCTAssertEqual(revived.origin, .manual)
        XCTAssertFalse(revived.isArchived)
        XCTAssertTrue(revived.isEnabled)
        XCTAssertEqual(
            store.feedSources(forUserID: "joel").filter { $0.kind == .x && $0.origin == .generated && !$0.isArchived }.count,
            5
        )
    }

    func testBlockedGeneratedXRestoreDoesNotEvictAnotherActiveSource() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        var sources: [FeedSource] = []
        for index in 1...LeadSourcePromotion.maxGeneratedXSources {
            sources.append(FeedSource(kind: .x, identifier: "@gen\(index)", origin: .generated))
        }
        let fillerCount = FeedSource.maxActiveCount - LeadSourcePromotion.maxGeneratedXSources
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
        XCTAssertEqual(store.feedSources(forUserID: "joel").filter { !$0.isArchived }.count, FeedSource.maxActiveCount)

        XCTAssertThrowsError(try store.toggleSource(id: archived.id, forUserID: "joel")) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }

        let loaded = store.feedSources(forUserID: "joel")
        XCTAssertEqual(loaded.filter { !$0.isArchived }.count, FeedSource.maxActiveCount)
        XCTAssertTrue(loaded.contains(where: { $0.id == archived.id && $0.isArchived && !$0.isEnabled }))
        for source in sources where !source.isArchived {
            XCTAssertTrue(
                loaded.contains(where: { $0.id == source.id && !$0.isArchived }),
                "blocked restore must not archive \(source.identifier)"
            )
        }
    }

    func testReplyParentAndMediaExpansionsStayOnSearchRequests() throws {
        XCTAssertEqual(
            XFetchLimits.expansions,
            "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id"
        )
        XCTAssertTrue(XFetchLimits.expansions.contains("referenced_tweets.id"))
        XCTAssertTrue(XFetchLimits.expansions.contains("referenced_tweets.id.author_id"))
        XCTAssertTrue(XFetchLimits.expansions.contains("attachments.media_keys"))

        let url = try XSourceFetcher.searchURL(
            query: "from:OpenAI -is:retweet",
            maxResults: 15,
            sinceID: nil,
            startTime: "2026-12-25T00:00:00Z"
        )
        let items = Self.queryItems(URLRequest(url: url))
        XCTAssertEqual(items["expansions"], XFetchLimits.expansions)
        XCTAssertEqual(items["start_time"], "2026-12-25T00:00:00Z")
        XCTAssertNil(items["since_id"])
        XCTAssertEqual(items["max_results"], "15")
    }

    private func makeFetcher(
        userID: String = "user-a",
        stateStore: any XFetchStateStoring = InMemoryXFetchStateStore()
    ) -> XSourceFetcher {
        XSourceFetcher(
            session: MockURLProtocol.makeSession(),
            tokenProvider: SpendControlTokenProvider(token: secretToken),
            userID: userID,
            stateStore: stateStore,
            now: { self.clock }
        )
    }

    private static func snowflakeID(at date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1_000).rounded())
        let shifted = milliseconds - XFetchLimits.snowflakeEpochMilliseconds
        precondition(shifted > 0)
        return String(UInt64(shifted) << 22)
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
}

@MainActor
final class XSpendControlWiringTests: XCTestCase {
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

    func testTimedCadenceManualRefreshRespectsLastXRefreshAt() async throws {
        let clock = SpendControlWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = SpendControlFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)
        model.setXRefreshCadence(.eightHours)

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(60 * 60)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
        XCTAssertFalse(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(8 * 60 * 60)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
    }

    func testManualOnlyCadenceStillFetchesXOnManualRefresh() async throws {
        let clock = SpendControlWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = SpendControlFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)
        model.setXRefreshCadence(.manualOnly)

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(60)
        await model.requestRefresh()
        kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
        XCTAssertTrue(kinds.contains(.hackernews))
    }

    func testGeneratedXCapDoesNotBlockYouTubePromotion() async throws {
        let (model, store) = try await makeSignedInModel()
        for index in 1...LeadSourcePromotion.maxGeneratedXSources {
            _ = try store.addSource(
                kind: .x,
                identifier: "@gen\(index)",
                forUserID: "joel",
                origin: .generated
            )
        }
        model.feedSources = store.feedSources(forUserID: "joel")
        XCTAssertEqual(
            model.feedSources.filter { $0.kind == .x && $0.origin == .generated && !$0.isArchived }.count,
            5
        )

        model.recordEngagementForTesting(Self.xPost(id: "x-1", handle: "@openai"), kind: .openedLink)
        model.recordEngagementForTesting(Self.xPost(id: "x-2", handle: "@openai"), kind: .boost)
        await waitUntil {
            Set(model.expansionLeadsForTesting.first(where: { $0.id == "x:openai" })?.provenancePostIDs ?? [])
                == Set(["x-1", "x-2"])
                && model.leadTaskBox.pendingCount == 0
        }
        XCTAssertFalse(model.feedSources.contains(where: { $0.identifier == "@openai" }))

        model.recordEngagementForTesting(Self.youtubePost(id: "yt-1", handle: "@mkbhd"), kind: .openedLink)
        model.recordEngagementForTesting(Self.youtubePost(id: "yt-2", handle: "@mkbhd"), kind: .boost)
        await waitUntil {
            model.feedSources.contains(where: { $0.kind == .youtube && $0.identifier == "@mkbhd" && $0.origin == .generated })
        }
        XCTAssertFalse(model.feedSources.contains(where: { $0.identifier == "@openai" }))
        XCTAssertNoThrow(try model.addSource(kind: .x, identifier: "@manual"))
    }

    private func makeReadyModel(
        fetcher: SpendControlFeedSourceFetcher,
        clock: SpendControlWallClock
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
            xFetchStateStore: InMemoryXFetchStateStore(),
            wallClockNow: { clock.now },
            decisionEngine: SpendControlDecisionEngine()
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

    private func makeSignedInModel() async throws -> (AppModel, SettingsStore) {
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
            leadFetcher: SpendControlLeadFetcher(),
            leadRelevanceFilter: SpendControlDecisionEngine()
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "joel"
        )
        return (model, store)
    }

    private func saveToken(on model: AppModel) throws {
        XCTAssertTrue(model.saveXBearerToken(secretToken))
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            await Task.yield()
        }
        XCTAssertTrue(condition(), file: file, line: line)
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

    private static func youtubePost(id: String, handle: String) -> Post {
        Post(
            id: id,
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/\(handle)")!,
            authorName: handle,
            authorHandle: handle,
            summary: "Video \(id)",
            publishedAt: Date(),
            curatedAt: Date()
        )
    }
}

private struct SpendControlTokenProvider: XBearerTokenProviding {
    var token: String?

    func bearerToken() throws -> String? {
        token
    }
}

final class SpendControlWallClock: @unchecked Sendable {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}

actor SpendControlFeedSourceFetcher: FeedSourceFetching {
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

actor SpendControlDecisionEngine: PostDecisionEngine {
    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        _ = instructions
        return candidates.map { CandidateDecision(candidate: $0, keep: false, summary: "") }
    }
}

private actor SpendControlLeadFetcher: ExpansionLeadFetching {
    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        _ = lead
        _ = limit
        return []
    }

    func fetchHTML(from url: URL) async throws -> String {
        _ = url
        return "<html></html>"
    }
}
