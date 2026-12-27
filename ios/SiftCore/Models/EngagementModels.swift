import Foundation

public enum EngagementLimits {
    public static let maxEvents = 200
    public static let maxLeads = 80
    public static let maxDismissedLeads = 120
    public static let maxDismissedPosts = 200
    public static let fastScrollSeconds: TimeInterval = 1
    public static let dwellSeconds: TimeInterval = 10
    public static let videoWatchSeconds: TimeInterval = 15
    /// Skip refetching a lead inside this window to stay under public API limits.
    public static let leadFetchCooldown: TimeInterval = 30 * 60
    /// Hard cap on expansion-lead fetches in one background/engagement cycle.
    public static let maxLeadsPerFetchCycle = 4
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
}

public struct ExpansionLead: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: LeadKind
    public var value: String
    public var provenancePostID: String
    public var provenanceLabel: String
    public var weight: Double
    public var lastEngagedAt: Date
    public var lastFetchedAt: Date?
    public var dismissed: Bool

    public init(
        id: String,
        kind: LeadKind,
        value: String,
        provenancePostID: String,
        provenanceLabel: String,
        weight: Double,
        lastEngagedAt: Date,
        lastFetchedAt: Date? = nil,
        dismissed: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.value = value
        self.provenancePostID = provenancePostID
        self.provenanceLabel = provenanceLabel
        self.weight = weight
        self.lastEngagedAt = lastEngagedAt
        self.lastFetchedAt = lastFetchedAt
        self.dismissed = dismissed
    }

    public var isActive: Bool { !dismissed }
}

/// Per-user on-device engagement snapshot. Raw events never leave the device.
public struct EngagementSnapshot: Codable, Equatable, Sendable {
    public var events: [EngagementEvent]
    public var leads: [ExpansionLead]
    public var dismissedPostIDs: [String]
    /// Hard-muted lead IDs persisted separately so eviction of lead records cannot revive them.
    public var dismissedLeadIDs: [String]
    /// Handle (`@name`) to canonical `UC…` channel ID aliases.
    public var youtubeChannelAliases: [String: String]

    public init(
        events: [EngagementEvent] = [],
        leads: [ExpansionLead] = [],
        dismissedPostIDs: [String] = [],
        dismissedLeadIDs: [String] = [],
        youtubeChannelAliases: [String: String] = [:]
    ) {
        self.events = events
        self.leads = leads
        self.dismissedPostIDs = dismissedPostIDs
        self.dismissedLeadIDs = dismissedLeadIDs
        self.youtubeChannelAliases = youtubeChannelAliases
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        events = try container.decodeIfPresent([EngagementEvent].self, forKey: .events) ?? []
        leads = try container.decodeIfPresent([ExpansionLead].self, forKey: .leads) ?? []
        dismissedPostIDs = try container.decodeIfPresent([String].self, forKey: .dismissedPostIDs) ?? []
        dismissedLeadIDs = try container.decodeIfPresent([String].self, forKey: .dismissedLeadIDs) ?? []
        youtubeChannelAliases = try container.decodeIfPresent([String: String].self, forKey: .youtubeChannelAliases) ?? [:]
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
            if existing.provenancePostID.isEmpty {
                existing.provenancePostID = incoming.provenancePostID
            }
            if existing.lastFetchedAt == nil {
                existing.lastFetchedAt = incoming.lastFetchedAt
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
            dismissed: true
        )
        leads.append(muted)
        leads = Self.bounded(leads)
        muteAliasedYouTubeLeads()
        return muted
    }

    /// Synchronously hard-mutes every stored lead discovered from this post.
    public mutating func dismissLeads(provenancePostID: String) {
        let matching = leads.filter { $0.provenancePostID == provenancePostID }
        for lead in matching {
            dismiss(id: lead.id, seed: lead)
        }
    }

    public mutating func markFetched(id: String, at date: Date) {
        guard let index = leads.firstIndex(where: { $0.id == id }) else { return }
        leads[index].lastFetchedAt = date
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
                return lhs.lastEngagedAt > rhs.lastEngagedAt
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
        return .rssFeed
    }
}

/// Selects which active leads may be fetched in one cycle.
public enum LeadFetchScheduler: Sendable {
    public static func dueLeads(
        from ledger: LeadLedger,
        now: Date = Date(),
        limit: Int = EngagementLimits.maxLeadsPerFetchCycle
    ) -> [ExpansionLead] {
        let due = ledger.activeLeads
            .filter { ledger.shouldFetch($0, now: now) }
            .sorted { lhs, rhs in
                switch (lhs.lastFetchedAt, rhs.lastFetchedAt) {
                case (nil, nil):
                    return lhs.weight > rhs.weight
                case (nil, _?):
                    return true
                case (_?, nil):
                    return false
                case (let left?, let right?):
                    if left != right { return left < right }
                    return lhs.weight > rhs.weight
                }
            }
        guard limit > 0 else { return [] }
        return Array(due.prefix(limit))
    }
}
