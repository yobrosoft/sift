import Foundation

/// Maps expansion leads onto saved `FeedSource` values and decides when a lead
/// has earned automatic promotion.
public enum LeadSourcePromotion: Sendable {
    public static let minimumDistinctPosts = 2

    public static func feedSourceDraft(from lead: ExpansionLead) -> (kind: SourceKind, identifier: String)? {
        switch lead.kind {
        case .xAuthor:
            guard let handle = LeadExtractor.normalizedXHandle(lead.value) else { return nil }
            return (.x, "@\(handle)")
        case .youtubeChannel:
            guard let channel = LeadExtractor.normalizedYouTubeChannel(lead.value) else { return nil }
            return (.youtube, channel)
        case .githubRepo, .rssFeed:
            return nil
        }
    }

    public static func leadID(for source: FeedSource) -> String? {
        switch source.kind {
        case .x:
            return LeadExtractor.xAuthorLeadID(handle: source.identifier)
        case .youtube:
            return LeadExtractor.youtubeLeadID(channel: source.identifier)
        case .hackernews:
            return nil
        }
    }

    public static func matches(_ source: FeedSource, lead: ExpansionLead) -> Bool {
        guard let draft = feedSourceDraft(from: lead) else { return false }
        return source.kind == draft.kind
            && FeedSource.normalizedIdentifier(for: source.identifier)
            == FeedSource.normalizedIdentifier(for: draft.identifier)
    }

    public static func isAlreadySaved(_ lead: ExpansionLead, in sources: [FeedSource]) -> Bool {
        sources.contains { matches($0, lead: lead) }
    }

    /// Positive engagement across at least two distinct posts, with bounded provenance.
    public static func shouldPromote(_ lead: ExpansionLead) -> Bool {
        guard lead.isActive, !lead.dismissed, !lead.dormant else { return false }
        guard feedSourceDraft(from: lead) != nil else { return false }
        let distinct = ExpansionLead.boundedProvenance(lead.provenancePostIDs)
        return distinct.count >= minimumDistinctPosts
    }
}
