import Foundation

public enum SourceOrigin: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case manual
    case generated
}

public enum SourceKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case x
    case hackernews
    case youtube

    public var platform: Platform {
        switch self {
        case .x: return .x
        case .hackernews: return .hackernews
        case .youtube: return .youtube
        }
    }

    public var displayName: String {
        switch self {
        case .x: return "X"
        case .hackernews: return "Hacker News"
        case .youtube: return "YouTube"
        }
    }

    public var inputPlaceholder: String {
        switch self {
        case .x: return "@handle or topic"
        case .hackernews: return "Top, Show HN, or topic"
        case .youtube: return "@channel or UC... ID"
        }
    }
}

public struct FeedSource: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let maxIdentifierLength = 200
    /// Active (non-archived) sources that participate in refresh scheduling.
    public static let maxActiveCount = 100
    /// Archived generated sources retained for later revival / inspection.
    public static let maxArchivedCount = 1_000
    /// Total saved sources across active + archived tiers (1,000+ pool).
    public static let maxSavedCount = maxActiveCount + maxArchivedCount
    public static let defaultManualAffinity = 500_000
    public static let defaultGeneratedAffinity = 200_000

    public var id: UUID
    public var kind: SourceKind
    public var identifier: String
    public var isEnabled: Bool
    /// Missing values decode as `.manual` so existing saved sources stay compatible.
    public var origin: SourceOrigin
    /// Integer affinity in `[0, SourceMaintenance.affinityMax]`.
    public var affinityScore: Int
    public var lastFetchedAt: Date?
    public var lastEngagedAt: Date?
    /// Last time passive decay windows were applied. Missing values fall back to `lastEngagedAt`.
    public var lastDecayedAt: Date?
    public var fetchCount: Int
    public var isArchived: Bool
    /// Cached `ETag` for conditional RSS/Atom/YouTube fetches. Missing values decode as `nil`.
    public var etag: String?
    /// Cached `Last-Modified` for conditional RSS/Atom/YouTube fetches. Missing values decode as `nil`.
    public var lastModified: String?

    public init(
        id: UUID = UUID(),
        kind: SourceKind,
        identifier: String,
        isEnabled: Bool = true,
        origin: SourceOrigin = .manual,
        affinityScore: Int? = nil,
        lastFetchedAt: Date? = nil,
        lastEngagedAt: Date? = nil,
        lastDecayedAt: Date? = nil,
        fetchCount: Int = 0,
        isArchived: Bool = false,
        etag: String? = nil,
        lastModified: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.identifier = identifier
        self.isEnabled = isEnabled
        self.origin = origin
        self.affinityScore = SourceMaintenance.clampAffinity(
            affinityScore ?? Self.defaultAffinity(for: origin)
        )
        self.lastFetchedAt = lastFetchedAt
        self.lastEngagedAt = lastEngagedAt
        self.lastDecayedAt = lastDecayedAt
        self.fetchCount = max(0, fetchCount)
        self.isArchived = isArchived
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

    public mutating func clearHTTPValidators() {
        etag = nil
        lastModified = nil
    }

    public var isGenerated: Bool { origin == .generated }
    public var isSchedulable: Bool { isEnabled && !isArchived }
    public var scheduleID: String { id.uuidString.lowercased() }

    public static func defaultAffinity(for origin: SourceOrigin) -> Int {
        origin == .generated ? defaultGeneratedAffinity : defaultManualAffinity
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, identifier, isEnabled, origin
        case affinityScore, lastFetchedAt, lastEngagedAt, lastDecayedAt, fetchCount, isArchived
        case etag, lastModified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(SourceKind.self, forKey: .kind)
        identifier = try container.decode(String.self, forKey: .identifier)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        if let raw = try container.decodeIfPresent(String.self, forKey: .origin),
           let parsed = SourceOrigin(rawValue: raw) {
            origin = parsed
        } else {
            origin = .manual
        }
        if let stored = try container.decodeIfPresent(Int.self, forKey: .affinityScore) {
            affinityScore = SourceMaintenance.clampAffinity(stored)
        } else {
            affinityScore = Self.defaultAffinity(for: origin)
        }
        lastFetchedAt = try container.decodeIfPresent(Date.self, forKey: .lastFetchedAt)
        lastEngagedAt = try container.decodeIfPresent(Date.self, forKey: .lastEngagedAt)
        lastDecayedAt = try container.decodeIfPresent(Date.self, forKey: .lastDecayedAt)
        fetchCount = max(0, try container.decodeIfPresent(Int.self, forKey: .fetchCount) ?? 0)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        etag = SourceHTTPValidators.sanitized(try container.decodeIfPresent(String.self, forKey: .etag))
        lastModified = SourceHTTPValidators.sanitized(
            try container.decodeIfPresent(String.self, forKey: .lastModified)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(identifier, forKey: .identifier)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(origin, forKey: .origin)
        try container.encode(affinityScore, forKey: .affinityScore)
        try container.encodeIfPresent(lastFetchedAt, forKey: .lastFetchedAt)
        try container.encodeIfPresent(lastEngagedAt, forKey: .lastEngagedAt)
        try container.encodeIfPresent(lastDecayedAt, forKey: .lastDecayedAt)
        try container.encode(fetchCount, forKey: .fetchCount)
        try container.encode(isArchived, forKey: .isArchived)
        try container.encodeIfPresent(etag, forKey: .etag)
        try container.encodeIfPresent(lastModified, forKey: .lastModified)
    }

    /// Trims, collapses whitespace, and normalizes a leading `@` for display.
    public static func displayIdentifier(from raw: String) -> String {
        let collapsed = collapseWhitespace(raw)
        guard collapsed.hasPrefix("@") else { return collapsed }
        let rest = String(collapsed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? "@" : "@\(rest)"
    }

    /// Case-insensitive key that keeps a leading `@` so handles and topics stay distinct.
    public static func normalizedIdentifier(for identifier: String) -> String {
        displayIdentifier(from: identifier).lowercased()
    }

    public static func dedupeKey(for identifier: String) -> String {
        normalizedIdentifier(for: identifier)
    }

    public static func validateIdentifier(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") {
            throw FeedSourceError.urlNotAllowed
        }
        let display = displayIdentifier(from: raw)
        if display.contains("://") {
            throw FeedSourceError.urlNotAllowed
        }
        let key = normalizedIdentifier(for: display)
        guard !key.isEmpty, key != "@" else {
            throw FeedSourceError.emptyIdentifier
        }
        guard display.count <= maxIdentifierLength else {
            throw FeedSourceError.identifierTooLong
        }
        return display
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

public enum FeedSourceError: Error, Equatable, LocalizedError, Sendable {
    case emptyIdentifier
    case identifierTooLong
    case urlNotAllowed
    case duplicate
    case limitReached
    case notFound
    case notSignedIn

    public var errorDescription: String? {
        switch self {
        case .emptyIdentifier:
            return "Enter a handle, channel, or topic."
        case .identifierTooLong:
            return "Keep source names under \(FeedSource.maxIdentifierLength) characters."
        case .urlNotAllowed:
            return "Enter a handle or topic, not a full URL."
        case .duplicate:
            return "That source is already added."
        case .limitReached:
            return "You can save up to \(FeedSource.maxSavedCount) sources (\(FeedSource.maxActiveCount) active)."
        case .notFound:
            return "That source is no longer saved."
        case .notSignedIn:
            return "Sign in to save sources for this account."
        }
    }
}
