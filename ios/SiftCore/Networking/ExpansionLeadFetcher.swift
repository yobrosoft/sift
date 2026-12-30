import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol ExpansionLeadFetching: Sendable {
    func fetchCandidates(for lead: ExpansionLead, limit: Int) async throws -> [CandidatePost]
    func fetchHTML(from url: URL) async throws -> String
    func canonicalYouTubeChannelID(for identifier: String) async throws -> String?
}

extension ExpansionLeadFetching {
    public func canonicalYouTubeChannelID(for identifier: String) async throws -> String? {
        YouTubeSourceFetcher.validatedChannelID(identifier)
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

    public func fetchHTML(from url: URL) async throws -> String {
        if let handle = Self.youtubeHandle(from: url),
           let cached = handleChannelIDStore.channelID(forHandle: handle) {
            return Self.cachedChannelHTML(handle: handle, channelID: cached)
        }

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
              var host = safe.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        while host.hasSuffix(".") { host.removeLast() }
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

    private static func cachedChannelHTML(handle: String, channelID: String) -> String {
        let sanitized = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
        return """
        <html><head>
        <link rel="canonical" href="https://www.youtube.com/channel/\(channelID)">
        <link rel="canonical" href="https://www.youtube.com/@\(sanitized)">
        </head></html>
        """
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
        guard lead.isActive else { return [] }
        let clamped = SourceFetchLimits.clampedLimit(limit)
        switch lead.kind {
        case .githubRepo:
            return try await fetchGitHub(lead: lead, limit: clamped)
        case .rssFeed:
            return try await fetchRSS(lead: lead, limit: clamped)
        case .youtubeChannel:
            return try await fetchYouTube(lead: lead, limit: clamped)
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

    private func fetchRSS(lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        guard let url = WebURL.httpURL(from: lead.value) else {
            throw SourceFetchError.invalidURL
        }
        let data = try await SourceHTTPClient.get(
            session: session,
            url: url,
            accept: "application/rss+xml, application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.8",
            maxBytes: SourceFetchLimits.maxXMLBytes
        )
        return try RSSFeedParser.parse(data, sourceID: nil, limit: limit, feedURL: url)
    }

    private func fetchYouTube(lead: ExpansionLead, limit: Int) async throws -> [CandidatePost] {
        let source = FeedSource(kind: .youtube, identifier: lead.value)
        return try await youtube.fetchCandidates(for: source, limit: limit)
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
