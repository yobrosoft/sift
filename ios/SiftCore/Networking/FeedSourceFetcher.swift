import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol FeedSourceFetching: Sendable {
    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int
    ) async throws -> FeedSourceFetchResult
}

public struct FeedSourceFetcher: FeedSourceFetching, Sendable {
    private let hackerNews: any SourceFetching
    private let youtube: any SourceFetching
    private let x: (any SourceFetching)?

    public init(
        hackerNews: any SourceFetching,
        youtube: any SourceFetching,
        x: (any SourceFetching)? = nil
    ) {
        self.hackerNews = hackerNews
        self.youtube = youtube
        self.x = x
    }

    public init(
        session: URLSession = SourceHTTPSession.make(),
        youtubeHandleChannelIDStore: any YouTubeHandleChannelIDStoring = UserDefaultsYouTubeHandleChannelIDStore()
    ) {
        self.hackerNews = HackerNewsSourceFetcher(session: session)
        self.youtube = YouTubeSourceFetcher(
            session: session,
            handleChannelIDStore: youtubeHandleChannelIDStore
        )
        self.x = nil
    }

    /// Enables on-device X fetching with the given bearer-token provider.
    public init(
        session: URLSession = SourceHTTPSession.make(),
        xSession: URLSession? = nil,
        xTokenProvider: any XBearerTokenProviding,
        xUserID: String,
        xStateStore: any XFetchStateStoring = UserDefaultsXFetchStateStore(),
        youtubeHandleChannelIDStore: any YouTubeHandleChannelIDStoring = UserDefaultsYouTubeHandleChannelIDStore(),
        xMaxResults: Int = XFetchLimits.defaultMaxResults,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.hackerNews = HackerNewsSourceFetcher(session: session)
        self.youtube = YouTubeSourceFetcher(
            session: session,
            handleChannelIDStore: youtubeHandleChannelIDStore
        )
        self.x = XSourceFetcher(
            session: xSession ?? XHTTPSession.make(),
            tokenProvider: xTokenProvider,
            userID: xUserID,
            stateStore: xStateStore,
            maxResults: xMaxResults,
            now: now
        )
    }

    public func fetchCandidates(
        from sources: [FeedSource],
        limit: Int = SourceFetchLimits.defaultLimit
    ) async throws -> FeedSourceFetchResult {
        let clamped = SourceFetchLimits.clampedLimit(limit)
        let enabled = Array(sources.enumerated().filter { $0.element.isSchedulable })

        var ordered: [(Int, Result<[CandidatePost], SourceFetchFailure>)] = []
        ordered.reserveCapacity(enabled.count)

        try await withThrowingTaskGroup(of: (Int, Result<[CandidatePost], SourceFetchFailure>).self) { group in
            var nextIndex = 0
            let maxInFlight = min(SourceFetchLimits.maxConcurrentFetches, enabled.count)

            func enqueueNext() {
                guard nextIndex < enabled.count else { return }
                let (index, source) = enabled[nextIndex]
                nextIndex += 1
                group.addTask {
                    try await self.fetchIsolated(source: source, index: index, limit: clamped)
                }
            }

            for _ in 0..<maxInFlight {
                enqueueNext()
            }

            while let item = try await group.next() {
                ordered.append(item)
                enqueueNext()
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
    ) async throws -> (Int, Result<[CandidatePost], SourceFetchFailure>) {
        try Task.checkCancellation()
        do {
            let posts = try await fetchOne(source: source, limit: limit)
            return (index, .success(posts))
        } catch {
            if SourceHTTPClient.isCancellation(error) || Task.isCancelled {
                throw CancellationError()
            }
            if let fetchError = error as? SourceFetchError {
                return (
                    index,
                    .failure(
                        SourceFetchFailure(
                            sourceID: source.id,
                            kind: source.kind,
                            identifier: source.identifier,
                            error: fetchError
                        )
                    )
                )
            }
            if let xError = error as? XSourceFetchError {
                return (
                    index,
                    .failure(
                        SourceFetchFailure(
                            sourceID: source.id,
                            kind: source.kind,
                            identifier: source.identifier,
                            error: xError.asSourceFetchError
                        )
                    )
                )
            }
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
            guard let x else {
                throw SourceFetchError.unsupportedSource(.x)
            }
            return try await x.fetchCandidates(for: source, limit: limit)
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
