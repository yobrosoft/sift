import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol FeedSourceFetching: Sendable {
    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int
    ) async throws -> FeedSourceFetchResult

    /// Streams per-source (or per-batch) results as they complete. Default emits one combined batch.
    func fetchCandidates(
        from sources: [FeedSource],
        limit: Int,
        onBatch: (@Sendable (FeedSourceFetchResult) async -> Void)?
    ) async throws -> FeedSourceFetchResult
}

extension FeedSourceFetching {
    public func fetchCandidates(
        from sources: [FeedSource],
        limit: Int,
        onBatch: (@Sendable (FeedSourceFetchResult) async -> Void)?
    ) async throws -> FeedSourceFetchResult {
        let result = try await fetchCandidates(from: sources, limit: limit)
        if let onBatch {
            await onBatch(result)
        }
        return result
    }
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
        try await fetchCandidates(from: sources, limit: limit, onBatch: nil)
    }

    public func fetchCandidates(
        from sources: [FeedSource],
        limit: Int,
        onBatch: (@Sendable (FeedSourceFetchResult) async -> Void)?
    ) async throws -> FeedSourceFetchResult {
        let clamped = SourceFetchLimits.clampedLimit(limit)
        let enabled = Array(sources.enumerated().filter { $0.element.isSchedulable }.prefix(FeedSource.maxActiveCount))

        var ordered: [(Int, Result<SourceFetchBatchItem, SourceFetchFailure>)] = []
        ordered.reserveCapacity(enabled.count)

        try await withThrowingTaskGroup(of: (Int, Result<SourceFetchBatchItem, SourceFetchFailure>).self) { group in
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
                if let onBatch {
                    await onBatch(Self.batchResult(from: item.1))
                }
                enqueueNext()
            }
        }

        ordered.sort { $0.0 < $1.0 }

        var candidates: [CandidatePost] = []
        var errors: [SourceFetchFailure] = []
        var validators: [UUID: SourceHTTPValidators] = [:]
        var fetchedIDs: [UUID] = []
        for (_, result) in ordered {
            switch result {
            case .success(let item):
                candidates.append(contentsOf: item.candidates)
                if let sourceValidators = item.validators {
                    validators[item.sourceID] = sourceValidators
                }
                fetchedIDs.append(item.sourceID)
            case .failure(let failure):
                errors.append(failure)
            }
        }

        return FeedSourceFetchResult(
            candidates: Self.deduplicated(candidates),
            errors: errors,
            validatorsBySourceID: validators,
            fetchedSourceIDs: fetchedIDs
        )
    }

    private func fetchIsolated(
        source: FeedSource,
        index: Int,
        limit: Int
    ) async throws -> (Int, Result<SourceFetchBatchItem, SourceFetchFailure>) {
        try Task.checkCancellation()
        do {
            let payload = try await fetchOne(source: source, limit: limit)
            return (
                index,
                .success(
                    SourceFetchBatchItem(
                        sourceID: source.id,
                        candidates: payload.candidates,
                        validators: source.kind == .youtube ? payload.validators : nil
                    )
                )
            )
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

    private func fetchOne(source: FeedSource, limit: Int) async throws -> SourceCandidateFetch {
        switch source.kind {
        case .x:
            guard let x else {
                throw SourceFetchError.unsupportedSource(.x)
            }
            return try await x.fetchPayload(for: source, limit: limit)
        case .hackernews:
            return try await hackerNews.fetchPayload(for: source, limit: limit)
        case .youtube:
            return try await youtube.fetchPayload(for: source, limit: limit)
        }
    }

    fileprivate static func batchResult(
        from result: Result<SourceFetchBatchItem, SourceFetchFailure>
    ) -> FeedSourceFetchResult {
        switch result {
        case .success(let item):
            var validators: [UUID: SourceHTTPValidators] = [:]
            if let sourceValidators = item.validators {
                validators[item.sourceID] = sourceValidators
            }
            return FeedSourceFetchResult(
                candidates: item.candidates,
                errors: [],
                validatorsBySourceID: validators,
                fetchedSourceIDs: [item.sourceID]
            )
        case .failure(let failure):
            return FeedSourceFetchResult(candidates: [], errors: [failure])
        }
    }

    public static func deduplicated(_ candidates: [CandidatePost]) -> [CandidatePost] {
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

private struct SourceFetchBatchItem: Sendable {
    var sourceID: UUID
    var candidates: [CandidatePost]
    var validators: SourceHTTPValidators?
}
