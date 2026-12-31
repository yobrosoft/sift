import Foundation

/// Cached `ETag` / `Last-Modified` validators for conditional RSS, Atom, and YouTube fetches.
public struct SourceHTTPValidators: Equatable, Hashable, Sendable, Codable {
    public static let maxLength = 512
    public static let empty = SourceHTTPValidators()

    public var etag: String?
    public var lastModified: String?

    public init(etag: String? = nil, lastModified: String? = nil) {
        self.etag = Self.sanitized(etag)
        self.lastModified = Self.sanitized(lastModified)
    }

    public var isEmpty: Bool {
        etag == nil && lastModified == nil
    }

    /// Trims, then drops values that are empty, contain CR/LF, or exceed 512 characters.
    public static func sanitized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength else { return nil }
        if trimmed.contains("\r") || trimmed.contains("\n") {
            return nil
        }
        return trimmed
    }

    public static func from(response: HTTPURLResponse) -> SourceHTTPValidators {
        SourceHTTPValidators(
            etag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    public func apply(to request: inout URLRequest) {
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
    }

    /// `304` keeps prior validators unless the response supplies replacements.
    public func mergingNotModified(_ response: SourceHTTPValidators) -> SourceHTTPValidators {
        SourceHTTPValidators(
            etag: response.etag ?? etag,
            lastModified: response.lastModified ?? lastModified
        )
    }

    /// `200` replaces stored validators and clears any header the response omitted.
    public static func replacingAfterSuccess(_ response: SourceHTTPValidators) -> SourceHTTPValidators {
        response
    }

    enum CodingKeys: String, CodingKey {
        case etag, lastModified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        etag = Self.sanitized(try container.decodeIfPresent(String.self, forKey: .etag))
        lastModified = Self.sanitized(try container.decodeIfPresent(String.self, forKey: .lastModified))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(etag, forKey: .etag)
        try container.encodeIfPresent(lastModified, forKey: .lastModified)
    }
}

/// Result of a conditional feed GET. `304` is a successful empty body.
public struct SourceHTTPFetch: Equatable, Sendable {
    public var data: Data
    public var statusCode: Int
    public var validators: SourceHTTPValidators

    public init(data: Data, statusCode: Int, validators: SourceHTTPValidators) {
        self.data = data
        self.statusCode = statusCode
        self.validators = validators
    }

    public var notModified: Bool { statusCode == 304 }
}
