import Foundation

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
    public static let maxSavedCount = 100

    public var id: UUID
    public var kind: SourceKind
    public var identifier: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        kind: SourceKind,
        identifier: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.identifier = identifier
        self.isEnabled = isEnabled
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
            return "You can save up to \(FeedSource.maxSavedCount) sources."
        case .notFound:
            return "That source is no longer saved."
        case .notSignedIn:
            return "Sign in to save sources for this account."
        }
    }
}
