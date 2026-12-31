import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Resolved YouTube channel identity from cache or a real HTML fetch.
public struct YouTubeChannelIdentity: Equatable, Sendable {
    public var handle: String?
    public var channelID: String?

    public init(handle: String? = nil, channelID: String? = nil) {
        self.handle = handle
        self.channelID = channelID
    }

    public var isEmpty: Bool {
        handle == nil && channelID == nil
    }
}

public struct ExpansionLeadFetchResult: Equatable, Sendable {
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

public protocol ExpansionLeadFetching: Sendable {
    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost]
    func fetchLead(for lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult
    func fetchHTML(from url: URL) async throws -> String
    func canonicalYouTubeChannelID(for identifier: String) async throws -> String?
    func cachedYouTubeIdentity(for url: URL) -> YouTubeChannelIdentity?
    func resolveYouTubeIdentity(for url: URL) async throws -> YouTubeChannelIdentity
}

extension ExpansionLeadFetching {
    public func fetchLead(for lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        let candidates = try await fetchCandidates(for: lead, limit: limit)
        return ExpansionLeadFetchResult(candidates: candidates)
    }
}

extension ExpansionLeadFetching {
    public func canonicalYouTubeChannelID(for identifier: String) async throws -> String? {
        YouTubeSourceFetcher.validatedChannelID(identifier)
    }

    public func cachedYouTubeIdentity(for url: URL) -> YouTubeChannelIdentity? {
        guard let channel = LeadExtractor.youtubeChannel(from: url),
              let channelID = YouTubeSourceFetcher.validatedChannelID(channel)
        else {
            return nil
        }
        return YouTubeChannelIdentity(handle: nil, channelID: channelID)
    }

    public func resolveYouTubeIdentity(for url: URL) async throws -> YouTubeChannelIdentity {
        if let cached = cachedYouTubeIdentity(for: url) {
            return cached
        }
        let html = try await fetchHTML(from: url)
        let parsed = LeadExtractor.youtubeIdentity(fromHTML: html)
        let handle = parsed.handle ?? LeadExtractor.youtubeChannel(from: url).flatMap { value in
            value.hasPrefix("@") ? value : nil
        }
        return YouTubeChannelIdentity(handle: handle, channelID: parsed.channelID)
    }
}

public struct ExpansionLeadFetcher: ExpansionLeadFetching, Sendable {
    private let session: URLSession
    private let youtube: YouTubeSourceFetcher
    private let handleChannelIDStore: any YouTubeHandleChannelIDStoring

    public init(
        session: URLSession = SourceHTTPSession.make(),
        handleChannelIDStore: any YouTubeHandleChannelIDStoring = UserDefaultsYouTubeHandleChannelIDStore()
    ) {
        self.session = session
        self.handleChannelIDStore = handleChannelIDStore
        self.youtube = YouTubeSourceFetcher(session: session, handleChannelIDStore: handleChannelIDStore)
    }

    public func canonicalYouTubeChannelID(for identifier: String) async throws -> String? {
        try await youtube.resolveChannelID(from: identifier)
    }

    public func cachedYouTubeIdentity(for url: URL) -> YouTubeChannelIdentity? {
        guard let channel = LeadExtractor.youtubeChannel(from: url) else { return nil }
        if let channelID = YouTubeSourceFetcher.validatedChannelID(channel) {
            return YouTubeChannelIdentity(handle: nil, channelID: channelID)
        }
        if channel.hasPrefix("@"),
           let cached = handleChannelIDStore.channelID(forHandle: channel) {
            return YouTubeChannelIdentity(handle: channel, channelID: cached)
        }
        return nil
    }

    public func resolveYouTubeIdentity(for url: URL) async throws -> YouTubeChannelIdentity {
        if let cached = cachedYouTubeIdentity(for: url) {
            return cached
        }

        let html = try await fetchHTML(from: url)
        let parsed = LeadExtractor.youtubeIdentity(fromHTML: html)
        let handle = parsed.handle ?? Self.youtubeHandle(from: url)
        let channelID = parsed.channelID ?? YouTubeSourceFetcher.extractChannelID(from: html)
        if let handle, let channelID {
            handleChannelIDStore.store(channelID: channelID, forHandle: handle)
        }
        return YouTubeChannelIdentity(handle: handle, channelID: channelID)
    }

    public func fetchHTML(from url: URL) async throws -> String {
        let data = try await SourceHTTPClient.get(
            session: session,
            url: url,
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8",
            maxBytes: Self.htmlByteLimit(for: url)
        )
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw SourceFetchError.decoding
        }
        populateHandleCache(fromHTML: html, pageURL: url)
        return html
    }

    static func htmlByteLimit(for url: URL) -> Int {
        isYouTubeHTMLURL(url) ? SourceFetchLimits.maxYouTubeHTMLBytes : SourceFetchLimits.maxHTMLBytes
    }

    static func isYouTubeHTMLURL(_ url: URL) -> Bool {
        guard let safe = WebURL.httpURL(from: url),
              let host = safe.host.flatMap(WebURL.normalizedHost)
        else {
            return false
        }
        let youtubeHosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com",
            "youtube-nocookie.com", "www.youtube-nocookie.com",
        ]
        return youtubeHosts.contains(host)
    }

    private static func youtubeHandle(from url: URL) -> String? {
        guard let channel = LeadExtractor.youtubeChannel(from: url), channel.hasPrefix("@") else {
            return nil
        }
        return channel
    }

    private func populateHandleCache(fromHTML html: String, pageURL: URL) {
        let identity = LeadExtractor.youtubeIdentity(fromHTML: html)
        if let handle = identity.handle, let channelID = identity.channelID {
            handleChannelIDStore.store(channelID: channelID, forHandle: handle)
            return
        }
        if let handle = Self.youtubeHandle(from: pageURL),
           let channelID = identity.channelID ?? YouTubeSourceFetcher.extractChannelID(from: html) {
            handleChannelIDStore.store(channelID: channelID, forHandle: handle)
        }
    }

    public func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        try await fetchLead(for: lead, limit: limit).candidates
    }

    public func fetchLead(for lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        guard lead.isActive else { return ExpansionLeadFetchResult(candidates: []) }
        let clamped = SourceFetchLimits.clampedLimit(limit)
        switch lead.kind {
        case .githubRepo:
            return ExpansionLeadFetchResult(candidates: try await fetchGitHub(lead: lead, limit: clamped))
        case .rssFeed:
            return try await fetchRSS(lead: lead, limit: clamped)
        case .youtubeChannel:
            return try await fetchYouTube(lead: lead, limit: clamped)
        case .xAuthor:
            // X author leads are fetched through saved `.x` sources after promotion.
            return ExpansionLeadFetchResult(candidates: [])
        }
    }

    private func fetchGitHub(lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        let parts = lead.value.split(separator: "/").map(String.init)
        guard parts.count == 2 else { throw SourceFetchError.invalidIdentifier }
        let owner = parts[0]
        let repo = parts[1]
        let repoURL = try githubAPIURL(path: "/repos/\(owner)/\(repo)")
        let repoData = try await SourceHTTPClient.get(
            session: session,
            url: repoURL,
            accept: "application/vnd.github+json",
            maxBytes: SourceFetchLimits.maxJSONBytes
        )
        let metadata: GitHubRepoPayload
        do {
            metadata = try JSONDecoder().decode(GitHubRepoPayload.self, from: repoData)
        } catch {
            throw SourceFetchError.decoding
        }

        var candidates: [CandidatePost] = []
        if let release = try await fetchLatestRelease(owner: owner, repo: repo) {
            candidates.append(release)
        }
        if let homepage = WebURL.httpURL(from: metadata.htmlURL) {
            candidates.append(
                CandidatePost(
                    platform: .web,
                    title: metadata.fullName,
                    url: homepage,
                    author: metadata.owner?.login,
                    body: HTMLText.plainExcerpt(from: metadata.description, limit: SourceFetchLimits.excerptLength),
                    publishedAt: metadata.pushedAt.flatMap(RFC3339.parse),
                    sourceID: nil
                )
            )
        }
        return Array(FeedSourceFetcher.deduplicated(candidates).prefix(limit))
    }

    private func fetchLatestRelease(owner: String, repo: String) async throws -> CandidatePost? {
        let url = try githubAPIURL(path: "/repos/\(owner)/\(repo)/releases/latest")
        do {
            let data = try await SourceHTTPClient.get(
                session: session,
                url: url,
                accept: "application/vnd.github+json",
                maxBytes: SourceFetchLimits.maxJSONBytes
            )
            let release = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
            guard let htmlURL = WebURL.httpURL(from: release.htmlURL) else { return nil }
            let title = release.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (title?.isEmpty == false) ? title! : "\(owner)/\(repo) \(release.tagName)"
            return CandidatePost(
                platform: .web,
                title: resolvedTitle,
                url: htmlURL,
                author: owner,
                body: HTMLText.excerpt(from: release.body, limit: SourceFetchLimits.excerptLength),
                publishedAt: release.publishedAt.flatMap(RFC3339.parse)
            )
        } catch let error as SourceFetchError {
            if case .httpStatus(404) = error {
                return nil
            }
            throw error
        }
    }

    private func fetchRSS(lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        guard let url = WebURL.httpURL(from: lead.value) else {
            throw SourceFetchError.invalidURL
        }
        let existing = lead.httpValidators
        let fetch = try await SourceHTTPClient.getConditional(
            session: session,
            url: url,
            accept: "application/rss+xml, application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.8",
            maxBytes: SourceFetchLimits.maxXMLBytes,
            validators: existing
        )
        if fetch.notModified {
            return ExpansionLeadFetchResult(
                candidates: [],
                validators: existing.mergingNotModified(fetch.validators),
                notModified: true
            )
        }
        let candidates = try RSSFeedParser.parse(fetch.data, sourceID: nil, limit: limit, feedURL: url)
        return ExpansionLeadFetchResult(
            candidates: candidates,
            validators: SourceHTTPValidators.replacingAfterSuccess(fetch.validators),
            notModified: false
        )
    }

    private func fetchYouTube(lead: ExpansionLead, limit: Int) async throws -> ExpansionLeadFetchResult {
        var source = FeedSource(kind: .youtube, identifier: lead.value)
        source.applyHTTPValidators(lead.httpValidators)
        let payload = try await youtube.fetchPayload(for: source, limit: limit)
        return ExpansionLeadFetchResult(
            candidates: payload.candidates,
            validators: payload.validators,
            notModified: payload.notModified
        )
    }

    private func githubAPIURL(path: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = path
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw SourceFetchError.invalidURL
        }
        return url
    }
}

private struct GitHubRepoPayload: Decodable {
    var fullName: String
    var htmlURL: String
    var description: String?
    var pushedAt: String?
    var owner: GitHubOwnerPayload?

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case htmlURL = "html_url"
        case description
        case pushedAt = "pushed_at"
        case owner
    }
}

private struct GitHubOwnerPayload: Decodable {
    var login: String
}

private struct GitHubReleasePayload: Decodable {
    var name: String?
    var tagName: String
    var htmlURL: String
    var body: String?
    var publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case name
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case publishedAt = "published_at"
    }
}
