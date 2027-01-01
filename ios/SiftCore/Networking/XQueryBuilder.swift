import Foundation

public enum XFetchLimits {
    public static let maxQueryLength = 512
    /// Historical packing ceiling kept for older callers and tests. Refresh execution uses `maxBatchesPerRefresh`.
    public static let maxBatchCount = 8
    /// Default per-refresh cap on X API v2 search batches.
    public static let maxBatchesPerRefresh = 4
    /// Upper bound on packed queries retained for rotation across large source lists.
    public static let maxPackedBatchCount = 256
    public static let defaultMaxResults = 15
    public static let minMaxResults = 10
    /// Shared cap for every recent-search request, including multi-source OR batches.
    public static let maxMaxResults = 100
    public static let multiSourceMaxResults = 15
    /// Cold fetches and stale-watermark retries look back at most this far.
    public static let coldLookback: TimeInterval = 24 * 60 * 60
    /// Keep `start_time` safely behind `now` so X does not reject it for clock skew.
    public static let startTimeSkewGuard: TimeInterval = 30
    /// Twitter snowflake epoch in milliseconds.
    public static let snowflakeEpochMilliseconds: Int64 = 1_288_834_974_657
    /// Isolate a warm source whose snowflake watermark lags the freshest warm peer by more than this.
    public static let laggingWatermarkInterval: TimeInterval = 24 * 60 * 60
    public static let maxPersistedSinceIDs = 200
    public static let retweetFilter = "-is:retweet"
    public static let searchHost = "api.x.com"
    public static let searchPath = "/2/tweets/search/recent"
    public static let tweetFields = "created_at,author_id,entities,note_tweet,attachments,referenced_tweets"
    public static let expansions = "author_id,attachments.media_keys,referenced_tweets.id,referenced_tweets.id.attachments.media_keys,referenced_tweets.id.author_id"
    public static let userFields = "username,name"
    public static let mediaFields = "url,preview_image_url,type,variants"
    public static let maxMediaURLsPerPost = 4
    /// Prefer the highest HTTPS `video/mp4` variant at or below this bitrate for mobile playback.
    public static let maxMobileVideoBitRate = 2_500_000

    public static func clampedMaxResults(_ requested: Int) -> Int {
        if requested <= 0 {
            return defaultMaxResults
        }
        return min(max(requested, minMaxResults), maxMaxResults)
    }

    public static func clampedBatchesPerRefresh(_ requested: Int) -> Int {
        min(max(requested, 1), maxBatchesPerRefresh)
    }

    /// Builds `tweet.fields` for the current expansion toggles. `note_tweet` stays on.
    public static func resolvedTweetFields(includeReplyParents: Bool, includeMedia: Bool) -> String {
        var fields = ["created_at", "author_id", "entities", "note_tweet"]
        if includeMedia {
            fields.append("attachments")
        }
        if includeReplyParents {
            fields.append("referenced_tweets")
        }
        return fields.joined(separator: ",")
    }

    /// Builds `expansions`. `author_id` is always requested.
    public static func resolvedExpansions(includeReplyParents: Bool, includeMedia: Bool) -> String {
        var values = ["author_id"]
        if includeMedia {
            values.append("attachments.media_keys")
        }
        if includeReplyParents {
            values.append("referenced_tweets.id")
            if includeMedia {
                values.append("referenced_tweets.id.attachments.media_keys")
            }
            values.append("referenced_tweets.id.author_id")
        }
        return values.joined(separator: ",")
    }
}

public enum XSourceFetchError: Error, Equatable, LocalizedError, Sendable {
    case missingToken
    case unauthorized
    case forbidden
    case rateLimited
    case invalidQuery
    case oversizedQuery
    case batchLimitExceeded
    case unsupportedSource(SourceKind)
    case invalidURL
    case httpStatus(Int)
    case oversizedResponse
    case decoding
    case transport
    case nonHTTPResponse

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            return "Add an X API Bearer Token to fetch X sources."
        case .unauthorized:
            return "The X API rejected the Bearer Token."
        case .forbidden:
            return "The X API denied access for this Bearer Token."
        case .rateLimited:
            return "The X API rate limit was reached."
        case .invalidQuery:
            return "That X source query is invalid."
        case .oversizedQuery:
            return "That X source query exceeds the 512-character limit."
        case .batchLimitExceeded:
            return "Too many X search batches were required for this refresh."
        case .unsupportedSource(let kind):
            return "\(kind.displayName) is not available for on-device X fetching."
        case .invalidURL:
            return "The X API URL is invalid."
        case .httpStatus(let status):
            return "The X API returned HTTP \(status)."
        case .oversizedResponse:
            return "The X API response was too large."
        case .decoding:
            return "The X API response could not be read."
        case .transport:
            return "The X API request failed."
        case .nonHTTPResponse:
            return "The X API returned a non-HTTP response."
        }
    }

    public var asSourceFetchError: SourceFetchError {
        switch self {
        case .missingToken:
            return .missingXBearerToken
        case .unauthorized:
            return .xUnauthorized
        case .forbidden:
            return .xForbidden
        case .rateLimited:
            return .xRateLimited
        case .invalidQuery:
            return .invalidXQuery
        case .oversizedQuery:
            return .oversizedXQuery
        case .batchLimitExceeded:
            return .xBatchLimitExceeded
        case .unsupportedSource(let kind):
            return .unsupportedSource(kind)
        case .invalidURL:
            return .invalidURL
        case .httpStatus(let status):
            return .httpStatus(status)
        case .oversizedResponse:
            return .oversizedResponse
        case .decoding:
            return .decoding
        case .transport:
            return .transport("The X API request failed.")
        case .nonHTTPResponse:
            return .nonHTTPResponse
        }
    }
}

/// One packed recent-search query plus the source identifiers that produced it.
public struct XQueryBatch: Equatable, Sendable {
    public var query: String
    public var identifiers: [String]

    public init(query: String, identifiers: [String]) {
        self.query = query
        self.identifiers = identifiers
    }
}

public enum XQueryBuilder {
    /// Maps a source identifier to a search clause. Empty or whitespace-only input is skipped.
    public static func clause(from identifier: String) throws -> String? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("@") {
            guard let handle = sanitizedHandle(trimmed) else {
                throw XSourceFetchError.invalidQuery
            }
            return "from:\(handle)"
        }

        guard let topic = sanitizedTopic(trimmed) else {
            throw XSourceFetchError.invalidQuery
        }
        return topic
    }

    /// Stable watermark / dedupe key. Handles keep a leading `@` and are lowercased.
    public static func watermarkKey(for identifier: String) -> String? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("@") {
            guard let handle = sanitizedHandle(trimmed) else { return nil }
            return "@\(handle.lowercased())"
        }
        guard sanitizedTopic(trimmed) != nil else { return nil }
        return FeedSource.normalizedIdentifier(for: trimmed)
    }

    /// Handle text without `@`, lowercased, when `identifier` is a handle source.
    public static func normalizedHandle(from identifier: String) -> String? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("@") else { return nil }
        return sanitizedHandle(trimmed)?.lowercased()
    }

    /// Unquoted topic text when `identifier` is a topic source.
    public static func topicText(from identifier: String) -> String? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("@") else { return nil }
        guard let quoted = sanitizedTopic(trimmed), quoted.count >= 2 else { return nil }
        return String(quoted.dropFirst().dropLast())
    }

    /// Quotes a topic phrase after stripping quotes and control characters so operators cannot escape.
    public static func sanitizedTopic(_ raw: String) -> String? {
        let stripped = raw.unicodeScalars.compactMap { scalar -> Character? in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return " "
            }
            if scalar == "\"" || scalar == "\\" {
                return nil
            }
            return Character(scalar)
        }
        let collapsed = String(stripped)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return "\"\(collapsed)\""
    }

    /// Builds a single recent-search query, appending `-is:retweet` and enforcing the 512-character cap.
    public static func query(from identifier: String) throws -> String {
        guard let clause = try clause(from: identifier) else {
            throw XSourceFetchError.invalidQuery
        }
        return try finalizedQuery(clauses: [clause])
    }

    /// Packs identifiers into as few queries as possible without exceeding 512 characters.
    /// Empty inputs are skipped. Duplicate normalized handles/topics are dropped.
    /// Parentheses keep `OR` groups correct under current X operator precedence.
    public static func batches(from identifiers: [String]) throws -> [String] {
        try packedBatches(from: identifiers).map(\.query)
    }

    /// Packs identifiers and retains membership so callers can attribute tweets and watermarks.
    public static func packedBatches(from identifiers: [String]) throws -> [XQueryBatch] {
        var packedItems: [(identifier: String, clause: String)] = []
        packedItems.reserveCapacity(identifiers.count)
        var seen: Set<String> = []
        for identifier in identifiers {
            guard let clause = try clause(from: identifier) else { continue }
            let key = watermarkKey(for: identifier) ?? clause.lowercased()
            guard seen.insert(key).inserted else { continue }
            packedItems.append((identifier, clause))
        }
        guard !packedItems.isEmpty else { return [] }

        var batches: [XQueryBatch] = []
        var current: [(identifier: String, clause: String)] = []

        for item in packedItems {
            let candidateClauses = current.map(\.clause) + [item.clause]
            if queryLength(clauses: candidateClauses) <= XFetchLimits.maxQueryLength {
                current.append(item)
                continue
            }
            if current.isEmpty {
                throw XSourceFetchError.oversizedQuery
            }
            batches.append(
                XQueryBatch(
                    query: try finalizedQuery(clauses: current.map(\.clause)),
                    identifiers: current.map(\.identifier)
                )
            )
            if batches.count >= XFetchLimits.maxPackedBatchCount {
                throw XSourceFetchError.batchLimitExceeded
            }
            current = [item]
            if queryLength(clauses: [item.clause]) > XFetchLimits.maxQueryLength {
                throw XSourceFetchError.oversizedQuery
            }
        }

        if !current.isEmpty {
            batches.append(
                XQueryBatch(
                    query: try finalizedQuery(clauses: current.map(\.clause)),
                    identifiers: current.map(\.identifier)
                )
            )
        }
        if batches.count > XFetchLimits.maxPackedBatchCount {
            throw XSourceFetchError.batchLimitExceeded
        }
        return batches
    }

    public static func sanitizedHandle(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") {
            value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard (1...15).contains(value.count) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    static func finalizedQuery(clauses: [String]) throws -> String {
        let query = assembledQuery(clauses: clauses)
        guard !query.isEmpty else {
            throw XSourceFetchError.invalidQuery
        }
        guard query.count <= XFetchLimits.maxQueryLength else {
            throw XSourceFetchError.oversizedQuery
        }
        return query
    }

    static func queryLength(clauses: [String]) -> Int {
        assembledQuery(clauses: clauses).count
    }

    static func assembledQuery(clauses: [String]) -> String {
        guard !clauses.isEmpty else { return "" }
        let body: String
        if clauses.count == 1 {
            body = clauses[0]
        } else {
            body = "(\(clauses.joined(separator: " OR ")))"
        }
        return "\(body) \(XFetchLimits.retweetFilter)"
    }
}
