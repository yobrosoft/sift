import Foundation

/// Maps expansion leads onto saved `FeedSource` values and decides when a lead
/// has earned automatic promotion.
public enum LeadSourcePromotion: Sendable {
    public static let minimumDistinctPosts = 2
    public static let maxPromotionsPerPass = 1
    /// Keep a few slots free so auto-generated sources cannot fill the saved-source cap.
    public static let reservedManualSlots = 5
    /// Active auto-promoted `.x` sources. Manual X sources are excluded from this cap.
    public static let maxGeneratedXSources = 5

    public static var maxGeneratedSources: Int {
        max(0, FeedSource.maxActiveCount - reservedManualSlots)
    }

    public static func generatedXSourceCount(in sources: [FeedSource]) -> Int {
        sources.filter { $0.kind == .x && $0.origin == .generated && !$0.isArchived }.count
    }

    public static func feedSourceDraft(
        from lead: ExpansionLead,
        youtubeAliases: [String: String] = [:]
    ) -> (kind: SourceKind, identifier: String)? {
        switch lead.kind {
        case .xAuthor:
            guard let handle = LeadExtractor.normalizedXHandle(lead.value) else { return nil }
            return (.x, "@\(handle)")
        case .youtubeChannel:
            guard let channel = LeadExtractor.normalizedYouTubeChannel(lead.value) else { return nil }
            if let channelID = YouTubeSourceFetcher.validatedChannelID(channel),
               let handle = preferredYouTubeHandle(forChannelID: channelID, aliases: youtubeAliases) {
                return (.youtube, handle)
            }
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

    public static func matches(
        _ source: FeedSource,
        lead: ExpansionLead,
        youtubeAliases: [String: String] = [:]
    ) -> Bool {
        guard source.kind == sourceKind(for: lead.kind) else { return false }
        switch lead.kind {
        case .xAuthor:
            guard let sourceHandle = LeadExtractor.normalizedXHandle(source.identifier),
                  let leadHandle = LeadExtractor.normalizedXHandle(lead.value)
            else { return false }
            return sourceHandle == leadHandle
        case .youtubeChannel:
            let sourceKeys = youtubeAliasKeys(for: source.identifier, aliases: youtubeAliases)
            let leadKeys = youtubeAliasKeys(for: lead.value, aliases: youtubeAliases)
                .union(youtubeAliasKeys(for: lead.id.replacingOccurrences(of: "youtube:", with: ""), aliases: youtubeAliases))
            return !sourceKeys.isDisjoint(with: leadKeys)
        case .githubRepo, .rssFeed:
            return false
        }
    }

    public static func isAlreadySaved(
        _ lead: ExpansionLead,
        in sources: [FeedSource],
        youtubeAliases: [String: String] = [:]
    ) -> Bool {
        sources.contains { matches($0, lead: lead, youtubeAliases: youtubeAliases) }
    }

    public static func canPromote(
        currentSourceCount: Int,
        generatedSourceCount: Int,
        kind: SourceKind? = nil,
        generatedXSourceCount: Int = 0,
        maxGeneratedXSources: Int = LeadSourcePromotion.maxGeneratedXSources
    ) -> Bool {
        guard currentSourceCount < FeedSource.maxActiveCount - reservedManualSlots,
              generatedSourceCount < maxGeneratedSources
        else {
            return false
        }
        if kind == .x {
            return generatedXSourceCount < max(0, maxGeneratedXSources)
        }
        return true
    }

    /// Positive engagement across at least two distinct posts, with bounded provenance.
    public static func shouldPromote(_ lead: ExpansionLead) -> Bool {
        guard lead.isActive, !lead.dismissed, !lead.dormant else { return false }
        guard feedSourceDraft(from: lead) != nil else { return false }
        let distinct = ExpansionLead.boundedProvenance(lead.provenancePostIDs)
        return distinct.count >= minimumDistinctPosts
    }

    public static func youtubeAliasKeys(
        for identifier: String,
        aliases: [String: String]
    ) -> Set<String> {
        var keys = Set<String>()
        guard let normalized = LeadExtractor.normalizedYouTubeChannel(identifier) else {
            let fallback = FeedSource.normalizedIdentifier(for: identifier)
            if !fallback.isEmpty { keys.insert(fallback) }
            return keys
        }
        keys.insert(FeedSource.normalizedIdentifier(for: normalized))
        if normalized.hasPrefix("@"), let channelID = aliases[normalized] {
            keys.insert(channelID.lowercased())
            keys.insert(FeedSource.normalizedIdentifier(for: channelID))
        }
        if let channelID = YouTubeSourceFetcher.validatedChannelID(normalized) {
            keys.insert(channelID.lowercased())
            for (handle, mapped) in aliases where mapped == channelID {
                keys.insert(FeedSource.normalizedIdentifier(for: handle))
            }
        }
        return keys
    }

    private static func preferredYouTubeHandle(
        forChannelID channelID: String,
        aliases: [String: String]
    ) -> String? {
        aliases
            .filter { $0.value == channelID }
            .map(\.key)
            .sorted()
            .first
    }

    private static func sourceKind(for leadKind: LeadKind) -> SourceKind? {
        switch leadKind {
        case .xAuthor: return .x
        case .youtubeChannel: return .youtube
        case .githubRepo, .rssFeed: return nil
        }
    }
}
