import Foundation

public enum EngagementLimits {
    public static let maxEvents = 200
    public static let maxLeads = 80
    public static let maxDismissedLeads = 120
    public static let maxDismissedPosts = 200
    public static let maxDismissedCanonicalURLs = 200
    public static let fastScrollSeconds: TimeInterval = 1
    public static let dwellSeconds: TimeInterval = 10
    public static let videoWatchSeconds: TimeInterval = 15
    /// Skip refetching a lead inside this window to stay under public API limits.
    public static let leadFetchCooldown: TimeInterval = 30 * 60
    /// Hard cap on expansion-lead fetches in one background/engagement cycle.
    public static let maxLeadsPerFetchCycle = 4
    /// Default fetch-cycle size used by the Lean budget allocator.
    public static let defaultFetchCycleSize = EngagementMath.defaultFetchCycleSize
    /// Bound on provenance post IDs stored per lead.
    public static let maxProvenancePostIDs = 8
}

/// Intentional on-device engagement signals. Fast scrolls are ignored and never stored.
public enum EngagementKind: String, Codable, CaseIterable, Sendable, Hashable {
    case openedLink
    case watchedVideo
    case dwell
    case lightboxZoom
    case boost
    case dismiss

    /// Positive signal weight. Dismiss is a hard mute and has no additive weight.
    public var weight: Double? {
        switch self {
        case .openedLink: return 0.70
        case .watchedVideo: return 0.60
        case .dwell, .lightboxZoom: return 0.30
        case .boost: return 1.00
        case .dismiss: return nil
        }
    }

    public var isPositive: Bool { weight != nil }
}

public struct EngagementEvent: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var postID: String
    public var canonicalURL: String
    public var kind: EngagementKind
    public var weight: Double
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        postID: String,
        canonicalURL: String,
        kind: EngagementKind,
        weight: Double? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.postID = postID
        self.canonicalURL = canonicalURL
        self.kind = kind
        self.weight = weight ?? kind.weight ?? 0
        self.timestamp = timestamp
    }
}

public enum LeadKind: String, Codable, CaseIterable, Sendable, Hashable {
    case githubRepo
    case rssFeed
    case youtubeChannel
    case xAuthor

    /// X author leads become fetchable only after they are promoted to a saved source.
    public var isFetchable: Bool {
        switch self {
        case .githubRepo, .rssFeed, .youtubeChannel:
            return true
        case .xAuthor:
            return false
        }
    }
}

public struct ExpansionLead: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: LeadKind
    public var value: String
    public var provenancePostIDs: [String]
    public var provenanceLabel: String
    public var weight: Double
    public var lastEngagedAt: Date
    public var lastFetchedAt: Date?
    public var dismissed: Bool
    public var dormant: Bool
    public var metered: Bool
    public var etag: String?
    public var lastModified: String?

    public init(
        id: String,
        kind: LeadKind,
        value: String,
        provenancePostID: String,
        provenanceLabel: String,
        weight: Double,
        lastEngagedAt: Date,
        lastFetchedAt: Date? = nil,
        dismissed: Bool = false,
        provenancePostIDs: [String] = [],
        metered: Bool = false,
        dormant: Bool = false,
        etag: String? = nil,
        lastModified: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.value = value
        self.provenancePostIDs = Self.boundedProvenance(
            provenancePostIDs.isEmpty ? [provenancePostID] : provenancePostIDs
        )
        self.provenanceLabel = provenanceLabel
        self.weight = weight
        self.lastEngagedAt = lastEngagedAt
        self.lastFetchedAt = lastFetchedAt
        self.dismissed = dismissed
        self.dormant = dormant
        self.metered = metered
        self.etag = SourceHTTPValidators.sanitized(etag)
        self.lastModified = SourceHTTPValidators.sanitized(lastModified)
    }

    public var httpValidators: SourceHTTPValidators {
        SourceHTTPValidators(etag: etag, lastModified: lastModified)
    }

    public mutating func applyHTTPValidators(_ validators: SourceHTTPValidators) {
        etag = validators.etag
        lastModified = validators.lastModified
    }

    /// First provenance post ID, kept for call sites that still read a single value.
    public var provenancePostID: String {
        get { provenancePostIDs.first ?? "" }
        set {
            var next = provenancePostIDs
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if !next.isEmpty { next.removeFirst() }
            } else if next.isEmpty {
                next = [trimmed]
            } else {
                next[0] = trimmed
            }
            provenancePostIDs = Self.boundedProvenance(next)
        }
    }

    public var isActive: Bool { !dismissed }

    public func mergingProvenance(from other: ExpansionLead) -> ExpansionLead {
        var merged = self
        merged.provenancePostIDs = Self.boundedProvenance(provenancePostIDs + other.provenancePostIDs)
        if merged.provenanceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.provenanceLabel = other.provenanceLabel
        }
        return merged
    }

    public func referencesProvenancePost(_ postID: String) -> Bool {
        let trimmed = postID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return provenancePostIDs.contains(trimmed)
    }

    public func currentMicroWeight(
        now: Date = Date(),
        halfLifeNs: UInt64 = EngagementMath.defaultHalfLifeNs
    ) -> UInt64 {
        EngagementMath.decayLeadWeight(
            weight: EngagementMath.microWeight(fromUnit: weight),
            now: now,
            lastEngagedAt: lastEngagedAt,
            halfLifeNs: halfLifeNs
        )
    }

    public func isDormant(
        now: Date = Date(),
        halfLifeNs: UInt64 = EngagementMath.defaultHalfLifeNs,
        threshold: UInt64 = EngagementMath.defaultPruneThreshold
    ) -> Bool {
        dismissed
            || dormant
            || EngagementMath.shouldPrune(weight: currentMicroWeight(now: now, halfLifeNs: halfLifeNs), threshold: threshold)
    }

    public func isSchedulable(
        now: Date = Date(),
        halfLifeNs: UInt64 = EngagementMath.defaultHalfLifeNs,
        threshold: UInt64 = EngagementMath.defaultPruneThreshold
    ) -> Bool {
        isActive && !dormant && !isDormant(now: now, halfLifeNs: halfLifeNs, threshold: threshold)
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, value, provenancePostID, provenancePostIDs, provenanceLabel
        case weight, lastEngagedAt, lastFetchedAt, dismissed, dormant, metered
        case etag, lastModified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(LeadKind.self, forKey: .kind)
        value = try container.decode(String.self, forKey: .value)
        let decodedIDs = try container.decodeIfPresent([String].self, forKey: .provenancePostIDs) ?? []
        let legacyID = try container.decodeIfPresent(String.self, forKey: .provenancePostID) ?? ""
        provenancePostIDs = Self.boundedProvenance(decodedIDs.isEmpty ? [legacyID] : decodedIDs)
        provenanceLabel = try container.decodeIfPresent(String.self, forKey: .provenanceLabel) ?? ""
        weight = try container.decodeIfPresent(Double.self, forKey: .weight) ?? 0
        lastEngagedAt = try container.decodeIfPresent(Date.self, forKey: .lastEngagedAt) ?? Date(timeIntervalSince1970: 0)
        lastFetchedAt = try container.decodeIfPresent(Date.self, forKey: .lastFetchedAt)
        dismissed = try container.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
        dormant = try container.decodeIfPresent(Bool.self, forKey: .dormant) ?? false
        metered = try container.decodeIfPresent(Bool.self, forKey: .metered) ?? false
        etag = SourceHTTPValidators.sanitized(try container.decodeIfPresent(String.self, forKey: .etag))
        lastModified = SourceHTTPValidators.sanitized(
            try container.decodeIfPresent(String.self, forKey: .lastModified)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(value, forKey: .value)
        try container.encode(provenancePostID, forKey: .provenancePostID)
        try container.encode(provenancePostIDs, forKey: .provenancePostIDs)
        try container.encode(provenanceLabel, forKey: .provenanceLabel)
        try container.encode(weight, forKey: .weight)
        try container.encode(lastEngagedAt, forKey: .lastEngagedAt)
        try container.encodeIfPresent(lastFetchedAt, forKey: .lastFetchedAt)
        try container.encode(dismissed, forKey: .dismissed)
        try container.encode(dormant, forKey: .dormant)
        try container.encode(metered, forKey: .metered)
        try container.encodeIfPresent(etag, forKey: .etag)
        try container.encodeIfPresent(lastModified, forKey: .lastModified)
    }

    public static func boundedProvenance(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var bounded: [String] = []
        for raw in ids {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            bounded.append(trimmed)
            if bounded.count == EngagementLimits.maxProvenancePostIDs {
                break
            }
        }
        return bounded
    }
}

/// Per-user on-device engagement snapshot. Raw events never leave the device.
public struct EngagementSnapshot: Codable, Equatable, Sendable {
    public var events: [EngagementEvent]
    public var leads: [ExpansionLead]
    public var dismissedPostIDs: [String]
    /// Canonical URLs of dismissed posts, oldest first, so local-to-backend ID changes still hide the same story.
    public var dismissedCanonicalURLs: [String]
    /// Hard-muted lead IDs persisted separately so eviction of lead records cannot revive them.
    public var dismissedLeadIDs: [String]
    /// Handle (`@name`) to canonical `UC…` channel ID aliases.
    public var youtubeChannelAliases: [String: String]
    /// Per-user fetch-budget preset. Missing values fall back to Balanced.
    public var schedulerPreset: SchedulerPreset

    public init(
        events: [EngagementEvent] = [],
        leads: [ExpansionLead] = [],
        dismissedPostIDs: [String] = [],
        dismissedCanonicalURLs: [String] = [],
        dismissedLeadIDs: [String] = [],
        youtubeChannelAliases: [String: String] = [:],
        schedulerPreset: SchedulerPreset = .default
    ) {
        self.events = events
        self.leads = leads
        self.dismissedPostIDs = dismissedPostIDs
        self.dismissedCanonicalURLs = dismissedCanonicalURLs
        self.dismissedLeadIDs = dismissedLeadIDs
        self.youtubeChannelAliases = youtubeChannelAliases
        self.schedulerPreset = schedulerPreset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        events = try container.decodeIfPresent([EngagementEvent].self, forKey: .events) ?? []
        leads = try container.decodeIfPresent([ExpansionLead].self, forKey: .leads) ?? []
        dismissedPostIDs = try container.decodeIfPresent([String].self, forKey: .dismissedPostIDs) ?? []
        dismissedCanonicalURLs = try container.decodeIfPresent([String].self, forKey: .dismissedCanonicalURLs) ?? []
        dismissedLeadIDs = try container.decodeIfPresent([String].self, forKey: .dismissedLeadIDs) ?? []
        youtubeChannelAliases = try container.decodeIfPresent([String: String].self, forKey: .youtubeChannelAliases) ?? [:]
        schedulerPreset = SchedulerPreset.resolved(
            from: try container.decodeIfPresent(String.self, forKey: .schedulerPreset)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(events, forKey: .events)
        try container.encode(leads, forKey: .leads)
        try container.encode(dismissedPostIDs, forKey: .dismissedPostIDs)
        try container.encode(dismissedCanonicalURLs, forKey: .dismissedCanonicalURLs)
        try container.encode(dismissedLeadIDs, forKey: .dismissedLeadIDs)
        try container.encode(youtubeChannelAliases, forKey: .youtubeChannelAliases)
        try container.encode(schedulerPreset, forKey: .schedulerPreset)
    }

    enum CodingKeys: String, CodingKey {
        case events, leads, dismissedPostIDs, dismissedCanonicalURLs, dismissedLeadIDs, youtubeChannelAliases, schedulerPreset
    }

    public static let empty = EngagementSnapshot()
}

/// Pure dwell / playback evaluation used by the feed and unit tests.
public enum EngagementCapture: Sendable {
    /// Fast scrolls under 1s are ignored. Dwell records only after 10s on screen.
    public static func dwellKind(visibleDuration: TimeInterval) -> EngagementKind? {
        if visibleDuration < EngagementLimits.fastScrollSeconds {
            return nil
        }
        if visibleDuration >= EngagementLimits.dwellSeconds {
            return .dwell
        }
        return nil
    }

    public static func shouldCancelDwell(visibleDuration: TimeInterval) -> Bool {
        visibleDuration < EngagementLimits.dwellSeconds
    }

    public static func videoKind(playDuration: TimeInterval) -> EngagementKind? {
        playDuration > EngagementLimits.videoWatchSeconds ? .watchedVideo : nil
    }

    public static func event(
        for post: Post,
        kind: EngagementKind,
        timestamp: Date = Date()
    ) -> EngagementEvent {
        EngagementEvent(
            postID: post.id,
            canonicalURL: LocalPostID.canonicalKey(for: post.url),
            kind: kind,
            timestamp: timestamp
        )
    }
}

/// In-memory lead table with a hard dismissed-ID guard.
public struct LeadLedger: Equatable, Sendable {
    public private(set) var leads: [ExpansionLead]
    public private(set) var dismissedIDs: Set<String>
    public private(set) var youtubeChannelAliases: [String: String]

    public init(
        leads: [ExpansionLead] = [],
        dismissedIDs: Set<String> = [],
        youtubeChannelAliases: [String: String] = [:]
    ) {
        self.leads = []
        self.dismissedIDs = dismissedIDs
        self.youtubeChannelAliases = youtubeChannelAliases
        for lead in leads {
            if lead.dismissed {
                self.dismissedIDs.insert(lead.id)
            }
            self.leads.append(lead)
        }
        self.leads = Self.bounded(self.leads)
        expandDismissedAliases()
    }

    public func lead(id: String) -> ExpansionLead? {
        leads.first { $0.id == id }
    }

    public var activeLeads: [ExpansionLead] {
        leads.filter(\.isActive)
    }

    public mutating func linkYouTube(handle: String, channelID: String) {
        guard let normalizedHandle = LeadExtractor.normalizedYouTubeChannel(handle),
              normalizedHandle.hasPrefix("@"),
              let canonical = YouTubeSourceFetcher.validatedChannelID(channelID)
        else { return }
        youtubeChannelAliases[normalizedHandle] = canonical
        if dismissedIDs.contains(youtubeLeadID(handle: normalizedHandle))
            || dismissedIDs.contains(youtubeLeadID(channelID: canonical)) {
            dismissedIDs.insert(youtubeLeadID(handle: normalizedHandle))
            dismissedIDs.insert(youtubeLeadID(channelID: canonical))
        }
        migrateAliasedYouTubeLeads()
        muteAliasedYouTubeLeads()
    }

    public func canonicalLeadID(for lead: ExpansionLead) -> String {
        guard lead.kind == .youtubeChannel else { return lead.id }
        if let channelID = YouTubeSourceFetcher.validatedChannelID(lead.value) {
            return youtubeLeadID(channelID: channelID)
        }
        if let handle = LeadExtractor.normalizedYouTubeChannel(lead.value),
           let channelID = youtubeChannelAliases[handle] {
            return youtubeLeadID(channelID: channelID)
        }
        return lead.id
    }

    /// Inserts or refreshes a lead. Dismissed IDs are never overwritten, reactivated, or revived.
    @discardableResult
    public mutating func upsert(_ incoming: ExpansionLead) -> ExpansionLead? {
        let incoming = canonicalized(incoming)
        let canonicalID = canonicalLeadID(for: incoming)
        if isDismissed(incoming.id) || isDismissed(canonicalID) {
            return lead(id: incoming.id) ?? lead(id: canonicalID)
        }
        if incoming.dismissed {
            return dismiss(id: incoming.id, seed: incoming)
        }
        if let index = leads.firstIndex(where: { $0.id == incoming.id || $0.id == canonicalID }) {
            var existing = leads[index]
            if existing.dismissed {
                dismissedIDs.insert(existing.id)
                return existing
            }
            existing.weight = min(1.0, max(existing.weight, incoming.weight) + incoming.weight * 0.25)
            existing.lastEngagedAt = max(existing.lastEngagedAt, incoming.lastEngagedAt)
            existing.dormant = false
            existing = existing.mergingProvenance(from: incoming)
            if existing.lastFetchedAt == nil {
                existing.lastFetchedAt = incoming.lastFetchedAt
            }
            if existing.etag == nil {
                existing.etag = incoming.etag
            }
            if existing.lastModified == nil {
                existing.lastModified = incoming.lastModified
            }
            leads[index] = existing
            leads = Self.bounded(leads)
            return existing
        }
        leads.append(incoming)
        leads = Self.bounded(leads)
        return incoming
    }

    public func canonicalized(_ lead: ExpansionLead) -> ExpansionLead {
        guard lead.kind == .youtubeChannel else { return lead }
        let canonicalID = canonicalLeadID(for: lead)
        guard canonicalID != lead.id, canonicalID.hasPrefix("youtube:UC") else { return lead }
        var rewritten = lead
        rewritten.id = canonicalID
        rewritten.value = String(canonicalID.dropFirst("youtube:".count))
        return rewritten
    }

    public mutating func migrateAliasedYouTubeLeads() {
        for (handle, channelID) in youtubeChannelAliases {
            let handleID = youtubeLeadID(handle: handle)
            guard let index = leads.firstIndex(where: { $0.id == handleID }) else { continue }
            var migrated = leads[index]
            leads.remove(at: index)
            migrated.id = youtubeLeadID(channelID: channelID)
            migrated.value = channelID
            upsert(migrated)
        }
    }

    /// Hard-mutes a lead ID. Later automated rediscovery cannot revive it.
    @discardableResult
    public mutating func dismiss(id: String, seed: ExpansionLead? = nil) -> ExpansionLead {
        dismissedIDs.insert(id)
        if let seed {
            dismissedIDs.insert(canonicalLeadID(for: seed))
        }
        if dismissedIDs.count > EngagementLimits.maxDismissedLeads {
            let overflow = dismissedIDs.count - EngagementLimits.maxDismissedLeads
            for extra in dismissedIDs.sorted().suffix(overflow) where extra != id {
                dismissedIDs.remove(extra)
            }
        }
        expandDismissedAliases()
        if let index = leads.firstIndex(where: { $0.id == id }) {
            leads[index].dismissed = true
            leads[index].weight = 0
            muteAliasedYouTubeLeads()
            return leads[index]
        }
        let muted = ExpansionLead(
            id: id,
            kind: seed?.kind ?? Self.kind(from: id),
            value: seed?.value ?? id,
            provenancePostID: seed?.provenancePostID ?? "",
            provenanceLabel: seed?.provenanceLabel ?? "Dismissed",
            weight: 0,
            lastEngagedAt: seed?.lastEngagedAt ?? Date(),
            dismissed: true,
            provenancePostIDs: seed?.provenancePostIDs ?? [],
            metered: seed?.metered ?? false
        )
        leads.append(muted)
        leads = Self.bounded(leads)
        muteAliasedYouTubeLeads()
        return muted
    }

    /// Synchronously hard-mutes every stored lead discovered from this post.
    /// Shared leads are muted when any of their provenance posts is dismissed.
    public mutating func dismissLeads(provenancePostID: String) {
        let matching = leads.filter { $0.referencesProvenancePost(provenancePostID) }
        for lead in matching {
            dismiss(id: lead.id, seed: lead)
        }
    }

    /// Explicit user re-add. Automated rediscovery must never call this.
    @discardableResult
    public mutating func revive(_ incoming: ExpansionLead) -> ExpansionLead? {
        let incoming = canonicalized(incoming)
        dismissedIDs.remove(incoming.id)
        dismissedIDs.remove(canonicalLeadID(for: incoming))
        if let index = leads.firstIndex(where: { $0.id == incoming.id }) {
            leads[index].dismissed = false
            leads[index].dormant = false
            leads[index].weight = incoming.weight
            leads[index].lastEngagedAt = incoming.lastEngagedAt
            leads[index] = leads[index].mergingProvenance(from: incoming)
            return leads[index]
        }
        var revived = incoming
        revived.dismissed = false
        revived.dormant = false
        leads.append(revived)
        leads = Self.bounded(leads)
        return revived
    }

    public mutating func reengage(id: String, boost: Double = 1.0, now: Date = Date()) {
        guard let index = leads.firstIndex(where: { $0.id == id }) else { return }
        guard !leads[index].dismissed, !isDismissed(id) else { return }
        let next = EngagementMath.reengage(
            weight: EngagementMath.microWeight(fromUnit: leads[index].weight),
            boost: EngagementMath.microWeight(fromUnit: boost)
        )
        leads[index].weight = EngagementMath.unitWeight(fromMicro: next)
        leads[index].lastEngagedAt = now
        leads[index].dormant = false
    }

    /// Marks leads whose read-only decayed score is below the prune threshold.
    /// Stored `weight` and `lastEngagedAt` stay unchanged so decay cannot compound.
    public mutating func markDormantLeads(now: Date = Date()) {
        for index in leads.indices where leads[index].isActive {
            if leads[index].isDormant(now: now) {
                leads[index].dormant = true
            }
        }
    }

    public mutating func markFetched(id: String, at date: Date) {
        guard let index = leads.firstIndex(where: { $0.id == id }) else { return }
        leads[index].lastFetchedAt = date
    }

    public mutating func applyHTTPValidators(id: String, validators: SourceHTTPValidators) {
        guard let index = leads.firstIndex(where: { $0.id == id }) else { return }
        leads[index].applyHTTPValidators(validators)
    }

    public mutating func clearHTTPValidators() {
        for index in leads.indices {
            leads[index].etag = nil
            leads[index].lastModified = nil
        }
    }

    public func shouldFetch(_ lead: ExpansionLead, now: Date = Date()) -> Bool {
        guard lead.isActive, !isDismissed(lead.id), !isDismissed(canonicalLeadID(for: lead)) else {
            return false
        }
        guard let lastFetchedAt = lead.lastFetchedAt else { return true }
        return now.timeIntervalSince(lastFetchedAt) >= EngagementLimits.leadFetchCooldown
    }

    public func isDismissed(_ id: String) -> Bool {
        if dismissedIDs.contains(id) || (lead(id: id)?.dismissed ?? false) {
            return true
        }
        if id.hasPrefix("youtube:@") {
            let handle = String(id.dropFirst("youtube:".count))
            if let channelID = youtubeChannelAliases[handle] {
                let canonical = youtubeLeadID(channelID: channelID)
                return dismissedIDs.contains(canonical) || (lead(id: canonical)?.dismissed ?? false)
            }
        }
        if id.hasPrefix("youtube:UC") {
            for (handle, channelID) in youtubeChannelAliases where youtubeLeadID(channelID: channelID) == id {
                let handleID = youtubeLeadID(handle: handle)
                if dismissedIDs.contains(handleID) || (lead(id: handleID)?.dismissed ?? false) {
                    return true
                }
            }
        }
        return false
    }

    private mutating func expandDismissedAliases() {
        for (handle, channelID) in youtubeChannelAliases {
            let handleID = youtubeLeadID(handle: handle)
            let channelLeadID = youtubeLeadID(channelID: channelID)
            if dismissedIDs.contains(handleID) || dismissedIDs.contains(channelLeadID) {
                dismissedIDs.insert(handleID)
                dismissedIDs.insert(channelLeadID)
            }
        }
    }

    private mutating func muteAliasedYouTubeLeads() {
        expandDismissedAliases()
        for index in leads.indices where leads[index].kind == .youtubeChannel {
            if isDismissed(leads[index].id) || isDismissed(canonicalLeadID(for: leads[index])) {
                leads[index].dismissed = true
                leads[index].weight = 0
                dismissedIDs.insert(leads[index].id)
            }
        }
    }

    private func youtubeLeadID(handle: String) -> String { "youtube:\(handle)" }
    private func youtubeLeadID(channelID: String) -> String { "youtube:\(channelID)" }

    private static func bounded(_ leads: [ExpansionLead]) -> [ExpansionLead] {
        let dismissed = leads.filter(\.dismissed)
        let active = leads.filter { !$0.dismissed }
            .sorted { lhs, rhs in
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                if lhs.lastEngagedAt != rhs.lastEngagedAt { return lhs.lastEngagedAt > rhs.lastEngagedAt }
                return lhs.id < rhs.id
            }
        // Evict oldest/lowest-weight active leads first. Dismissed records stay until
        // the dedicated dismissed-ID set is persisted; never drop a mute to make room.
        let keptDismissed = dismissed
        let keptActive = Array(active.prefix(EngagementLimits.maxLeads))
        return keptActive + keptDismissed
    }

    private static func kind(from id: String) -> LeadKind {
        if id.hasPrefix("github:") { return .githubRepo }
        if id.hasPrefix("youtube:") { return .youtubeChannel }
        if id.hasPrefix("x:") { return .xAuthor }
        return .rssFeed
    }
}

/// Selects which active leads may be fetched in one cycle.
public enum LeadFetchScheduler: Sendable {
    public static func rankedDueLeads(
        from ledger: LeadLedger,
        now: Date = Date()
    ) -> [ExpansionLead] {
        ledger.activeLeads
            .filter { $0.kind.isFetchable }
            .filter { ledger.shouldFetch($0, now: now) && $0.isSchedulable(now: now) }
            .sorted { lhs, rhs in
                let left = lhs.currentMicroWeight(now: now)
                let right = rhs.currentMicroWeight(now: now)
                if left != right { return left > right }
                if lhs.lastEngagedAt != rhs.lastEngagedAt { return lhs.lastEngagedAt > rhs.lastEngagedAt }
                return lhs.id < rhs.id
            }
    }

    public static func dueLeads(
        from ledger: LeadLedger,
        now: Date = Date(),
        limit: Int = EngagementLimits.maxLeadsPerFetchCycle,
        preset: SchedulerPreset = .default,
        coreIDs: [String] = [],
        cycleSize: Int = EngagementLimits.defaultFetchCycleSize
    ) -> [ExpansionLead] {
        guard limit > 0 else { return [] }
        let ranked = rankedDueLeads(from: ledger, now: now)
        let free = ranked.filter { !$0.metered }.map(\.id)
        let metered = ranked.filter(\.metered).map(\.id)
        let allocation = FetchBudgetAllocator.allocate(
            n: cycleSize,
            leadShare: preset.leadShare,
            meteredShare: preset.meteredShare,
            core: coreIDs,
            free: free,
            metered: metered
        )
        let allowed = Set(allocation.inferred)
        let selected = ranked.filter { allowed.contains($0.id) }
        return Array(selected.prefix(limit))
    }
}
