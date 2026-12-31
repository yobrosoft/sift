import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct YouTubeSourceFetcher: SourceFetching, @unchecked Sendable {
    private let session: URLSession
    private let handleChannelIDStore: any YouTubeHandleChannelIDStoring

    public init(
        session: URLSession = SourceHTTPSession.make(),
        handleChannelIDStore: any YouTubeHandleChannelIDStoring = UserDefaultsYouTubeHandleChannelIDStore()
    ) {
        self.session = session
        self.handleChannelIDStore = handleChannelIDStore
    }

    public func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        try await fetchPayload(for: source, limit: limit).candidates
    }

    public func fetchPayload(for source: FeedSource, limit: Int) async throws -> SourceCandidateFetch {
        guard source.kind == .youtube else {
            throw SourceFetchError.unsupportedSource(source.kind)
        }

        let clamped = SourceFetchLimits.clampedLimit(limit)
        let resolved = try await resolveChannelIDTrackingCache(from: source.identifier)
        do {
            return try await fetchFeed(
                channelID: resolved.channelID,
                source: source,
                limit: clamped
            )
        } catch let error as SourceFetchError {
            guard resolved.usedCache, case .httpStatus(404) = error else {
                throw error
            }
            handleChannelIDStore.invalidate(handle: source.identifier)
            let refreshed = try await resolveChannelID(from: source.identifier, bypassCache: true)
            return try await fetchFeed(channelID: refreshed, source: source, limit: clamped)
        }
    }

    func resolveChannelID(from identifier: String) async throws -> String {
        try await resolveChannelID(from: identifier, bypassCache: false)
    }

    func resolveChannelID(from identifier: String, bypassCache: Bool) async throws -> String {
        try await resolveChannelIDTrackingCache(from: identifier, bypassCache: bypassCache).channelID
    }

    private func resolveChannelIDTrackingCache(
        from identifier: String,
        bypassCache: Bool = false
    ) async throws -> (channelID: String, usedCache: Bool) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if let channelID = Self.validatedChannelID(trimmed) {
            return (channelID, false)
        }
        guard trimmed.hasPrefix("@") else {
            throw SourceFetchError.unsupportedIdentifier
        }
        guard let handle = Self.sanitizedHandle(trimmed) else {
            throw SourceFetchError.invalidIdentifier
        }
        if !bypassCache, let cached = handleChannelIDStore.channelID(forHandle: trimmed) {
            return (cached, true)
        }
        let pageURL = try Self.handlePageURL(handle: handle)
        let data = try await SourceHTTPClient.get(
            session: session,
            url: pageURL,
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8",
            maxBytes: SourceFetchLimits.maxYouTubeHTMLBytes
        )
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw SourceFetchError.decoding
        }
        guard let channelID = Self.extractChannelID(from: html) else {
            throw SourceFetchError.channelIDNotFound
        }
        handleChannelIDStore.store(channelID: channelID, forHandle: trimmed)
        return (channelID, false)
    }

    private func fetchFeed(
        channelID: String,
        source: FeedSource,
        limit: Int
    ) async throws -> SourceCandidateFetch {
        let feedURL = try Self.feedURL(channelID: channelID)
        let existing = source.httpValidators
        let fetch = try await SourceHTTPClient.getConditional(
            session: session,
            url: feedURL,
            accept: "application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.8",
            maxBytes: SourceFetchLimits.maxXMLBytes,
            validators: existing
        )
        if fetch.notModified {
            return SourceCandidateFetch(
                candidates: [],
                validators: existing.mergingNotModified(fetch.validators),
                notModified: true
            )
        }
        let candidates = try Self.parseFeed(
            fetch.data,
            sourceID: source.id,
            channelID: channelID,
            limit: limit
        )
        return SourceCandidateFetch(
            candidates: candidates,
            validators: SourceHTTPValidators.replacingAfterSuccess(fetch.validators),
            notModified: false
        )
    }

    static func validatedChannelID(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count == 24, value.hasPrefix("UC") else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    static func sanitizedHandle(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("@") else { return nil }
        let value = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...30).contains(value.count) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    static func handlePageURL(handle: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/@\(handle)"
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw SourceFetchError.invalidURL
        }
        return url
    }

    static func feedURL(channelID: String) throws -> URL {
        guard validatedChannelID(channelID) != nil else {
            throw SourceFetchError.invalidIdentifier
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/feeds/videos.xml"
        components.queryItems = [URLQueryItem(name: "channel_id", value: channelID)]
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw SourceFetchError.invalidURL
        }
        return url
    }

    static func extractChannelID(from html: String) -> String? {
        let patterns = [
            #"<link[^>]*rel=["']canonical["'][^>]*href=["'][^"']*youtube\.com/channel/(UC[A-Za-z0-9_-]{22})"#,
            #"<link[^>]*href=["'][^"']*youtube\.com/channel/(UC[A-Za-z0-9_-]{22})["'][^>]*rel=["']canonical["']"#,
            #"youtube\.com/channel/(UC[A-Za-z0-9_-]{22})"#,
            #""externalId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
            #"channel_id=(UC[A-Za-z0-9_-]{22})"#,
            #""channelId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            guard let match = regex.firstMatch(in: html, range: range), match.numberOfRanges >= 2,
                  let idRange = Range(match.range(at: 1), in: html)
            else {
                continue
            }
            if let channelID = validatedChannelID(String(html[idRange])) {
                return channelID
            }
        }
        return nil
    }

    static func parseFeed(_ data: Data, sourceID: UUID, channelID: String, limit: Int) throws -> [CandidatePost] {
        let parserDelegate = YouTubeAtomParser(limit: limit, sourceID: sourceID, channelID: channelID)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = parserDelegate
        let parsed = parser.parse()
        if parserDelegate.parseFailed || (!parsed && parserDelegate.candidates.isEmpty) {
            throw SourceFetchError.decoding
        }
        return parserDelegate.candidates
    }
}

private final class YouTubeAtomParser: NSObject, XMLParserDelegate {
    private let limit: Int
    private let sourceID: UUID
    private let channelID: String
    private(set) var candidates: [CandidatePost] = []
    private(set) var parseFailed = false

    private var inEntry = false
    private var inAuthor = false
    private var currentElement = ""
    private var textBuffer = ""

    private var title = ""
    private var linkHref: String?
    private var authorName: String?
    private var publishedRaw: String?
    private var thumbnailRaw: String?
    private var descriptionRaw: String?

    init(limit: Int, sourceID: UUID, channelID: String) {
        self.limit = limit
        self.sourceID = sourceID
        self.channelID = channelID
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName, qualifiedName: qName)
        currentElement = name
        textBuffer = ""

        if name == "entry" {
            inEntry = true
            resetEntry()
            return
        }
        guard inEntry else { return }

        if name == "author" {
            inAuthor = true
        }
        if name == "link", linkHref == nil {
            let rel = attributeDict["rel"]?.lowercased()
            if rel == nil || rel == "alternate" {
                linkHref = attributeDict["href"]
            }
        }
        if name == "thumbnail", thumbnailRaw == nil {
            thumbnailRaw = attributeDict["url"]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inEntry else { return }
        textBuffer.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName, qualifiedName: qName)
        defer {
            currentElement = ""
            textBuffer = ""
        }
        guard inEntry else { return }

        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title":
            if title.isEmpty {
                title = text
            }
        case "name":
            if inAuthor, authorName == nil, !text.isEmpty {
                authorName = text
            }
        case "published":
            if publishedRaw == nil, !text.isEmpty {
                publishedRaw = text
            }
        case "description":
            if descriptionRaw == nil, !text.isEmpty {
                descriptionRaw = text
            }
        case "author":
            inAuthor = false
        case "entry":
            finishEntry()
            inEntry = false
            if candidates.count >= limit {
                parser.abortParsing()
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if (parseError as NSError).code == XMLParser.ErrorCode.delegateAbortedParseError.rawValue {
            return
        }
        parseFailed = candidates.isEmpty
    }

    private func finishEntry() {
        guard candidates.count < limit else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        guard let href = linkHref, let url = WebURL.httpURL(from: href) else { return }

        let thumbnailURL = thumbnailRaw.flatMap(WebURL.httpURL(from:))
        let publishedAt = publishedRaw.flatMap(RFC3339.parse)
        let author = authorName?.trimmingCharacters(in: .whitespacesAndNewlines)

        candidates.append(
            CandidatePost(
                platform: .youtube,
                title: trimmedTitle,
                url: url,
                author: (author?.isEmpty == false) ? author : nil,
                youtubeChannelID: channelID,
                body: HTMLText.plainExcerpt(from: descriptionRaw, limit: SourceFetchLimits.excerptLength),
                thumbnailURL: thumbnailURL,
                publishedAt: publishedAt,
                sourceID: sourceID
            )
        )
    }

    private func resetEntry() {
        title = ""
        linkHref = nil
        authorName = nil
        publishedRaw = nil
        thumbnailRaw = nil
        descriptionRaw = nil
        inAuthor = false
        textBuffer = ""
    }

    private func localName(_ elementName: String, qualifiedName: String?) -> String {
        if let qualifiedName, let colon = qualifiedName.firstIndex(of: ":") {
            return String(qualifiedName[qualifiedName.index(after: colon)...])
        }
        if let colon = elementName.firstIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }
}
