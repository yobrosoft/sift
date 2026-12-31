import Foundation
import XCTest
@testable import SiftCore

final class FeedCandidateRankerTests: XCTestCase {
    func testPerSourceCapThenBackfillKeepsRankedOrder() {
        let source = UUID()
        let candidates = (0..<10).map { index in
            CandidatePost(
                platform: .hackernews,
                title: "HN \(index)",
                url: URL(string: "https://example.com/hn-\(index)")!,
                publishedAt: Date(timeIntervalSince1970: TimeInterval(1_000 - index)),
                sourceID: source
            )
        }

        let capped = FeedCandidateRanker.diverseSlice(
            candidates,
            limit: 6,
            backfill: false
        )
        XCTAssertEqual(capped.map(\.title), ["HN 0", "HN 1", "HN 2", "HN 3"])

        let filled = FeedCandidateRanker.diverseSlice(candidates, limit: 6, backfill: true)
        XCTAssertEqual(filled.map(\.title), ["HN 0", "HN 1", "HN 2", "HN 3", "HN 4", "HN 5"])
    }

    func testPerPlatformCapLimitsADominantPlatformUntilBackfill() {
        let hnA = UUID()
        let hnB = UUID()
        var candidates: [CandidatePost] = []
        for index in 0..<10 {
            candidates.append(
                CandidatePost(
                    platform: .hackernews,
                    title: "A \(index)",
                    url: URL(string: "https://example.com/a-\(index)")!,
                    sourceID: hnA
                )
            )
        }
        for index in 0..<10 {
            candidates.append(
                CandidatePost(
                    platform: .hackernews,
                    title: "B \(index)",
                    url: URL(string: "https://example.com/b-\(index)")!,
                    sourceID: hnB
                )
            )
        }

        let capped = FeedCandidateRanker.diverseSlice(candidates, limit: 16, backfill: false)
        XCTAssertEqual(capped.count, FeedDiversityLimits.maxCandidatesPerPlatform)
        XCTAssertEqual(capped.filter { $0.sourceID == hnA }.count, 4)
        XCTAssertEqual(capped.filter { $0.sourceID == hnB }.count, 4)

        let filled = FeedCandidateRanker.diverseSlice(candidates, limit: 16, backfill: true)
        XCTAssertEqual(filled.count, 16)
        XCTAssertEqual(filled.filter { $0.platform == .hackernews }.count, 16)
    }

    func testMultiSourceFairnessPrefersEachSourceBeforeBackfill() {
        let hn = UUID()
        let yt = UUID()
        var candidates: [CandidatePost] = []
        for index in 0..<8 {
            candidates.append(
                CandidatePost(
                    platform: .hackernews,
                    title: "HN \(index)",
                    url: URL(string: "https://example.com/hn-\(index)")!,
                    sourceID: hn
                )
            )
        }
        for index in 0..<8 {
            candidates.append(
                CandidatePost(
                    platform: .youtube,
                    title: "YT \(index)",
                    url: URL(string: "https://example.com/yt-\(index)")!,
                    sourceID: yt
                )
            )
        }

        let slice = FeedCandidateRanker.modelInputCandidates(candidates, limit: 8)
        XCTAssertEqual(slice.filter { $0.sourceID == hn }.count, 4)
        XCTAssertEqual(slice.filter { $0.sourceID == yt }.count, 4)
        XCTAssertEqual(
            Array(slice.prefix(4).map(\.title)),
            ["HN 0", "HN 1", "HN 2", "HN 3"]
        )
        XCTAssertEqual(
            Array(slice.suffix(4).map(\.title)),
            ["YT 0", "YT 1", "YT 2", "YT 3"]
        )
    }

    func testSinglePlatformBackfillDoesNotStarveTheFeed() {
        let source = UUID()
        let candidates = (0..<20).map { index in
            CandidatePost(
                platform: .youtube,
                title: "YT \(index)",
                url: URL(string: "https://example.com/yt-\(index)")!,
                sourceID: source
            )
        }
        let slice = FeedCandidateRanker.modelInputCandidates(
            candidates,
            limit: DecisionEngineLimits.maxModelInputCandidates
        )
        XCTAssertEqual(slice.count, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertEqual(slice.first?.title, "YT 0")
        XCTAssertEqual(slice.last?.title, "YT 15")
    }

    func testPreRankingPrefersHigherAffinityThenNewerPostsAndCapsModelInput() {
        let high = FeedSource(
            id: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!,
            kind: .hackernews,
            identifier: "Top",
            affinityScore: 900_000
        )
        let low = FeedSource(
            id: UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!,
            kind: .youtube,
            identifier: "UCBJycsmduvYEL83R_U4JriQ",
            affinityScore: 100_000
        )
        var candidates: [CandidatePost] = []
        for index in 0..<12 {
            candidates.append(
                CandidatePost(
                    platform: .youtube,
                    title: "Low \(index)",
                    url: URL(string: "https://example.com/low-\(index)")!,
                    publishedAt: Date(timeIntervalSince1970: TimeInterval(2_000 + index)),
                    sourceID: low.id
                )
            )
        }
        for index in 0..<12 {
            candidates.append(
                CandidatePost(
                    platform: .hackernews,
                    title: "High \(index)",
                    url: URL(string: "https://example.com/high-\(index)")!,
                    publishedAt: Date(timeIntervalSince1970: TimeInterval(1_000 + index)),
                    sourceID: high.id
                )
            )
        }

        let slice = FeedCandidateRanker.modelInputCandidates(
            candidates,
            sources: [high, low],
            limit: DecisionEngineLimits.maxModelInputCandidates
        )
        XCTAssertEqual(slice.count, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertLessThanOrEqual(slice.count, DecisionEngineLimits.maxModelInputCandidates)
        XCTAssertEqual(slice.prefix(4).map(\.title), ["High 11", "High 10", "High 9", "High 8"])
        XCTAssertTrue(slice.contains(where: { $0.title.hasPrefix("Low") }))
        XCTAssertEqual(
            DecisionPromptBuilder.boundedCandidates(candidates, sources: [high, low]).count,
            DecisionEngineLimits.maxModelInputCandidates
        )
    }

    func testPlatformCapHoldsAcrossThreeYouTubeSourcesWhenOtherPlatformsHaveCandidates() {
        let ytA = UUID()
        let ytB = UUID()
        let ytC = UUID()
        let hnA = UUID()
        let hnB = UUID()
        var candidates: [CandidatePost] = []
        for (source, prefix) in [(ytA, "A"), (ytB, "B"), (ytC, "C")] {
            for index in 0..<4 {
                candidates.append(
                    CandidatePost(
                        platform: .youtube,
                        title: "YT \(prefix)\(index)",
                        url: URL(string: "https://example.com/yt-\(prefix)-\(index)")!,
                        sourceID: source
                    )
                )
            }
        }
        for (source, prefix) in [(hnA, "A"), (hnB, "B")] {
            for index in 0..<4 {
                candidates.append(
                    CandidatePost(
                        platform: .hackernews,
                        title: "HN \(prefix)\(index)",
                        url: URL(string: "https://example.com/hn-\(prefix)-\(index)")!,
                        sourceID: source
                    )
                )
            }
        }

        let slice = FeedCandidateRanker.modelInputCandidates(
            candidates,
            limit: DecisionEngineLimits.maxModelInputCandidates
        )
        XCTAssertEqual(slice.filter { $0.platform == .youtube }.count, FeedDiversityLimits.maxCandidatesPerPlatform)
        XCTAssertLessThanOrEqual(
            slice.filter { $0.platform == .youtube }.count,
            FeedDiversityLimits.maxCandidatesPerPlatform
        )
        XCTAssertEqual(slice.filter { $0.platform == .hackernews }.count, 8)
    }
}
