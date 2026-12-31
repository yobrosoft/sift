import Foundation

/// Deterministic, offline lead extraction from URLs, post text, and HTML.
public enum LeadExtractor: Sendable {
    public static let githubReservedOwners: Set<String> = [
        "settings", "topics", "explore", "orgs", "search", "login", "logout",
        "signup", "join", "about", "pricing", "features", "marketplace",
        "notifications", "pulls", "issues", "codespaces", "sponsors",
        "collections", "events", "trending", "new", "organizations", "users",
        "account", "dashboard", "apps", "site", "security", "enterprise",
        "readme", "team", "mobile", "discussions", "watching", "stars",
        "sessions", "password_reset", "organizations", "customer-stories",
        "open-source", "solutions", "resources", "changelog", "git-guides",
    ]

    public static func leads(
        from post: Post,
        html: String? = nil,
        pageURL: URL? = nil,
        now: Date = Date(),
        weight: Double = 0.70
    ) -> [ExpansionLead] {
        var found: [ExpansionLead] = []
        var seen = Set<String>()

        func append(_ lead: ExpansionLead?) {
            guard let lead, seen.insert(lead.id).inserted else { return }
            found.append(lead)
        }

        for lead in xAuthorLeads(from: post, now: now, weight: weight) {
            append(lead)
        }

        for url in candidateURLs(from: post) {
            append(githubLead(from: url, post: post, now: now, weight: weight))
            append(youtubeLead(from: url, post: post, now: now, weight: weight))
        }

        if let html {
            let base = pageURL ?? post.url
            if LeadExtractor.youtubeChannel(from: base) == nil,
               let feed = discoverFeedURL(in: html, pageURL: base),
               !isYouTubeChannelFeed(feed) {
                append(rssLead(feedURL: feed, post: post, now: now, weight: weight))
            }
            if let channel = youtubeChannel(fromHTML: html) {
                append(youtubeLead(channel: channel, post: post, now: now, weight: weight))
            }
        }

        return found
    }

    /// Rebuilds expansion leads from a post plus page-derived feed and channel values.
    public static func leads(
        from post: Post,
        discoveredFeedURL: URL?,
        youtubeChannelFromPage: String?,
        now: Date = Date(),
        weight: Double = 0.70
    ) -> [ExpansionLead] {
        var found = leads(from: post, now: now, weight: weight)
        var seen = Set(found.map(\.id))

        func append(_ lead: ExpansionLead?) {
            guard let lead, seen.insert(lead.id).inserted else { return }
            found.append(lead)
        }

        if let discoveredFeedURL, !isYouTubeChannelFeed(discoveredFeedURL) {
            append(rssLead(feedURL: discoveredFeedURL, post: post, now: now, weight: weight))
        }
        if let youtubeChannelFromPage {
            append(youtubeLead(channel: youtubeChannelFromPage, post: post, now: now, weight: weight))
        }
        return found
    }

    public static func githubRepo(from url: URL) -> String? {
        guard let safe = WebURL.httpURL(from: url) else { return nil }
        guard let host = safe.host.flatMap(WebURL.normalizedHost) else { return nil }
        guard host == "github.com" || host == "www.github.com" else { return nil }

        let parts = safe.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }

        let owner = parts[0]
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        guard isGitHubName(owner), isGitHubName(repo) else { return nil }
        guard !githubReservedOwners.contains(owner.lowercased()) else { return nil }
        return "\(owner.lowercased())/\(repo.lowercased())"
    }

    public static func githubLeadID(ownerRepo: String) -> String {
        "github:\(ownerRepo.lowercased())"
    }

    static func isYouTubeChannelFeed(_ url: URL) -> Bool {
        guard let safe = WebURL.httpURL(from: url),
              let host = safe.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        else {
            return false
        }
        var normalized = host
        while normalized.hasSuffix(".") { normalized.removeLast() }
        let youtubeHosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com",
            "youtube-nocookie.com", "www.youtube-nocookie.com",
        ]
        return youtubeHosts.contains(normalized) && safe.path.lowercased().contains("/feeds/videos.xml")
    }

    public static func rssLeadID(feedURL: URL) -> String? {
        guard let key = CanonicalURL.key(for: feedURL) ?? WebURL.httpURL(from: feedURL)?.absoluteString else {
            return nil
        }
        return "rss:\(key)"
    }

    public static func youtubeLeadID(channel: String) -> String? {
        guard let normalized = normalizedYouTubeChannel(channel) else { return nil }
        return "youtube:\(normalized)"
    }

    /// Canonical X handle: trim, strip a leading `@`, require `[A-Za-z0-9_]{1,15}`, lowercase.
    public static func normalizedXHandle(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") {
            value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard (1...15).contains(value.count) else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value.lowercased()
    }

    public static func xAuthorLeadID(handle: String) -> String? {
        guard let normalized = normalizedXHandle(handle) else { return nil }
        return "x:\(normalized)"
    }

    public static func discoverFeedURL(in html: String, pageURL: URL) -> URL? {
        let links = linkTags(in: html)
        for attributes in links {
            let rel = attributes["rel"]?.lowercased() ?? ""
            let type = attributes["type"]?.lowercased() ?? ""
            guard rel.split(whereSeparator: \.isWhitespace).contains("alternate") else { continue }
            let isFeed = type.hasPrefix("application/rss+xml") || type.hasPrefix("application/atom+xml")
            guard isFeed, let href = attributes["href"], !href.isEmpty else { continue }
            if let resolved = resolve(href: href, against: pageURL) {
                return resolved
            }
        }
        return nil
    }

    public static func youtubeChannel(from url: URL) -> String? {
        guard let safe = WebURL.httpURL(from: url) else { return nil }
        guard let host = safe.host.flatMap(WebURL.normalizedHost) else { return nil }
        let youtubeHosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com",
            "youtube-nocookie.com", "www.youtube-nocookie.com",
        ]
        guard youtubeHosts.contains(host) else { return nil }

        let parts = safe.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let first = parts.first else { return nil }
        if first == "channel", parts.count >= 2 {
            return YouTubeSourceFetcher.validatedChannelID(parts[1])
        }
        if first.hasPrefix("@") {
            return normalizedYouTubeChannel(first)
        }
        if first == "c" || first == "user", parts.count >= 2 {
            return nil
        }
        return nil
    }

    public static func youtubeChannel(fromHTML html: String) -> String? {
        let identity = youtubeIdentity(fromHTML: html)
        return identity.channelID ?? identity.handle
    }

    /// Owner-specific YouTube identity. Avoids related-video `channelId` blobs.
    public static func youtubeIdentity(fromHTML html: String) -> (channelID: String?, handle: String?) {
        let channelPatterns = [
            #"<meta[^>]*itemprop=["']channelId["'][^>]*content=["'](UC[A-Za-z0-9_-]{22})["']"#,
            #"<meta[^>]*content=["'](UC[A-Za-z0-9_-]{22})["'][^>]*itemprop=["']channelId["']"#,
            #"<link[^>]*rel=["']canonical["'][^>]*href=["'][^"']*youtube\.com/channel/(UC[A-Za-z0-9_-]{22})"#,
            #"<link[^>]*href=["'][^"']*youtube\.com/channel/(UC[A-Za-z0-9_-]{22})["'][^>]*rel=["']canonical["']"#,
            #""externalId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
            #""videoDetails"\s*:\s*\{[^}]{0,800}?"channelId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
            #""ownerChannelName"\s*:\s*"[^"]+"\s*,\s*"channelId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
        ]
        var channelID: String?
        for pattern in channelPatterns {
            if let value = firstCapture(pattern, in: html).flatMap(YouTubeSourceFetcher.validatedChannelID) {
                channelID = value
                break
            }
        }

        let handlePatterns = [
            #""ownerProfileUrl"\s*:\s*"https?://www\.youtube\.com/@([A-Za-z0-9._-]{1,30})""#,
            #""canonicalBaseUrl"\s*:\s*"/@([A-Za-z0-9._-]{1,30})""#,
            #"<link[^>]*rel=["']canonical["'][^>]*href=["'][^"']*youtube\.com/@([A-Za-z0-9._-]{1,30})"#,
        ]
        var handle: String?
        for pattern in handlePatterns {
            if let value = firstCapture(pattern, in: html).flatMap({ normalizedYouTubeChannel("@\($0)") }) {
                handle = value
                break
            }
        }
        return (channelID, handle)
    }

    private static func firstCapture(_ pattern: String, in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range), match.numberOfRanges >= 2,
              let capture = Range(match.range(at: 1), in: html)
        else { return nil }
        return String(html[capture])
    }

    public static func normalizedYouTubeChannel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let channelCandidate = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        if let channelID = YouTubeSourceFetcher.validatedChannelID(channelCandidate) {
            return channelID
        }
        let handle = trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
        guard let sanitized = YouTubeSourceFetcher.sanitizedHandle(handle) else { return nil }
        return "@\(sanitized.lowercased())"
    }

    public static func candidateURLs(from post: Post) -> [URL] {
        var urls: [URL] = [post.url]
        urls.append(contentsOf: post.mediaURLs)
        if let thumbnail = post.thumbnailURL {
            urls.append(thumbnail)
        }
        let text = [post.title, post.summary, post.body]
            .compactMap { $0 }
            .joined(separator: " ")
        urls.append(contentsOf: urlsInText(text))
        var seen = Set<String>()
        return urls.compactMap { url in
            guard let safe = WebURL.httpURL(from: url) else { return nil }
            let key = safe.absoluteString
            guard seen.insert(key).inserted else { return nil }
            return safe
        }
    }

    static func urlsInText(_ text: String) -> [URL] {
        guard let regex = try? NSRegularExpression(
            pattern: #"https?://[^\s<>"']+"#,
            options: [.caseInsensitive]
        ) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            var raw = String(text[matchRange])
            while let last = raw.last, ".,);]>\"'".contains(last) {
                raw.removeLast()
            }
            return WebURL.httpURL(from: raw)
        }
    }

    private static func xAuthorLeads(
        from post: Post,
        now: Date,
        weight: Double
    ) -> [ExpansionLead] {
        guard post.platform == .x else { return [] }
        var leads: [ExpansionLead] = []
        if let author = xAuthorLead(
            handle: post.authorHandle,
            post: post,
            now: now,
            weight: weight,
            provenanceLabel: "From an X author you engaged with"
        ) {
            leads.append(author)
        }
        if let parentHandle = post.replyTo?.authorHandle,
           let parent = xAuthorLead(
            handle: parentHandle,
            post: post,
            now: now,
            weight: weight,
            provenanceLabel: "From an X author in a thread you engaged with"
           ) {
            leads.append(parent)
        }
        return leads
    }

    private static func xAuthorLead(
        handle: String,
        post: Post,
        now: Date,
        weight: Double,
        provenanceLabel: String
    ) -> ExpansionLead? {
        guard let id = xAuthorLeadID(handle: handle),
              let value = normalizedXHandle(handle)
        else { return nil }
        return ExpansionLead(
            id: id,
            kind: .xAuthor,
            value: value,
            provenancePostID: post.id,
            provenanceLabel: provenanceLabel,
            weight: weight,
            lastEngagedAt: now
        )
    }

    private static func githubLead(
        from url: URL,
        post: Post,
        now: Date,
        weight: Double
    ) -> ExpansionLead? {
        guard let repo = githubRepo(from: url) else { return nil }
        return ExpansionLead(
            id: githubLeadID(ownerRepo: repo),
            kind: .githubRepo,
            value: repo,
            provenancePostID: post.id,
            provenanceLabel: "From a GitHub link you opened",
            weight: weight,
            lastEngagedAt: now
        )
    }

    private static func rssLead(
        feedURL: URL,
        post: Post,
        now: Date,
        weight: Double
    ) -> ExpansionLead? {
        guard let id = rssLeadID(feedURL: feedURL),
              let canonical = CanonicalURL.key(for: feedURL) ?? WebURL.httpURL(from: feedURL)?.absoluteString
        else { return nil }
        return ExpansionLead(
            id: id,
            kind: .rssFeed,
            value: canonical,
            provenancePostID: post.id,
            provenanceLabel: "From an RSS feed you opened",
            weight: weight,
            lastEngagedAt: now
        )
    }

    private static func youtubeLead(
        from url: URL,
        post: Post,
        now: Date,
        weight: Double
    ) -> ExpansionLead? {
        guard let channel = youtubeChannel(from: url) else { return nil }
        return youtubeLead(channel: channel, post: post, now: now, weight: weight)
    }

    private static func youtubeLead(
        channel: String,
        post: Post,
        now: Date,
        weight: Double
    ) -> ExpansionLead? {
        guard let id = youtubeLeadID(channel: channel),
              let value = normalizedYouTubeChannel(channel)
        else { return nil }
        return ExpansionLead(
            id: id,
            kind: .youtubeChannel,
            value: value,
            provenancePostID: post.id,
            provenanceLabel: "From a YouTube channel you watched",
            weight: weight,
            lastEngagedAt: now
        )
    }

    private static func isGitHubName(_ raw: String) -> Bool {
        guard (1...100).contains(raw.count) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return raw.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func resolve(href: String, against pageURL: URL) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = WebURL.httpURL(from: trimmed) {
            return absolute
        }
        guard let resolved = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL else {
            return nil
        }
        return WebURL.httpURL(from: resolved)
    }

    private static func linkTags(in html: String) -> [[String: String]] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<link\b[^>]*>"#,
            options: [.caseInsensitive]
        ) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: html) else { return nil }
            return parseAttributes(String(html[matchRange]))
        }
    }

    static func parseAttributes(_ tag: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
            options: []
        ) else { return [:] }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        var attributes: [String: String] = [:]
        for match in regex.matches(in: tag, range: range) {
            guard match.numberOfRanges >= 2,
                  let nameRange = Range(match.range(at: 1), in: tag)
            else { continue }
            let name = String(tag[nameRange]).lowercased()
            let value: String
            if match.range(at: 2).location != NSNotFound, let valueRange = Range(match.range(at: 2), in: tag) {
                value = String(tag[valueRange])
            } else if match.range(at: 3).location != NSNotFound, let valueRange = Range(match.range(at: 3), in: tag) {
                value = String(tag[valueRange])
            } else if match.range(at: 4).location != NSNotFound, let valueRange = Range(match.range(at: 4), in: tag) {
                value = String(tag[valueRange])
            } else {
                continue
            }
            attributes[name] = HTMLText.decodeEntities(value)
        }
        return attributes
    }
}
