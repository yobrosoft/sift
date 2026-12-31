import Foundation

public enum SourceFetchLimits {
    public static let defaultLimit = 20
    public static let minLimit = 1
    public static let maxLimit = 50
    public static let requestTimeout: TimeInterval = 15
    public static let resourceTimeout: TimeInterval = 30
    public static let maxConcurrentFetches = 6
    public static let maxJSONBytes = 1_048_576
    public static let maxXMLBytes = 1_048_576
    public static let maxHTMLBytes = 2_097_152
    /// Real YouTube `/@handle` pages are ~2.5–3.1 MB, above the shared 2 MB HTML cap.
    public static let maxYouTubeHTMLBytes = 8 * 1024 * 1024
    public static let excerptLength = 280

    public static func clampedLimit(_ limit: Int) -> Int {
        min(max(limit, minLimit), maxLimit)
    }
}

public enum SourceFetchError: Error, Equatable, LocalizedError, Sendable {
    case invalidIdentifier
    case unsupportedIdentifier
    case unsupportedSource(SourceKind)
    case invalidURL
    case httpStatus(Int)
    case oversizedResponse
    case decoding
    case transport(String)
    case channelIDNotFound
    case nonHTTPResponse
    case missingXBearerToken
    case xUnauthorized
    case xForbidden
    case xRateLimited
    case invalidXQuery
    case oversizedXQuery
    case xBatchLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            return "That source identifier is invalid."
        case .unsupportedIdentifier:
            return "That source identifier is not supported for on-device fetching."
        case .unsupportedSource(let kind):
            return "\(kind.displayName) is not available for on-device fetching."
        case .invalidURL:
            return "The source URL is invalid."
        case .httpStatus(let status):
            return "The source returned HTTP \(status)."
        case .oversizedResponse:
            return "The source response was too large."
        case .decoding:
            return "The source response could not be read."
        case .transport(let message):
            return message
        case .channelIDNotFound:
            return "The YouTube channel ID could not be resolved."
        case .nonHTTPResponse:
            return "The source returned a non-HTTP response."
        case .missingXBearerToken:
            return "Add an X API Bearer Token to fetch X sources."
        case .xUnauthorized:
            return "The X API rejected the Bearer Token."
        case .xForbidden:
            return "The X API denied access for this Bearer Token."
        case .xRateLimited:
            return "The X API rate limit was reached."
        case .invalidXQuery:
            return "That X source query is invalid."
        case .oversizedXQuery:
            return "That X source query exceeds the 512-character limit."
        case .xBatchLimitExceeded:
            return "Too many X search batches were required for this refresh."
        }
    }
}

public struct SourceFetchFailure: Error, Equatable, Sendable {
    public var sourceID: UUID
    public var kind: SourceKind
    public var identifier: String
    public var error: SourceFetchError

    public init(sourceID: UUID, kind: SourceKind, identifier: String, error: SourceFetchError) {
        self.sourceID = sourceID
        self.kind = kind
        self.identifier = identifier
        self.error = error
    }
}

public struct FeedSourceFetchResult: Equatable, Sendable {
    public var candidates: [CandidatePost]
    public var errors: [SourceFetchFailure]
    /// Updated validators keyed by source ID after a successful RSS/Atom/YouTube fetch.
    public var validatorsBySourceID: [UUID: SourceHTTPValidators]
    public var fetchedSourceIDs: [UUID]

    public init(
        candidates: [CandidatePost],
        errors: [SourceFetchFailure],
        validatorsBySourceID: [UUID: SourceHTTPValidators] = [:],
        fetchedSourceIDs: [UUID] = []
    ) {
        self.candidates = candidates
        self.errors = errors
        self.validatorsBySourceID = validatorsBySourceID
        self.fetchedSourceIDs = fetchedSourceIDs
    }
}

public struct SourceCandidateFetch: Equatable, Sendable {
    public var candidates: [CandidatePost]
    public var validators: SourceHTTPValidators
    public var notModified: Bool

    public init(
        candidates: [CandidatePost],
        validators: SourceHTTPValidators = .empty,
        notModified: Bool = false
    ) {
        self.candidates = candidates
        self.validators = validators
        self.notModified = notModified
    }
}

public protocol SourceFetching: Sendable {
    func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost]
    func fetchPayload(for source: FeedSource, limit: Int) async throws -> SourceCandidateFetch
}

extension SourceFetching {
    public func fetchPayload(for source: FeedSource, limit: Int) async throws -> SourceCandidateFetch {
        let candidates = try await fetchCandidates(for: source, limit: limit)
        return SourceCandidateFetch(candidates: candidates)
    }
}
