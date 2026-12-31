import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class SourceSchedulerTests: XCTestCase {
    func testSlotSplitUsesExactIntegerShares() {
        let x = SourceScheduler.slotSplit(budget: 100)
        XCTAssertEqual(x.affinity, 60)
        XCTAssertEqual(x.stalest, 25)
        XCTAssertEqual(x.exploration, 15)
        XCTAssertEqual(x.total, 100)

        let nonX = SourceScheduler.slotSplit(budget: 24)
        XCTAssertEqual(nonX.affinity, 14)
        XCTAssertEqual(nonX.stalest, 6)
        XCTAssertEqual(nonX.exploration, 4)
        XCTAssertEqual(nonX.total, 24)

        XCTAssertEqual(SourceRefreshBudget.xPerRefresh, 100)
        XCTAssertEqual(SourceRefreshBudget.nonXPerRefresh, 24)
    }

    func testScheduleHonorsBudgetDistinctnessAndEligibility() {
        var sources: [SourceScheduleCandidate] = []
        for index in 0..<40 {
            sources.append(
                SourceScheduleCandidate(
                    id: String(format: "s%02d", index),
                    isEnabled: index % 11 != 0,
                    isArchived: index % 13 == 0,
                    origin: index.isMultiple(of: 2) ? .generated : .manual,
                    affinityScore: (index * 17) % 1000,
                    lastFetchedAt: index % 5 == 0 ? nil : Int64(1_000 + index),
                    fetchCount: index % 7
                )
            )
        }
        for budget in [0, 1, 4, 24, 100] {
            let scheduled = SourceScheduler.schedule(sources, budget: budget)
            let eligible = SourceScheduler.eligible(sources)
            XCTAssertLessThanOrEqual(scheduled.count, budget)
            XCTAssertEqual(scheduled.count, min(budget, eligible.count))
            XCTAssertEqual(Set(scheduled.map(\.id)).count, scheduled.count)
            for item in scheduled {
                XCTAssertTrue(item.isEnabled)
                XCTAssertFalse(item.isArchived)
                XCTAssertTrue(sources.contains(where: { $0.id == item.id }))
            }
        }
    }

    func testUnusedSlotsSpillToFillBudget() {
        let sources = (0..<10).map { index in
            SourceScheduleCandidate(
                id: "s\(index)",
                affinityScore: 100 - index,
                lastFetchedAt: Int64(index),
                fetchCount: index
            )
        }
        let scheduled = SourceScheduler.schedule(sources, budget: 24)
        XCTAssertEqual(scheduled.count, 10)
        XCTAssertEqual(Set(scheduled.map(\.id)).count, 10)
    }

    func testAffinityOrderingPrefersNeverFetchedThenID() {
        let sources = [
            SourceScheduleCandidate(id: "b", affinityScore: 50, lastFetchedAt: 20),
            SourceScheduleCandidate(id: "a", affinityScore: 50, lastFetchedAt: nil),
            SourceScheduleCandidate(id: "c", affinityScore: 80, lastFetchedAt: 30),
        ]
        let scheduled = SourceScheduler.schedule(sources, budget: 3)
        XCTAssertEqual(scheduled.map(\.id), ["c", "a", "b"])
    }

    func testRefreshBudgetsSplitXAndNonXIndependently() {
        var sources: [FeedSource] = []
        for index in 0..<120 {
            sources.append(FeedSource(kind: .x, identifier: "x-\(index)", affinityScore: index))
        }
        for index in 0..<40 {
            sources.append(FeedSource(kind: .hackernews, identifier: "hn-\(index)", affinityScore: index))
        }
        let scheduled = SourceScheduler.scheduleRefresh(sources: sources)
        XCTAssertEqual(scheduled.filter { $0.kind == .x }.count, 100)
        XCTAssertEqual(scheduled.filter { $0.kind != .x }.count, 24)
    }

    func testPassiveDecayStopsAtFloorWithoutUnderflow() {
        XCTAssertEqual(SourceMaintenance.decayAffinity(score: 100_000, elapsedSeconds: 0), 100_000)
        XCTAssertEqual(SourceMaintenance.decayAffinity(score: 100_000, elapsedSeconds: 86_400), 90_000)
        XCTAssertEqual(SourceMaintenance.decayAffinity(score: 5_000, elapsedSeconds: 864_000), 0)
        XCTAssertGreaterThanOrEqual(SourceMaintenance.decayAffinity(score: 1, elapsedSeconds: 10_000_000), 0)
    }

    func testMaintainIsIdempotentAtTheSameNowAndIgnoresFetchActivity() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let engaged = now.addingTimeInterval(-8 * 86_400)
        let generated = FeedSource(
            kind: .x,
            identifier: "@gen",
            origin: .generated,
            affinityScore: 200_000,
            lastFetchedAt: now.addingTimeInterval(-1),
            lastEngagedAt: engaged,
            lastDecayedAt: engaged
        )
        let once = SourceArchiver.maintain([generated], now: now)
        let twice = SourceArchiver.maintain(once, now: now)
        XCTAssertEqual(once, twice)
        XCTAssertEqual(once.first?.affinityScore, 120_000)
        XCTAssertEqual(once.first?.isArchived, false)
    }

    func testYouTubeAffinityMatchesAliasKeysAndRejectsPrefixCollisions() {
        let handleSource = FeedSource(kind: .youtube, identifier: "@mkbhd")
        let channelSource = FeedSource(kind: .youtube, identifier: "UCBJycsmduvYEL83R_U4JriQ")
        let shortSource = FeedSource(kind: .youtube, identifier: "@ai")
        let aliases = ["@mkbhd": "UCBJycsmduvYEL83R_U4JriQ"]
        let handlePost = Post(
            id: "yt-1",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/watch?v=abc")!,
            authorName: "MKBHD",
            authorHandle: "@mkbhd",
            summary: "Video",
            publishedAt: Date(),
            curatedAt: Date()
        )
        let channelPost = Post(
            id: "yt-2",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ")!,
            authorName: "MKBHD",
            authorHandle: "",
            summary: "Video",
            publishedAt: Date(),
            curatedAt: Date()
        )
        let prefixPost = Post(
            id: "yt-3",
            platform: .youtube,
            url: URL(string: "https://www.youtube.com/@aiexplained")!,
            authorName: "AI Explained",
            authorHandle: "@aiexplained",
            summary: "Video",
            publishedAt: Date(),
            curatedAt: Date()
        )
        XCTAssertTrue(SourceAffinity.matches(handleSource, post: channelPost, youtubeAliases: aliases))
        XCTAssertTrue(SourceAffinity.matches(channelSource, post: handlePost, youtubeAliases: aliases))
        XCTAssertFalse(SourceAffinity.matches(shortSource, post: prefixPost, youtubeAliases: aliases))
    }

    func testYouTubeWatchURLCreditsHandleAndChannelSourcesAndRevivesArchivedMatch() throws {
        let channelID = "UCBJycsmduvYEL83R_U4JriQ"
        let aliases = ["@mkbhd": channelID]
        let candidate = CandidatePost(
            platform: .youtube,
            title: "First video",
            url: URL(string: "https://www.youtube.com/watch?v=abc123")!,
            author: "MKBHD",
            youtubeChannelID: channelID,
            publishedAt: Date(),
            sourceID: UUID()
        )
        let post = candidate.curatedPost(summary: "A useful video.")
        XCTAssertEqual(post.url.absoluteString, "https://www.youtube.com/watch?v=abc123")
        XCTAssertEqual(post.authorHandle, "")
        XCTAssertEqual(post.youtubeChannelID, channelID)
        XCTAssertEqual(post.formattedAuthorHandle, "")
        XCTAssertEqual(post.sourceLine, "MKBHD")
        XCTAssertNil(LeadExtractor.youtubeChannel(from: post.url))

        let handleSource = FeedSource(kind: .youtube, identifier: "@mkbhd", origin: .generated)
        let channelSource = FeedSource(kind: .youtube, identifier: channelID, origin: .generated)
        let shortSource = FeedSource(kind: .youtube, identifier: "@ai")
        XCTAssertTrue(SourceAffinity.matches(handleSource, post: post, youtubeAliases: aliases))
        XCTAssertTrue(SourceAffinity.matches(channelSource, post: post, youtubeAliases: aliases))
        XCTAssertFalse(SourceAffinity.matches(shortSource, post: post, youtubeAliases: aliases))

        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let archived = FeedSource(
            kind: .youtube,
            identifier: "@mkbhd",
            origin: .generated,
            affinityScore: 40_000,
            isArchived: true
        )
        try store.saveFeedSources([archived, channelSource], forUserID: "joel")
        try store.applySourceEngagement(
            matching: post,
            positive: true,
            at: Date(),
            forUserID: "joel",
            youtubeAliases: aliases
        )
        let loaded = store.feedSources(forUserID: "joel")
        let revived = loaded.first(where: { $0.id == archived.id })
        let credited = loaded.first(where: { $0.id == channelSource.id })
        XCTAssertEqual(revived?.isArchived, false)
        XCTAssertEqual(revived?.affinityScore, SourceMaintenance.boostAffinity(40_000))
        XCTAssertEqual(credited?.affinityScore, SourceMaintenance.boostAffinity(channelSource.affinityScore))
    }

    @MainActor
    func testAppModelReaddingArchivedSourceRevivesItAndActiveDuplicateStillThrows() async throws {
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
            session: MockURLProtocol.makeSession()
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "joel"
        )
        let archived = FeedSource(kind: .x, identifier: "@openai", origin: .generated, isArchived: true)
        try store.saveFeedSources([archived], forUserID: "joel")
        model.feedSources = store.feedSources(forUserID: "joel")

        let revived = try model.addSource(kind: .x, identifier: "@openai")
        XCTAssertEqual(revived.id, archived.id)
        XCTAssertFalse(revived.isArchived)
        XCTAssertTrue(revived.isEnabled)
        XCTAssertThrowsError(try model.addSource(kind: .x, identifier: "@openai")) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }
    }

    @MainActor
    func testAppModelReaddingArchivedYouTubeAliasRevivesTheArchivedRow() async throws {
        let channelID = "UCBJycsmduvYEL83R_U4JriQ"
        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let handleStore = InMemoryYouTubeHandleChannelIDStore()
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            youtubeHandleChannelIDStore: handleStore
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "joel"
        )
        model.leadLedger.linkYouTube(handle: "@mkbhd", channelID: channelID)
        let archived = FeedSource(kind: .youtube, identifier: "@mkbhd", origin: .generated, isArchived: true)
        try store.saveFeedSources([archived], forUserID: "joel")
        model.feedSources = store.feedSources(forUserID: "joel")

        let revived = try model.addSource(kind: .youtube, identifier: channelID)
        XCTAssertEqual(revived.id, archived.id)
        XCTAssertEqual(model.feedSources.filter { $0.kind == .youtube }.count, 1)
        XCTAssertFalse(revived.isArchived)
    }

    func testHackerNewsTopicSourceDoesNotMatchEveryStory() {
        let top = FeedSource(kind: .hackernews, identifier: "Top")
        let topic = FeedSource(kind: .hackernews, identifier: "swift")
        let post = Post(
            id: "hn-1",
            platform: .hackernews,
            url: URL(string: "https://example.com/rust")!,
            authorName: "pg",
            authorHandle: "pg",
            title: "A Rust story",
            summary: "About Rust",
            publishedAt: Date(),
            curatedAt: Date()
        )
        XCTAssertTrue(SourceAffinity.matches(top, post: post))
        XCTAssertFalse(SourceAffinity.matches(topic, post: post))
    }

    func testReaddingArchivedSourceRevivesIt() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let archived = FeedSource(
            kind: .x,
            identifier: "@openai",
            origin: .generated,
            isArchived: true
        )
        try store.saveFeedSources([archived], forUserID: "joel")
        let revived = try store.addSource(kind: .x, identifier: "@openai", forUserID: "joel")
        XCTAssertEqual(revived.id, archived.id)
        XCTAssertFalse(revived.isArchived)
        XCTAssertTrue(revived.isEnabled)
        XCTAssertEqual(revived.origin, .manual)
    }

    func testReaddingYouTubeAliasRevivesArchivedHandleOrChannelRow() throws {
        let channelID = "UCBJycsmduvYEL83R_U4JriQ"
        let aliases = ["@mkbhd": channelID]
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )

        let archivedHandle = FeedSource(
            kind: .youtube,
            identifier: "@mkbhd",
            origin: .generated,
            isArchived: true
        )
        try store.saveFeedSources([archivedHandle], forUserID: "joel")
        let revivedFromChannel = try store.addSource(
            kind: .youtube,
            identifier: channelID,
            forUserID: "joel",
            youtubeAliases: aliases
        )
        XCTAssertEqual(revivedFromChannel.id, archivedHandle.id)
        XCTAssertEqual(revivedFromChannel.identifier, "@mkbhd")
        XCTAssertFalse(revivedFromChannel.isArchived)
        XCTAssertEqual(store.feedSources(forUserID: "joel").count, 1)

        let archivedChannel = FeedSource(
            kind: .youtube,
            identifier: channelID,
            origin: .generated,
            isArchived: true
        )
        try store.saveFeedSources([archivedChannel], forUserID: "joel")
        let revivedFromHandle = try store.addSource(
            kind: .youtube,
            identifier: "@mkbhd",
            forUserID: "joel",
            youtubeAliases: aliases
        )
        XCTAssertEqual(revivedFromHandle.id, archivedChannel.id)
        XCTAssertEqual(revivedFromHandle.identifier, channelID)
        XCTAssertFalse(revivedFromHandle.isArchived)
        XCTAssertEqual(store.feedSources(forUserID: "joel").count, 1)
    }

    func testGeneratedRevivalRespectsReservedManualSlots() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        var sources: [FeedSource] = []
        let fill = FeedSource.maxActiveCount - LeadSourcePromotion.reservedManualSlots
        for index in 0..<fill {
            sources.append(FeedSource(kind: .hackernews, identifier: "topic-\(index)", origin: .manual))
        }
        let archived = FeedSource(kind: .x, identifier: "@gen", origin: .generated, isArchived: true)
        sources.append(archived)
        try store.saveFeedSources(sources, forUserID: "joel")
        let post = Post(
            id: "x-1",
            platform: .x,
            url: URL(string: "https://x.com/gen/status/1")!,
            authorName: "Gen",
            authorHandle: "gen",
            summary: "Hello",
            publishedAt: Date(),
            curatedAt: Date()
        )
        try store.applySourceEngagement(matching: post, positive: true, at: Date(), forUserID: "joel")
        let loaded = store.feedSources(forUserID: "joel").first(where: { $0.id == archived.id })
        XCTAssertEqual(loaded?.isArchived, true)
        XCTAssertGreaterThan(loaded?.affinityScore ?? 0, FeedSource.defaultGeneratedAffinity)
    }

    @MainActor
    func testSuccessfulFetchFilterDropsFailedSources() {
        let ok = FeedSource(kind: .hackernews, identifier: "Top")
        let bad = FeedSource(kind: .youtube, identifier: "@broken")
        let result = FeedSourceFetchResult(
            candidates: [],
            errors: [
                SourceFetchFailure(sourceID: bad.id, kind: .youtube, identifier: "@broken", error: .httpStatus(500)),
            ]
        )
        let succeeded = AppModel.successfullyFetchedSources([ok, bad], result: result)
        XCTAssertEqual(succeeded.map(\.id), [ok.id])
    }

    func testGeneratedSourcesArchiveAfterGraceAndManualSourcesNeverArchive() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let stale = now.addingTimeInterval(-8 * 86_400)
        let generated = FeedSource(
            kind: .x,
            identifier: "@gen",
            origin: .generated,
            affinityScore: 40_000,
            lastFetchedAt: stale,
            lastEngagedAt: stale
        )
        let manual = FeedSource(
            kind: .x,
            identifier: "@manual",
            origin: .manual,
            affinityScore: 1,
            lastFetchedAt: stale,
            lastEngagedAt: stale
        )
        let maintained = SourceArchiver.maintain([generated, manual], now: now)
        XCTAssertEqual(maintained.first(where: { $0.identifier == "@gen" })?.isArchived, true)
        XCTAssertEqual(maintained.first(where: { $0.identifier == "@manual" })?.isArchived, false)
        XCTAssertEqual(maintained.first(where: { $0.identifier == "@manual" })?.origin, .manual)
    }

    func testActiveCapArchivesLowestAffinityGeneratedFirst() {
        let sources = [
            FeedSource(kind: .x, identifier: "@manual", origin: .manual, affinityScore: 1),
            FeedSource(kind: .x, identifier: "@low", origin: .generated, affinityScore: 10),
            FeedSource(kind: .x, identifier: "@high", origin: .generated, affinityScore: 90),
        ]
        let capped = SourceArchiver.enforceActiveCap(sources, activeCap: 2)
        XCTAssertEqual(capped.first(where: { $0.identifier == "@manual" })?.isArchived, false)
        XCTAssertEqual(capped.first(where: { $0.identifier == "@low" })?.isArchived, true)
        XCTAssertEqual(capped.first(where: { $0.identifier == "@high" })?.isArchived, false)
    }

    func testTieredCapSupportsOneThousandPlusSources() throws {
        XCTAssertGreaterThanOrEqual(FeedSource.maxSavedCount, 1_000)
        XCTAssertEqual(FeedSource.maxSavedCount, FeedSource.maxActiveCount + FeedSource.maxArchivedCount)
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            debounceInterval: 0
        )
        for index in 0..<FeedSource.maxActiveCount {
            _ = try store.addSource(kind: .hackernews, identifier: "topic-\(index)", forUserID: "joel")
        }
        XCTAssertEqual(store.feedSources(forUserID: "joel").count, FeedSource.maxActiveCount)
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "@overflow", forUserID: "joel")) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }

        var archivedPool = store.feedSources(forUserID: "joel")
        for index in 0..<FeedSource.maxArchivedCount {
            archivedPool.append(
                FeedSource(
                    kind: .youtube,
                    identifier: "archived-\(index)",
                    origin: .generated,
                    isArchived: true
                )
            )
        }
        try store.saveFeedSources(archivedPool, forUserID: "joel")
        XCTAssertEqual(store.feedSources(forUserID: "joel").count, FeedSource.maxSavedCount)
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "@total-overflow", forUserID: "joel")) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }
    }

    func testLegacyFeedSourceJSONDecodesSchedulerDefaults() throws {
        let json = """
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "kind": "x",
          "identifier": "@openai",
          "isEnabled": true
        }
        """
        let decoded = try JSONDecoder().decode(FeedSource.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.origin, .manual)
        XCTAssertEqual(decoded.affinityScore, FeedSource.defaultManualAffinity)
        XCTAssertNil(decoded.lastFetchedAt)
        XCTAssertNil(decoded.lastEngagedAt)
        XCTAssertEqual(decoded.fetchCount, 0)
        XCTAssertFalse(decoded.isArchived)
        XCTAssertNil(decoded.lastDecayedAt)
    }

    func testLastFetchedAtUpdatesAfterMarkFetched() throws {
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            debounceInterval: 0
        )
        let source = try store.addSource(kind: .hackernews, identifier: "Top", forUserID: "joel")
        XCTAssertNil(store.feedSources(forUserID: "joel").first?.lastFetchedAt)
        let fetchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try store.markSourcesFetched(ids: [source.id], at: fetchedAt, forUserID: "joel")
        let updated = try XCTUnwrap(store.feedSources(forUserID: "joel").first)
        XCTAssertEqual(updated.lastFetchedAt, fetchedAt)
        XCTAssertEqual(updated.fetchCount, 1)
    }

    func testGoldenSchedulerAndDecayMatchLeanOracleVectors() throws {
        let goldenURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("formal/engagement/tests/golden.ndjson")
        let text = try String(contentsOf: goldenURL, encoding: .utf8)
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let record = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard let request = record?["request"] as? [String: Any],
                  let op = request["op"] as? String
            else { continue }
            switch op {
            case "source_slots":
                let budget = request["budget"] as? Int ?? 0
                let split = SourceScheduler.slotSplit(budget: budget)
                let expect = record?["expect"] as? [String: Any]
                XCTAssertEqual(split.affinity, expect?["affinity"] as? Int)
                XCTAssertEqual(split.stalest, expect?["stalest"] as? Int)
                XCTAssertEqual(split.exploration, expect?["exploration"] as? Int)
            case "schedule_sources":
                let budget = request["budget"] as? Int ?? 0
                let rows = request["sources"] as? [[String: Any]] ?? []
                let candidates = rows.map(Self.candidate(from:))
                let scheduled = SourceScheduler.schedule(candidates, budget: budget)
                let eligible = SourceScheduler.eligible(candidates)
                let expect = record?["expect"] as? [String: Any]
                XCTAssertEqual(scheduled.map(\.id), expect?["scheduled"] as? [String])
                XCTAssertEqual(scheduled.count, min(budget, eligible.count))
                XCTAssertEqual(Set(scheduled.map(\.id)).count, scheduled.count)
            case "decay_source_affinity":
                let affinity = request["affinity"] as? Int ?? 0
                let elapsed = request["elapsed_s"] as? Int ?? 0
                let expect = (record?["expect"] as? [String: Any])?["affinity"] as? Int
                XCTAssertEqual(
                    SourceMaintenance.decayAffinity(score: affinity, elapsedSeconds: Int64(elapsed)),
                    expect
                )
            case "maintain_sources":
                let now = request["now"] as? Int ?? 0
                let cap = request["active_cap"] as? Int ?? FeedSource.maxActiveCount
                let rows = request["sources"] as? [[String: Any]] ?? []
                let maintained = SourceArchiver.maintainCandidates(
                    rows.map(Self.candidate(from:)),
                    now: Int64(now),
                    activeCap: cap
                )
                let expect = record?["expect"] as? [String: Any]
                if let expectedSources = expect?["sources"] as? [[String: Any]] {
                    XCTAssertEqual(maintained.count, expectedSources.count)
                    for (actual, expected) in zip(maintained, expectedSources) {
                        XCTAssertEqual(actual.id, expected["id"] as? String)
                        XCTAssertEqual(actual.affinityScore, expected["affinity"] as? Int)
                        XCTAssertEqual(actual.isArchived, expected["archived"] as? Bool)
                        XCTAssertEqual(actual.isEnabled, expected["enabled"] as? Bool)
                        XCTAssertEqual(actual.lastDecayedAt, Self.int64Value(expected["last_decayed_at"]))
                        XCTAssertEqual(actual.lastEngagedAt, Self.int64Value(expected["last_engaged_at"]))
                    }
                }
                XCTAssertEqual(maintained.count, rows.count)
                XCTAssertFalse(maintained.contains(where: { $0.origin == .manual && $0.isArchived }))
            default:
                continue
            }
        }
    }

    private static func candidate(from row: [String: Any]) -> SourceScheduleCandidate {
        SourceScheduleCandidate(
            id: row["id"] as? String ?? "",
            isEnabled: row["enabled"] as? Bool ?? true,
            isArchived: row["archived"] as? Bool ?? false,
            origin: (row["origin"] as? String) == "generated" ? .generated : .manual,
            affinityScore: row["affinity"] as? Int ?? 0,
            lastFetchedAt: int64Value(row["last_fetched_at"]),
            lastEngagedAt: int64Value(row["last_engaged_at"]),
            lastDecayedAt: int64Value(row["last_decayed_at"]),
            fetchCount: row["fetch_count"] as? Int ?? 0
        )
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if raw == nil || raw is NSNull { return nil }
        if let value = raw as? Int { return Int64(value) }
        if let value = raw as? Int64 { return value }
        return nil
    }
}
