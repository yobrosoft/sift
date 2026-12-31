import Foundation

/// Per-refresh diversity caps so one source or platform cannot dominate a candidate slice.
public enum FeedDiversityLimits {
    /// Maximum candidates taken from one source before leftover slots are backfilled.
    public static let maxCandidatesPerSource = 4
    /// Maximum candidates taken from one platform before leftover slots are backfilled.
    public static let maxCandidatesPerPlatform = 8
}

/// Cheap deterministic pre-ranking used before Apple Intelligence sees a capped slice.
public enum FeedCandidateRanker {
    public static func modelInputCandidates(
        _ candidates: [CandidatePost],
        sources: [FeedSource] = [],
        excludingCanonicalKeys existingKeys: Set<String> = [],
        limit: Int = DecisionEngineLimits.maxModelInputCandidates,
        backfill: Bool = true
    ) -> [CandidatePost] {
        let unseen = unseenCandidates(candidates, excludingCanonicalKeys: existingKeys)
        let ranked = preRanked(unseen, sources: sources)
        let cappedLimit = max(0, min(limit, DecisionEngineLimits.maxModelInputCandidates))
        return diverseSlice(ranked, limit: cappedLimit, backfill: backfill)
    }

    public static func unseenCandidates(
        _ candidates: [CandidatePost],
        excludingCanonicalKeys existingKeys: Set<String>
    ) -> [CandidatePost] {
        candidates.filter { candidate in
            !existingKeys.contains(LocalPostID.canonicalKey(for: candidate.url))
        }
    }

    /// Affinity first, then recency, then original order.
    public static func preRanked(
        _ candidates: [CandidatePost],
        sources: [FeedSource]
    ) -> [CandidatePost] {
        var affinityBySource: [UUID: Int] = [:]
        affinityBySource.reserveCapacity(sources.count)
        for source in sources.prefix(FeedSource.maxSavedCount) {
            affinityBySource[source.id] = source.affinityScore
        }

        return candidates.enumerated().sorted { lhs, rhs in
            let leftAffinity = affinity(for: lhs.element, table: affinityBySource)
            let rightAffinity = affinity(for: rhs.element, table: affinityBySource)
            if leftAffinity != rightAffinity {
                return leftAffinity > rightAffinity
            }
            let leftDate = lhs.element.publishedAt ?? .distantPast
            let rightDate = rhs.element.publishedAt ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Two-pass selection: honor per-source and per-platform caps, then backfill leftovers in rank order.
    public static func diverseSlice(
        _ ranked: [CandidatePost],
        limit: Int,
        maxPerSource: Int = FeedDiversityLimits.maxCandidatesPerSource,
        maxPerPlatform: Int = FeedDiversityLimits.maxCandidatesPerPlatform,
        backfill: Bool = true
    ) -> [CandidatePost] {
        let cappedLimit = max(0, limit)
        guard cappedLimit > 0, !ranked.isEmpty else { return [] }

        var selected: [CandidatePost] = []
        selected.reserveCapacity(min(cappedLimit, ranked.count))
        var selectedKeys = Set<String>()
        var sourceCounts: [String: Int] = [:]
        var platformCounts: [Platform: Int] = [:]
        var deferred: [CandidatePost] = []

        for candidate in ranked {
            guard selected.count < cappedLimit else { break }
            let key = LocalPostID.canonicalKey(for: candidate.url)
            guard selectedKeys.insert(key).inserted else { continue }
            let sourceKey = sourceBucket(for: candidate)
            let sourceCount = sourceCounts[sourceKey, default: 0]
            let platformCount = platformCounts[candidate.platform, default: 0]
            if sourceCount < maxPerSource, platformCount < maxPerPlatform {
                selected.append(candidate)
                sourceCounts[sourceKey] = sourceCount + 1
                platformCounts[candidate.platform] = platformCount + 1
            } else {
                deferred.append(candidate)
            }
        }

        if backfill, selected.count < cappedLimit {
            for candidate in deferred {
                guard selected.count < cappedLimit else { break }
                selected.append(candidate)
            }
        }
        return selected
    }

    private static func affinity(for candidate: CandidatePost, table: [UUID: Int]) -> Int {
        guard let sourceID = candidate.sourceID else { return 0 }
        return table[sourceID] ?? 0
    }

    private static func sourceBucket(for candidate: CandidatePost) -> String {
        if let sourceID = candidate.sourceID {
            return sourceID.uuidString.lowercased()
        }
        return "platform:\(candidate.platform.rawValue)"
    }
}
