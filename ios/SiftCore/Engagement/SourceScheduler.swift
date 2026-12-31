import Foundation

/// Integer source-refresh math matching `formal/engagement/Engagement/Scheduler.lean`.
/// Affinity is an integer in `[affinityFloor, affinityMax]`. Time is integer seconds.
public enum SourceMaintenance: Sendable {
    public static let affinityMax = 1_000_000
    public static let affinityFloor = 0
    public static let archiveThreshold = 50_000
    public static let decayStep = 10_000
    public static let decayWindowSeconds: Int64 = 86_400
    public static let graceSeconds: Int64 = 7 * 86_400
    public static let engagementBoost = 50_000
    public static let dismissPenalty = 25_000

    public static func clampAffinity(_ score: Int) -> Int {
        min(affinityMax, max(affinityFloor, score))
    }

    public static func boostAffinity(_ score: Int, boost: Int = engagementBoost) -> Int {
        clampAffinity(clampAffinity(score) + max(0, boost))
    }

    public static func penalizeAffinity(_ score: Int, penalty: Int = dismissPenalty) -> Int {
        clampAffinity(clampAffinity(score) - max(0, penalty))
    }

    /// Linear integer decay over elapsed windows, saturating at `floor`.
    public static func decayAffinity(
        score: Int,
        elapsedSeconds: Int64,
        windowSeconds: Int64 = decayWindowSeconds,
        step: Int = decayStep,
        floor: Int = affinityFloor
    ) -> Int {
        let clamped = clampAffinity(score)
        let boundedFloor = clampAffinity(floor)
        guard windowSeconds > 0, elapsedSeconds > 0, step > 0 else {
            return max(boundedFloor, clamped)
        }
        let windows = elapsedSeconds / windowSeconds
        if windows <= 0 {
            return max(boundedFloor, clamped)
        }
        let drop = windows * Int64(step)
        let next: Int
        if drop >= Int64(clamped) {
            next = 0
        } else {
            next = clamped - Int(drop)
        }
        return max(boundedFloor, next)
    }

    public static func elapsedSeconds(now: Int64, lastActivity: Int64?) -> Int64 {
        guard let lastActivity else { return 0 }
        return max(0, now - lastActivity)
    }

    /// Decay inactivity is driven only by engagement. Fetch timestamps never reset the clock.
    public static func lastActivitySeconds(lastEngagedAt: Int64?, lastFetchedAt: Int64? = nil) -> Int64? {
        _ = lastFetchedAt
        return lastEngagedAt
    }

    public static func decayAnchorSeconds(lastDecayedAt: Int64?, lastEngagedAt: Int64?) -> Int64? {
        lastDecayedAt ?? lastEngagedAt
    }

    public static func decayWindows(
        now: Int64,
        lastDecayedAt: Int64?,
        lastEngagedAt: Int64?,
        windowSeconds: Int64 = decayWindowSeconds
    ) -> (windows: Int64, nextDecayedAt: Int64?) {
        guard windowSeconds > 0, let anchor = decayAnchorSeconds(
            lastDecayedAt: lastDecayedAt,
            lastEngagedAt: lastEngagedAt
        ) else {
            return (0, lastDecayedAt)
        }
        let elapsed = elapsedSeconds(now: now, lastActivity: anchor)
        let windows = elapsed / windowSeconds
        guard windows > 0 else { return (0, lastDecayedAt ?? anchor) }
        return (windows, anchor + windows * windowSeconds)
    }

    public static func shouldArchiveGenerated(
        origin: SourceOrigin,
        isArchived: Bool,
        decayedScore: Int,
        elapsedSeconds: Int64,
        graceSeconds: Int64 = graceSeconds,
        threshold: Int = archiveThreshold
    ) -> Bool {
        guard origin == .generated, !isArchived else { return false }
        guard elapsedSeconds >= graceSeconds else { return false }
        return decayedScore < threshold
    }

    public static func unixSeconds(_ date: Date?) -> Int64? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSince1970
        if seconds >= Double(Int64.max) { return Int64.max }
        if seconds <= Double(Int64.min) { return Int64.min }
        return Int64(seconds.rounded(.towardZero))
    }

    public static func date(fromUnixSeconds seconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

/// Per-refresh budgets. X matches the 4-batch ~25-handle OR-packing window.
public enum SourceRefreshBudget: Sendable {
    public static let xPerRefresh = 100
    public static let nonXPerRefresh = 24
    public static let affinityShare = 60
    public static let stalestShare = 25
}

public struct SourceSlotSplit: Equatable, Sendable {
    public var affinity: Int
    public var stalest: Int
    public var exploration: Int

    public init(affinity: Int, stalest: Int, exploration: Int) {
        self.affinity = affinity
        self.stalest = stalest
        self.exploration = exploration
    }

    public var total: Int { affinity + stalest + exploration }
}

/// Lightweight scheduler input so Swift and Lean share the same integer vectors.
public struct SourceScheduleCandidate: Equatable, Sendable {
    public var id: String
    public var isEnabled: Bool
    public var isArchived: Bool
    public var origin: SourceOrigin
    public var affinityScore: Int
    public var lastFetchedAt: Int64?
    public var lastEngagedAt: Int64?
    public var lastDecayedAt: Int64?
    public var fetchCount: Int

    public init(
        id: String,
        isEnabled: Bool = true,
        isArchived: Bool = false,
        origin: SourceOrigin = .manual,
        affinityScore: Int = FeedSource.defaultManualAffinity,
        lastFetchedAt: Int64? = nil,
        lastEngagedAt: Int64? = nil,
        lastDecayedAt: Int64? = nil,
        fetchCount: Int = 0
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.isArchived = isArchived
        self.origin = origin
        self.affinityScore = SourceMaintenance.clampAffinity(affinityScore)
        self.lastFetchedAt = lastFetchedAt
        self.lastEngagedAt = lastEngagedAt
        self.lastDecayedAt = lastDecayedAt
        self.fetchCount = max(0, fetchCount)
    }

    public var isEligible: Bool { isEnabled && !isArchived }

    public init(source: FeedSource) {
        self.init(
            id: source.scheduleID,
            isEnabled: source.isEnabled,
            isArchived: source.isArchived,
            origin: source.origin,
            affinityScore: source.affinityScore,
            lastFetchedAt: SourceMaintenance.unixSeconds(source.lastFetchedAt),
            lastEngagedAt: SourceMaintenance.unixSeconds(source.lastEngagedAt),
            lastDecayedAt: SourceMaintenance.unixSeconds(source.lastDecayedAt),
            fetchCount: source.fetchCount
        )
    }
}

/// Pure, deterministic 60/25/15 source scheduler with slot spillover.
public enum SourceScheduler: Sendable {
    public static func slotSplit(budget: Int) -> SourceSlotSplit {
        let bounded = max(0, budget)
        let affinity = (bounded * SourceRefreshBudget.affinityShare) / 100
        let stalest = (bounded * SourceRefreshBudget.stalestShare) / 100
        let exploration = bounded - affinity - stalest
        return SourceSlotSplit(affinity: affinity, stalest: stalest, exploration: exploration)
    }

    public static func eligible(_ sources: [SourceScheduleCandidate]) -> [SourceScheduleCandidate] {
        var seen = Set<String>()
        var unique: [SourceScheduleCandidate] = []
        unique.reserveCapacity(sources.count)
        for source in sources where source.isEligible {
            if seen.insert(source.id).inserted {
                unique.append(source)
            }
        }
        return unique
    }

    public static func schedule(
        _ sources: [SourceScheduleCandidate],
        budget: Int
    ) -> [SourceScheduleCandidate] {
        let pool = eligible(sources)
        let boundedBudget = max(0, budget)
        let target = min(boundedBudget, pool.count)
        guard target > 0 else { return [] }

        let slots = slotSplit(budget: boundedBudget)
        var remaining = pool
        var picked: [SourceScheduleCandidate] = []
        picked.reserveCapacity(target)

        let affinityTake = take(slots.affinity, from: remaining, by: affinityOrdered)
        picked.append(contentsOf: affinityTake)
        remaining = subtract(remaining, removing: affinityTake)

        let stalestTake = take(slots.stalest, from: remaining, by: stalestOrdered)
        picked.append(contentsOf: stalestTake)
        remaining = subtract(remaining, removing: stalestTake)

        let explorationTake = take(slots.exploration, from: remaining, by: explorationOrdered)
        picked.append(contentsOf: explorationTake)
        remaining = subtract(remaining, removing: explorationTake)

        if picked.count < target {
            let spill = take(target - picked.count, from: remaining, by: affinityOrdered)
            picked.append(contentsOf: spill)
        }
        return Array(picked.prefix(target))
    }

    public static func scheduleRefresh(
        sources: [FeedSource],
        xBudget: Int = SourceRefreshBudget.xPerRefresh,
        nonXBudget: Int = SourceRefreshBudget.nonXPerRefresh
    ) -> [FeedSource] {
        let xCandidates = sources.filter { $0.kind == .x }.map(SourceScheduleCandidate.init(source:))
        let nonXCandidates = sources.filter { $0.kind != .x }.map(SourceScheduleCandidate.init(source:))
        let scheduledIDs = Set(
            schedule(xCandidates, budget: xBudget).map(\.id)
                + schedule(nonXCandidates, budget: nonXBudget).map(\.id)
        )
        return sources.filter { scheduledIDs.contains($0.scheduleID) }
    }

    public static func affinityOrdered(_ lhs: SourceScheduleCandidate, _ rhs: SourceScheduleCandidate) -> Bool {
        if lhs.affinityScore != rhs.affinityScore {
            return lhs.affinityScore > rhs.affinityScore
        }
        if let order = fetchedOrder(lhs.lastFetchedAt, rhs.lastFetchedAt) {
            return order
        }
        return lhs.id < rhs.id
    }

    public static func stalestOrdered(_ lhs: SourceScheduleCandidate, _ rhs: SourceScheduleCandidate) -> Bool {
        if let order = fetchedOrder(lhs.lastFetchedAt, rhs.lastFetchedAt) {
            return order
        }
        if lhs.affinityScore != rhs.affinityScore {
            return lhs.affinityScore > rhs.affinityScore
        }
        return lhs.id < rhs.id
    }

    public static func explorationOrdered(_ lhs: SourceScheduleCandidate, _ rhs: SourceScheduleCandidate) -> Bool {
        if lhs.fetchCount != rhs.fetchCount {
            return lhs.fetchCount < rhs.fetchCount
        }
        if let order = fetchedOrder(lhs.lastFetchedAt, rhs.lastFetchedAt) {
            return order
        }
        return lhs.id < rhs.id
    }

    /// Never-fetched (`nil`) sorts before any timestamp; otherwise older first.
    public static func fetchedOrder(_ lhs: Int64?, _ rhs: Int64?) -> Bool? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (nil, _):
            return true
        case (_, nil):
            return false
        case let (left?, right?):
            if left == right { return nil }
            return left < right
        }
    }

    private static func take(
        _ count: Int,
        from sources: [SourceScheduleCandidate],
        by order: (SourceScheduleCandidate, SourceScheduleCandidate) -> Bool
    ) -> [SourceScheduleCandidate] {
        guard count > 0, !sources.isEmpty else { return [] }
        return Array(sources.sorted(by: order).prefix(count))
    }

    private static func subtract(
        _ sources: [SourceScheduleCandidate],
        removing picked: [SourceScheduleCandidate]
    ) -> [SourceScheduleCandidate] {
        let ids = Set(picked.map(\.id))
        return sources.filter { !ids.contains($0.id) }
    }
}

/// Passive decay, generated-only auto-archive, and active-tier cap enforcement.
public enum SourceArchiver: Sendable {
    public static func maintain(
        _ sources: [FeedSource],
        now: Date,
        activeCap: Int = FeedSource.maxActiveCount
    ) -> [FeedSource] {
        let nowSeconds = SourceMaintenance.unixSeconds(now) ?? 0
        let decayed = sources.map { decayIfNeeded($0, nowSeconds: nowSeconds) }
        let archived = decayed.map { archiveIfNeeded($0, nowSeconds: nowSeconds) }
        return enforceActiveCap(archived, activeCap: activeCap)
    }

    public static func decayIfNeeded(_ source: FeedSource, nowSeconds: Int64) -> FeedSource {
        var next = source
        next.affinityScore = SourceMaintenance.clampAffinity(next.affinityScore)
        guard next.origin == .generated, !next.isArchived else { return next }

        let engaged = SourceMaintenance.unixSeconds(next.lastEngagedAt)
        guard engaged != nil else {
            // Legacy rows without an engagement anchor start a fresh grace window.
            let stamp = SourceMaintenance.date(fromUnixSeconds: nowSeconds)
            next.lastEngagedAt = stamp
            next.lastDecayedAt = stamp
            return next
        }
        let decay = SourceMaintenance.decayWindows(
            now: nowSeconds,
            lastDecayedAt: SourceMaintenance.unixSeconds(next.lastDecayedAt),
            lastEngagedAt: engaged
        )
        if decay.windows > 0 {
            next.affinityScore = SourceMaintenance.decayAffinity(
                score: next.affinityScore,
                elapsedSeconds: decay.windows * SourceMaintenance.decayWindowSeconds
            )
        }
        if let nextDecayedAt = decay.nextDecayedAt {
            next.lastDecayedAt = SourceMaintenance.date(fromUnixSeconds: nextDecayedAt)
        }
        return next
    }

    public static func archiveIfNeeded(_ source: FeedSource, nowSeconds: Int64) -> FeedSource {
        var next = source
        guard next.origin == .generated else {
            next.isArchived = false
            return next
        }
        let activity = SourceMaintenance.lastActivitySeconds(
            lastEngagedAt: SourceMaintenance.unixSeconds(next.lastEngagedAt)
        )
        let elapsed = SourceMaintenance.elapsedSeconds(now: nowSeconds, lastActivity: activity)
        if SourceMaintenance.shouldArchiveGenerated(
            origin: next.origin,
            isArchived: next.isArchived,
            decayedScore: next.affinityScore,
            elapsedSeconds: elapsed
        ) {
            next.isArchived = true
            next.isEnabled = false
        }
        return next
    }

    public static func enforceActiveCap(
        _ sources: [FeedSource],
        activeCap: Int = FeedSource.maxActiveCount
    ) -> [FeedSource] {
        let cap = max(0, activeCap)
        let activeCount = sources.filter { !$0.isArchived }.count
        guard activeCount > cap else { return sources }

        var overflow = activeCount - cap
        let rankedGenerated = sources.enumerated()
            .filter { !$0.element.isArchived && $0.element.origin == .generated }
            .sorted { lhs, rhs in
                archiveRank(lhs.element, rhs.element)
            }

        var archivedIDs = Set<UUID>()
        for item in rankedGenerated {
            guard overflow > 0 else { break }
            archivedIDs.insert(item.element.id)
            overflow -= 1
        }
        guard !archivedIDs.isEmpty else { return sources }
        return sources.map { source in
            guard archivedIDs.contains(source.id) else { return source }
            var next = source
            next.isArchived = true
            next.isEnabled = false
            return next
        }
    }

    public static func makeRoomForActive(
        _ sources: [FeedSource],
        activeCap: Int = FeedSource.maxActiveCount
    ) -> [FeedSource] {
        let activeCount = sources.filter { !$0.isArchived }.count
        guard activeCount >= activeCap else { return sources }
        return enforceActiveCap(sources, activeCap: max(0, activeCap - 1))
    }

    /// Lowest affinity first, then oldest lastFetchedAt (never-fetched last so unused generated stay), then id.
    public static func archiveRank(_ lhs: FeedSource, _ rhs: FeedSource) -> Bool {
        if lhs.affinityScore != rhs.affinityScore {
            return lhs.affinityScore < rhs.affinityScore
        }
        let leftFetched = SourceMaintenance.unixSeconds(lhs.lastFetchedAt)
        let rightFetched = SourceMaintenance.unixSeconds(rhs.lastFetchedAt)
        switch (leftFetched, rightFetched) {
        case (nil, nil):
            break
        case (nil, _):
            return false
        case (_, nil):
            return true
        case let (left?, right?):
            if left != right { return left < right }
        }
        return lhs.scheduleID < rhs.scheduleID
    }

    public static func maintainCandidates(
        _ sources: [SourceScheduleCandidate],
        now: Int64,
        activeCap: Int = FeedSource.maxActiveCount
    ) -> [SourceScheduleCandidate] {
        var next = sources.map { candidate -> SourceScheduleCandidate in
            var updated = candidate
            updated.affinityScore = SourceMaintenance.clampAffinity(updated.affinityScore)
            if updated.origin == .manual {
                updated.isArchived = false
                return updated
            }
            guard !updated.isArchived else { return updated }
            guard let engaged = updated.lastEngagedAt else {
                updated.lastEngagedAt = now
                updated.lastDecayedAt = now
                return updated
            }
            let decay = SourceMaintenance.decayWindows(
                now: now,
                lastDecayedAt: updated.lastDecayedAt,
                lastEngagedAt: engaged
            )
            if decay.windows > 0 {
                updated.affinityScore = SourceMaintenance.decayAffinity(
                    score: updated.affinityScore,
                    elapsedSeconds: decay.windows * SourceMaintenance.decayWindowSeconds
                )
            }
            if let nextDecayedAt = decay.nextDecayedAt {
                updated.lastDecayedAt = nextDecayedAt
            }
            let inactivity = SourceMaintenance.elapsedSeconds(now: now, lastActivity: engaged)
            if SourceMaintenance.shouldArchiveGenerated(
                origin: updated.origin,
                isArchived: updated.isArchived,
                decayedScore: updated.affinityScore,
                elapsedSeconds: inactivity
            ) {
                updated.isArchived = true
                updated.isEnabled = false
            }
            return updated
        }

        let cap = max(0, activeCap)
        var overflow = next.filter { !$0.isArchived }.count - cap
        if overflow > 0 {
            let ranked = next.enumerated()
                .filter { !$0.element.isArchived && $0.element.origin == .generated }
                .sorted { lhs, rhs in
                    candidateArchiveRank(lhs.element, rhs.element)
                }
            var ids = Set<String>()
            for item in ranked {
                guard overflow > 0 else { break }
                ids.insert(item.element.id)
                overflow -= 1
            }
            next = next.map { candidate in
                guard ids.contains(candidate.id) else { return candidate }
                var archived = candidate
                archived.isArchived = true
                archived.isEnabled = false
                return archived
            }
        }
        return next
    }

    public static func candidateArchiveRank(
        _ lhs: SourceScheduleCandidate,
        _ rhs: SourceScheduleCandidate
    ) -> Bool {
        if lhs.affinityScore != rhs.affinityScore {
            return lhs.affinityScore < rhs.affinityScore
        }
        switch (lhs.lastFetchedAt, rhs.lastFetchedAt) {
        case (nil, nil):
            break
        case (nil, _):
            return false
        case (_, nil):
            return true
        case let (left?, right?):
            if left != right { return left < right }
        }
        return lhs.id < rhs.id
    }
}

public enum SourceAffinity: Sendable {
    public static func matches(
        _ source: FeedSource,
        post: Post,
        youtubeAliases: [String: String] = [:]
    ) -> Bool {
        switch source.kind {
        case .x:
            guard post.platform == .x else { return false }
            let handle = post.authorHandle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !handle.isEmpty else { return false }
            let sourceHandle = source.identifier.hasPrefix("@")
                ? String(source.identifier.dropFirst())
                : source.identifier
            return sourceHandle.lowercased() == handle.lowercased().replacingOccurrences(of: "@", with: "")
        case .youtube:
            guard post.platform == .youtube else { return false }
            let sourceKeys = LeadSourcePromotion.youtubeAliasKeys(
                for: source.identifier,
                aliases: youtubeAliases
            )
            let postKeys = youtubePostKeys(for: post, aliases: youtubeAliases)
            return !sourceKeys.isEmpty && !sourceKeys.isDisjoint(with: postKeys)
        case .hackernews:
            guard post.platform == .hackernews else { return false }
            return hackerNewsSourceMatches(source.identifier, post: post)
        }
    }

    public static func youtubePostKeys(
        for post: Post,
        aliases: [String: String]
    ) -> Set<String> {
        var keys = Set<String>()
        if let channel = LeadExtractor.youtubeChannel(from: post.url) {
            keys.formUnion(LeadSourcePromotion.youtubeAliasKeys(for: channel, aliases: aliases))
        }
        if let channelID = post.youtubeChannelID {
            keys.formUnion(LeadSourcePromotion.youtubeAliasKeys(for: channelID, aliases: aliases))
        }
        let handle = post.authorHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !handle.isEmpty {
            keys.formUnion(LeadSourcePromotion.youtubeAliasKeys(for: handle, aliases: aliases))
        }
        return keys
    }

    public static func isFrontPageHackerNewsIdentifier(_ identifier: String) -> Bool {
        let lowered = FeedSource.normalizedIdentifier(for: identifier)
        return lowered == "top" || lowered == "frontpage" || lowered == "front page" || lowered == "front_page"
    }

    public static func hackerNewsSourceMatches(_ identifier: String, post: Post) -> Bool {
        if isFrontPageHackerNewsIdentifier(identifier) {
            return true
        }
        let normalized = FeedSource.normalizedIdentifier(for: identifier)
        if normalized.hasPrefix("author:") || normalized.hasPrefix("@") {
            let username = normalized
                .replacingOccurrences(of: "author:", with: "")
                .replacingOccurrences(of: "@", with: "")
            let handle = post.authorHandle.lowercased().replacingOccurrences(of: "@", with: "")
            return !username.isEmpty && username == handle
        }
        guard !normalized.isEmpty else { return false }
        let haystack = [post.title, post.summary, post.body, post.url.absoluteString]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return containsWholeToken(normalized, in: haystack)
    }

    public static func containsWholeToken(_ token: String, in haystack: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: token)
        let pattern = "(^|[^a-z0-9_])\(escaped)([^a-z0-9_]|$)"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }
}
