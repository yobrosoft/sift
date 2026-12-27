import Foundation

public enum EngagementLimits {
    public static let maxEvents = 200
    public static let maxLeads = 80
    public static let maxDismissedLeads = 120
    public static let maxDismissedPosts = 200
    public static let fastScrollSeconds: TimeInterval = 1
    public static let dwellSeconds: TimeInterval = 10
    public static let videoWatchSeconds: TimeInterval = 15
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
    public var dismissed: Bool

    public init(
        id: String,
        kind: LeadKind,
        value: String,
        provenancePostID: String,
        provenanceLabel: String,
        weight: Double,
        lastEngagedAt: Date,
        dismissed: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.value = value
        self.provenancePostID = provenancePostID
        self.provenanceLabel = provenanceLabel
        self.weight = weight
        self.lastEngagedAt = lastEngagedAt
        self.dismissed = dismissed
    }

    public var isActive: Bool { !dismissed }
}

/// Per-user on-device engagement snapshot. Raw events never leave the device.
public struct EngagementSnapshot: Codable, Equatable, Sendable {
    public var events: [EngagementEvent]
    public var leads: [ExpansionLead]
    public var dismissedPostIDs: [String]

    public init(
        events: [EngagementEvent] = [],
        leads: [ExpansionLead] = [],
        dismissedPostIDs: [String] = []
    ) {
        self.events = events
        self.leads = leads
        self.dismissedPostIDs = dismissedPostIDs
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

    public init(leads: [ExpansionLead] = []) {
        self.leads = []
        self.dismissedIDs = []
        for lead in leads {
            if lead.dismissed {
                dismissedIDs.insert(lead.id)
            }
            self.leads.append(lead)
        }
        self.leads = Self.bounded(self.leads)
    }

    public func lead(id: String) -> ExpansionLead? {
        leads.first { $0.id == id }
    }

    public var activeLeads: [ExpansionLead] {
        leads.filter(\.isActive)
    }

    /// Inserts or refreshes a lead. Dismissed IDs are never overwritten, reactivated, or revived.
    @discardableResult
    public mutating func upsert(_ incoming: ExpansionLead) -> ExpansionLead? {
        if dismissedIDs.contains(incoming.id) {
            return lead(id: incoming.id)
        }
        if incoming.dismissed {
            return dismiss(id: incoming.id, seed: incoming)
        }
        if let index = leads.firstIndex(where: { $0.id == incoming.id }) {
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
            leads[index] = existing
            leads = Self.bounded(leads)
            return existing
        }
        leads.append(incoming)
        leads = Self.bounded(leads)
        return incoming
    }

    /// Hard-mutes a lead ID. Later automated rediscovery cannot revive it.
    @discardableResult
    public mutating func dismiss(id: String, seed: ExpansionLead? = nil) -> ExpansionLead {
        dismissedIDs.insert(id)
        if let index = leads.firstIndex(where: { $0.id == id }) {
            leads[index].dismissed = true
            leads[index].weight = 0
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
        return muted
    }

    public func isDismissed(_ id: String) -> Bool {
        dismissedIDs.contains(id) || (lead(id: id)?.dismissed ?? false)
    }

    private static func bounded(_ leads: [ExpansionLead]) -> [ExpansionLead] {
        let dismissed = leads.filter(\.dismissed)
        let active = leads.filter { !$0.dismissed }
            .sorted { lhs, rhs in
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                return lhs.lastEngagedAt > rhs.lastEngagedAt
            }
        let keptDismissed = Array(dismissed.suffix(EngagementLimits.maxDismissedLeads))
        let keptActive = Array(active.prefix(EngagementLimits.maxLeads))
        return keptActive + keptDismissed
    }

    private static func kind(from id: String) -> LeadKind {
        if id.hasPrefix("github:") { return .githubRepo }
        if id.hasPrefix("youtube:") { return .youtubeChannel }
        return .rssFeed
    }
}
