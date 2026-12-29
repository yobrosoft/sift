import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class EngagementSchedulerTests: XCTestCase {
    func testGoldenDecayHalfLifeAndReengage() {
        XCTAssertEqual(EngagementMath.decayWeight(weight: 1_000_000, elapsedNs: 0, halfLifeNs: EngagementMath.defaultHalfLifeNs), 1_000_000)
        XCTAssertEqual(
            EngagementMath.decayWeight(
                weight: 1_000_000,
                elapsedNs: EngagementMath.defaultHalfLifeNs,
                halfLifeNs: EngagementMath.defaultHalfLifeNs
            ),
            500_000
        )
        XCTAssertEqual(
            EngagementMath.decayWeight(
                weight: 1_000_000,
                elapsedNs: EngagementMath.defaultHalfLifeNs * 2,
                halfLifeNs: EngagementMath.defaultHalfLifeNs
            ),
            250_000
        )
        XCTAssertEqual(EngagementMath.reengage(weight: 400_000, boost: 100_000), 500_000)
        XCTAssertEqual(EngagementMath.reengage(weight: 980_000, boost: 50_000), 1_000_000)
        XCTAssertEqual(EngagementMath.decayWeight(weight: 1_000_000, elapsedNs: 10, halfLifeNs: 0), 0)
        XCTAssertFalse(EngagementMath.shouldPrune(weight: 50_000))
        XCTAssertTrue(EngagementMath.shouldPrune(weight: 49_999))
    }

    func testDecayIsMonotoneAndEventuallyPruned() {
        var previous = EngagementMath.weightMax
        let day: UInt64 = 24 * 60 * 60 * 1_000_000_000
        for offset in 0..<15 {
            let weight = EngagementMath.decayWeight(
                weight: EngagementMath.weightMax,
                elapsedNs: UInt64(offset) * day,
                halfLifeNs: EngagementMath.defaultHalfLifeNs
            )
            XCTAssertLessThanOrEqual(weight, previous)
            if offset > 0 {
                XCTAssertLessThan(weight, EngagementMath.weightMax)
            }
            previous = weight
        }

        var pruned = false
        for offset in 0..<60 {
            let weight = EngagementMath.decayWeight(
                weight: EngagementMath.weightMax,
                elapsedNs: UInt64(offset) * day,
                halfLifeNs: EngagementMath.defaultHalfLifeNs
            )
            if weight < EngagementMath.defaultPruneThreshold {
                pruned = true
                break
            }
        }
        XCTAssertTrue(pruned)
    }

    func testGoldenAllocateN10MatchesLeanOracle() {
        let allocation = FetchBudgetAllocator.allocateDefault(
            n: 10,
            core: ["hn", "yt", "jack", "blog"],
            free: ["rss-a", "rss-b", "gh-a", "gh-b"],
            metered: ["x-a", "x-b"]
        )
        XCTAssertEqual(allocation.core, ["hn", "yt", "jack", "blog"])
        XCTAssertEqual(allocation.freeLeads, ["rss-a", "rss-b", "gh-a"])
        XCTAssertEqual(allocation.meteredLeads, [])
        XCTAssertEqual(allocation.total, 7)
        XCTAssertEqual(EngagementMath.leadCap(n: 10, leadShare: 30), 3)
        XCTAssertEqual(EngagementMath.meteredCap(n: 10, meteredShare: 10), 1)
        XCTAssertEqual(EngagementMath.coreFloor(n: 10, leadShare: 30), 7)
    }

    func testAllocateHonorsBudgetRoundingAndScarceCore() {
        let core = (0..<20).map { "core-\($0)" }
        let free = (0..<20).map { "free-\($0)" }
        let metered = (0..<20).map { "x-\($0)" }
        for n in 0...40 {
            let allocation = FetchBudgetAllocator.allocateDefault(n: n, core: core, free: free, metered: metered)
            XCTAssertLessThanOrEqual(allocation.total, n)
            XCTAssertLessThanOrEqual(allocation.inferred.count, n * 30 / 100)
            XCTAssertLessThanOrEqual(allocation.meteredLeads.count, n * 10 / 100)
            let floor = EngagementMath.coreFloor(n: n, leadShare: 30)
            XCTAssertGreaterThanOrEqual(allocation.core.count, min(core.count, floor))
        }

        let scarce = FetchBudgetAllocator.allocateDefault(
            n: 10,
            core: ["only-core"],
            free: free,
            metered: metered
        )
        XCTAssertEqual(scarce.core, ["only-core"])
        XCTAssertLessThanOrEqual(scarce.inferred.count, 3)
        XCTAssertEqual(scarce.freeLeads, ["free-0", "free-1", "free-2"])
    }

    func testMeteredLeadsFillAfterFreeUntilMeteredCap() {
        let allocation = FetchBudgetAllocator.allocateDefault(
            n: 20,
            core: (0..<8).map { "core-\($0)" },
            free: ["rss-a"],
            metered: ["x-a", "x-b", "x-c"]
        )
        XCTAssertEqual(allocation.freeLeads, ["rss-a"])
        XCTAssertEqual(allocation.meteredLeads, ["x-a", "x-b"])
        XCTAssertEqual(allocation.inferred.count, 3)
        XCTAssertLessThanOrEqual(allocation.meteredLeads.count, 2)
    }

    func testSchedulerRanksByDecayedScoreAndTieBreaksByID() {
        var ledger = LeadLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let older = now.addingTimeInterval(-EngagementMath.unitHalfLifeSeconds)
        ledger.upsert(
            ExpansionLead(
                id: "github:b/repo",
                kind: .githubRepo,
                value: "b/repo",
                provenancePostID: "p-b",
                provenanceLabel: "From a GitHub link you opened",
                weight: 1.0,
                lastEngagedAt: older
            )
        )
        ledger.upsert(
            ExpansionLead(
                id: "github:a/repo",
                kind: .githubRepo,
                value: "a/repo",
                provenancePostID: "p-a",
                provenanceLabel: "From a GitHub link you opened",
                weight: 0.50,
                lastEngagedAt: now
            )
        )
        ledger.upsert(
            ExpansionLead(
                id: "github:c/repo",
                kind: .githubRepo,
                value: "c/repo",
                provenancePostID: "p-c",
                provenanceLabel: "From a GitHub link you opened",
                weight: 0.50,
                lastEngagedAt: now
            )
        )

        let ranked = LeadFetchScheduler.rankedDueLeads(from: ledger, now: now)
        XCTAssertEqual(ranked.map(\.id), ["github:a/repo", "github:c/repo", "github:b/repo"])
        XCTAssertEqual(ranked[2].currentMicroWeight(now: now), 500_000)
    }

    func testDormantLeadsAreNotScheduled() {
        var ledger = LeadLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stale = now.addingTimeInterval(-40 * 24 * 60 * 60)
        ledger.upsert(
            ExpansionLead(
                id: "rss:https://blog.example.com/feed.xml",
                kind: .rssFeed,
                value: "https://blog.example.com/feed.xml",
                provenancePostID: "p1",
                provenanceLabel: "From an RSS feed you opened",
                weight: 1.0,
                lastEngagedAt: stale
            )
        )
        XCTAssertTrue(ledger.lead(id: "rss:https://blog.example.com/feed.xml")!.isDormant(now: now))
        XCTAssertTrue(LeadFetchScheduler.dueLeads(from: ledger, now: now).isEmpty)
    }

    func testDismissedLeadGuardDoesNotReviveOnAutomatedUpsert() {
        var ledger = LeadLedger()
        let lead = ExpansionLead(
            id: "github:yobrosoft/sift",
            kind: .githubRepo,
            value: "yobrosoft/sift",
            provenancePostID: "p1",
            provenanceLabel: "From a GitHub link you opened",
            weight: 0.70,
            lastEngagedAt: Date()
        )
        ledger.upsert(lead)
        ledger.dismiss(id: lead.id, seed: lead)
        var rediscovered = lead
        rediscovered.dismissed = false
        rediscovered.weight = 1
        XCTAssertEqual(ledger.upsert(rediscovered)?.dismissed, true)
        XCTAssertEqual(ledger.revive(rediscovered)?.dismissed, false)
        XCTAssertFalse(ledger.isDismissed(lead.id))
    }

    func testMultipleProvenancePostIDsDecodeAndMuteSharedLeads() throws {
        let legacy = """
        {"id":"github:yobrosoft/sift","kind":"githubRepo","value":"yobrosoft/sift","provenancePostID":"p1","provenanceLabel":"From a GitHub link you opened","weight":0.7,"lastEngagedAt":"2026-12-25T12:00:00Z","dismissed":false}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder.sift.decode(ExpansionLead.self, from: legacy)
        XCTAssertEqual(decoded.provenancePostIDs, ["p1"])
        XCTAssertEqual(decoded.provenancePostID, "p1")

        var ledger = LeadLedger()
        var shared = decoded
        shared.provenancePostIDs = ["p1", "p2"]
        ledger.upsert(shared)
        ledger.dismissLeads(provenancePostID: "p2")
        XCTAssertTrue(ledger.isDismissed(shared.id))
    }

    func testProvenanceLabelFormatting() {
        XCTAssertEqual(LeadProvenance.label(for: .githubRepo), "From a GitHub link you opened")
        XCTAssertEqual(LeadProvenance.label(for: .rssFeed), "From an RSS feed you opened")
        XCTAssertEqual(LeadProvenance.label(for: .youtubeChannel), "From a YouTube channel you watched")
        XCTAssertEqual(
            LeadProvenance.displayLabel("From a site you opened", kind: .rssFeed),
            "From an RSS feed you opened"
        )
    }

    func testSchedulerPresetPersistsPerUser() throws {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence)
        try store.saveEngagementSnapshot(
            EngagementSnapshot(schedulerPreset: .exploratory),
            forUserID: "joel"
        )
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").schedulerPreset, .exploratory)
        XCTAssertEqual(store.engagementSnapshot(forUserID: "other").schedulerPreset, .balanced)
        XCTAssertEqual(SchedulerPreset.focused.leadShare, 15)
        XCTAssertEqual(SchedulerPreset.balanced.coreShare, 70)
    }

    func testLeadDiscoveredPostCarriesProvenance() async throws {
        let lead = ExpansionLead(
            id: "github:yobrosoft/sift",
            kind: .githubRepo,
            value: "yobrosoft/sift",
            provenancePostID: "p1",
            provenanceLabel: "From a GitHub link you opened",
            weight: 0.70,
            lastEngagedAt: Date()
        )
        let kept = try await LeadFilterGate.curatedPosts(
            from: [
                CandidatePost(
                    platform: .web,
                    title: "Sift",
                    url: URL(string: "https://github.com/yobrosoft/sift")!,
                    body: "On-device ranking"
                ),
            ],
            lead: lead,
            instructions: "Keep Sift posts.",
            visible: [],
            localPosts: [],
            pendingPosts: [],
            engine: KeepAllEngine()
        )
        XCTAssertEqual(kept.first?.leadID, lead.id)
        XCTAssertEqual(kept.first?.provenanceLabel, "From a GitHub link you opened")
        XCTAssertEqual(kept.first?.isLeadDiscovered, true)
    }

    @MainActor
    func testLeadWorkTaskBoxPrunesCompletedTasks() async {
        let box = LeadWorkTaskBox()
        let started = expectation(description: "started")
        box.add {
            started.fulfill()
        }
        await fulfillment(of: [started], timeout: 1)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(box.pendingCount, 0)
    }

    @MainActor
    func testDismissedPostRaceDoesNotReaddLead() async throws {
        let secrets = InMemorySecretStore()
        let persistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence),
            secrets: secrets
        )
        model.isSignedIn = true
        model.feedSourcesUserID = "joel"
        let post = Post(
            id: "p-race",
            platform: .web,
            url: URL(string: "https://github.com/yobrosoft/sift")!,
            authorName: "Ada",
            authorHandle: "ada",
            summary: "Repo",
            publishedAt: Date(),
            curatedAt: Date()
        )
        model.recordEngagementForTesting(post, kind: .openedLink)
        model.dismissPost(post)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(model.dismissedPostIDs.contains("p-race"))
        XCTAssertTrue(model.expansionLeadsForTesting.allSatisfy(\.dismissed) || model.expansionLeadsForTesting.isEmpty)
        XCTAssertFalse(model.expansionLeadsForTesting.contains(where: { $0.id == "github:yobrosoft/sift" && !$0.dismissed }))
    }
}

private struct KeepAllEngine: PostDecisionEngine {
    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        candidates.map { CandidateDecision(candidate: $0, keep: true, summary: $0.title) }
    }
}

private extension EngagementMath {
    static var unitHalfLifeSeconds: TimeInterval {
        TimeInterval(defaultHalfLifeNs) / 1_000_000_000
    }
}
