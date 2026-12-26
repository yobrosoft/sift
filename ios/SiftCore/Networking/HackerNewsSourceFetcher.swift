import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HackerNewsSourceFetcher: SourceFetching, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = SourceHTTPSession.make()) {
        self.session = session
    }

    public func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        guard source.kind == .hackernews else {
            throw SourceFetchError.unsupportedSource(source.kind)
        }

        let clamped = SourceFetchLimits.clampedLimit(limit)
        let url = try Self.searchURL(for: source.identifier, limit: clamped)
        let data = try await SourceHTTPClient.get(
            session: session,
            url: url,
            accept: "application/json",
            maxBytes: SourceFetchLimits.maxJSONBytes
        )

        let payload: AlgoliaSearchResponse
        do {
            payload = try JSONDecoder().decode(AlgoliaSearchResponse.self, from: data)
        } catch {
            throw SourceFetchError.decoding
        }

        var candidates: [CandidatePost] = []
        candidates.reserveCapacity(min(payload.hits.count, clamped))
        for hit in payload.hits {
            guard candidates.count < clamped else { break }
            guard let candidate = Self.candidate(from: hit, sourceID: source.id) else { continue }
            candidates.append(candidate)
        }
        return candidates
    }

    static func searchURL(for identifier: String, limit: Int) throws -> URL {
        let query = try parsedQuery(from: identifier)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "hn.algolia.com"
        components.path = query.path
        var items = [
            URLQueryItem(name: "tags", value: query.tags),
            URLQueryItem(name: "hitsPerPage", value: String(limit)),
        ]
        if let keywords = query.keywords {
            items.append(URLQueryItem(name: "query", value: keywords))
        }
        components.queryItems = items
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw SourceFetchError.invalidURL
        }
        return url
    }

    static func parsedQuery(from identifier: String) throws -> AlgoliaQuery {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SourceFetchError.invalidIdentifier
        }

        let collapsed = trimmed
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let lowered = collapsed.lowercased()

        if lowered == "frontpage" || lowered == "front page" || lowered == "front_page" || lowered == "top" {
            return AlgoliaQuery(path: "/api/v1/search", tags: "front_page", keywords: nil)
        }

        if lowered.hasPrefix("author:") {
            let rawUser = String(collapsed.dropFirst("author:".count))
            guard let username = sanitizedUsername(rawUser) else {
                throw SourceFetchError.invalidIdentifier
            }
            return AlgoliaQuery(
                path: "/api/v1/search_by_date",
                tags: "story,author_\(username)",
                keywords: nil
            )
        }

        if collapsed.hasPrefix("@") {
            guard let username = sanitizedUsername(collapsed) else {
                throw SourceFetchError.invalidIdentifier
            }
            return AlgoliaQuery(
                path: "/api/v1/search_by_date",
                tags: "story,author_\(username)",
                keywords: nil
            )
        }

        return AlgoliaQuery(path: "/api/v1/search_by_date", tags: "story", keywords: collapsed)
    }

    static func sanitizedUsername(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") {
            value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !value.isEmpty, value.count <= 64 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    static func candidate(from hit: AlgoliaHit, sourceID: UUID) -> CandidatePost? {
        let title = hit.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }

        guard let url = resolvedStoryURL(rawURL: hit.url, objectID: hit.objectID) else {
            return nil
        }

        let author = hit.author?.trimmingCharacters(in: .whitespacesAndNewlines)
        let publishedAt: Date?
        if let timestamp = hit.createdAtI {
            publishedAt = Date(timeIntervalSince1970: TimeInterval(timestamp))
        } else {
            publishedAt = nil
        }

        return CandidatePost(
            platform: .hackernews,
            title: title,
            url: url,
            author: (author?.isEmpty == false) ? author : nil,
            body: HTMLText.excerpt(from: hit.storyText, limit: SourceFetchLimits.excerptLength),
            thumbnailURL: nil,
            publishedAt: publishedAt,
            sourceID: sourceID
        )
    }

    /// Uses a validated story URL, falls back to the HN item page for text posts, and rejects unsafe URLs.
    static func resolvedStoryURL(rawURL: String?, objectID: String?) -> URL? {
        let trimmed = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return itemURL(objectID: objectID)
        }
        return WebURL.httpURL(from: trimmed)
    }

    static func itemURL(objectID: String?) -> URL? {
        guard let objectID else { return nil }
        let trimmed = objectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20, trimmed.allSatisfy(\.isNumber) else {
            return nil
        }
        return WebURL.httpURL(from: "https://news.ycombinator.com/item?id=\(trimmed)")
    }
}

struct AlgoliaQuery: Equatable {
    var path: String
    var tags: String
    var keywords: String?
}

struct AlgoliaSearchResponse: Decodable {
    var hits: [AlgoliaHit]
}

struct AlgoliaHit: Decodable {
    var title: String?
    var url: String?
    var author: String?
    var storyText: String?
    var createdAtI: Int?
    var objectID: String?

    enum CodingKeys: String, CodingKey {
        case title
        case url
        case author
        case storyText = "story_text"
        case createdAtI = "created_at_i"
        case objectID
    }
}
