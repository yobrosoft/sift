import Foundation

public enum XFetchLimits {
    public static let maxQueryLength = 512
    public static let maxBatchCount = 8
    public static let defaultMaxResults = 10
    public static let minMaxResults = 10
    public static let maxMaxResults = 100
    public static let defaultDailyPostReadCap = 100
    public static let maxPersistedSinceIDs = 200
    public static let retweetFilter = "-is:retweet"
    public static let searchHost = "api.x.com"
    public static let searchPath = "/2/tweets/search/recent"
    public static let tweetFields = "created_at,author_id,entities,note_tweet,attachments"
    public static let expansions = "author_id,attachments.media_keys"
    public static let userFields = "username,name"
    public static let mediaFields = "url,preview_image_url,type"
    public static let maxMediaURLsPerPost = 4

    public static func clampedMaxResults(_ requested: Int) -> Int {
        if requested <= 0 {
            return defaultMaxResults
        }
        return min(max(requested, minMaxResults), maxMaxResults)
    }

    public static func clampedDailyCap(_ requested: Int) -> Int {
        max(requested, 0)
    }
}

public enum XSourceFetchError: Error, Equatable, LocalizedError, Sendable {
    case missingToken
    case unauthorized
    case forbidden
    case rateLimited
    case dailyCapReached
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
        case .dailyCapReached:
            return "The daily X post-read budget was reached."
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
        case .dailyCapReached:
            return .xDailyCapReached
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
    /// Empty inputs are skipped. Parentheses keep `OR` groups correct under current X operator precedence.
    public static func batches(from identifiers: [String]) throws -> [String] {
        var clauses: [String] = []
        clauses.reserveCapacity(identifiers.count)
        for identifier in identifiers {
            if let clause = try clause(from: identifier) {
                clauses.append(clause)
            }
        }
        guard !clauses.isEmpty else { return [] }

        var batches: [String] = []
        var current: [String] = []

        for clause in clauses {
            let candidate = current + [clause]
            if queryLength(clauses: candidate) <= XFetchLimits.maxQueryLength {
                current = candidate
                continue
            }
            if current.isEmpty {
                throw XSourceFetchError.oversizedQuery
            }
            batches.append(try finalizedQuery(clauses: current))
            if batches.count >= XFetchLimits.maxBatchCount {
                throw XSourceFetchError.batchLimitExceeded
            }
            current = [clause]
            if queryLength(clauses: current) > XFetchLimits.maxQueryLength {
                throw XSourceFetchError.oversizedQuery
            }
        }

        if !current.isEmpty {
            batches.append(try finalizedQuery(clauses: current))
        }
        if batches.count > XFetchLimits.maxBatchCount {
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
