import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct FeedSourceFetcher: Sendable {
    private let hackerNews: any SourceFetching
    private let youtube: any SourceFetching

    public init(
        hackerNews: any SourceFetching,
        youtube: any SourceFetching
    ) {
        self.hackerNews = hackerNews
        self.youtube = youtube
    }

    public init(session: URLSession = .shared) {
        self.hackerNews = HackerNewsSourceFetcher(session: session)
        self.youtube = YouTubeSourceFetcher(session: session)
    }

    public func fetchCandidates(
        from sources: [FeedSource],
        limit: Int = SourceFetchLimits.defaultLimit
    ) async -> FeedSourceFetchResult {
        let clamped = SourceFetchLimits.clampedLimit(limit)
        let enabled = sources.enumerated().filter { $0.element.isEnabled }

        var ordered: [(Int, Result<[CandidatePost], SourceFetchFailure>)] = []
        ordered.reserveCapacity(enabled.count)

        await withTaskGroup(of: (Int, Result<[CandidatePost], SourceFetchFailure>).self) { group in
            for (index, source) in enabled {
                group.addTask {
                    await self.fetchIsolated(source: source, index: index, limit: clamped)
                }
            }
            for await item in group {
                ordered.append(item)
            }
        }

        ordered.sort { $0.0 < $1.0 }

        var candidates: [CandidatePost] = []
        var errors: [SourceFetchFailure] = []
        for (_, result) in ordered {
            switch result {
            case .success(let posts):
                candidates.append(contentsOf: posts)
            case .failure(let failure):
                errors.append(failure)
            }
        }

        return FeedSourceFetchResult(
            candidates: Self.deduplicated(candidates),
            errors: errors
        )
    }

    private func fetchIsolated(
        source: FeedSource,
        index: Int,
        limit: Int
    ) async -> (Int, Result<[CandidatePost], SourceFetchFailure>) {
        do {
            let posts = try await fetchOne(source: source, limit: limit)
            return (index, .success(posts))
        } catch let error as SourceFetchError {
            return (
                index,
                .failure(
                    SourceFetchFailure(
                        sourceID: source.id,
                        kind: source.kind,
                        identifier: source.identifier,
                        error: error
                    )
                )
            )
        } catch {
            return (
                index,
                .failure(
                    SourceFetchFailure(
                        sourceID: source.id,
                        kind: source.kind,
                        identifier: source.identifier,
                        error: .transport(error.localizedDescription)
                    )
                )
            )
        }
    }

    private func fetchOne(source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        switch source.kind {
        case .x:
            throw SourceFetchError.unsupportedSource(.x)
        case .hackernews:
            return try await hackerNews.fetchCandidates(for: source, limit: limit)
        case .youtube:
            return try await youtube.fetchCandidates(for: source, limit: limit)
        }
    }

    static func deduplicated(_ candidates: [CandidatePost]) -> [CandidatePost] {
        var indexByKey: [String: Int] = [:]
        var unique: [CandidatePost] = []
        unique.reserveCapacity(candidates.count)

        for candidate in candidates {
            let key = CanonicalURL.key(for: candidate.url) ?? candidate.url.absoluteString
            if let existingIndex = indexByKey[key] {
                if CanonicalURL.richness(of: candidate) > CanonicalURL.richness(of: unique[existingIndex]) {
                    unique[existingIndex] = candidate
                }
                continue
            }
            indexByKey[key] = unique.count
            unique.append(candidate)
        }
        return unique
    }
}
