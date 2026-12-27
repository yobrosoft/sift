import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// RSS 2.0 and Atom parser used for auto-discovered expansion-lead feeds.
public enum RSSFeedParser: Sendable {
    public static func parse(
        _ data: Data,
        sourceID: UUID?,
        limit: Int,
        feedURL: URL? = nil
    ) throws -> [CandidatePost] {
        let clamped = SourceFetchLimits.clampedLimit(limit)
        let delegate = RSSAtomParser(limit: clamped, sourceID: sourceID, feedURL: feedURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        let parsed = parser.parse()
        if delegate.parseFailed || (!parsed && delegate.candidates.isEmpty) {
            throw SourceFetchError.decoding
        }
        return delegate.candidates
    }
}

private final class RSSAtomParser: NSObject, XMLParserDelegate {
    private let limit: Int
    private let sourceID: UUID?
    private let feedURL: URL?
    private(set) var candidates: [CandidatePost] = []
    private(set) var parseFailed = false

    private var inItem = false
    private var currentElement = ""
    private var textBuffer = ""
    private var title = ""
    private var linkHref: String?
    private var author: String?
    private var publishedRaw: String?
    private var descriptionRaw: String?

    init(limit: Int, sourceID: UUID?, feedURL: URL?) {
        self.limit = limit
        self.sourceID = sourceID
        self.feedURL = feedURL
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

        if name == "item" || name == "entry" {
            inItem = true
            resetItem()
            return
        }
        guard inItem else { return }

        if name == "link" {
            let rel = attributeDict["rel"]?.lowercased()
            if rel == nil || rel == "alternate" {
                if let href = attributeDict["href"], linkHref == nil {
                    linkHref = href
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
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
        guard inItem else { return }

        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title":
            if title.isEmpty { title = text }
        case "link":
            if linkHref == nil, !text.isEmpty { linkHref = text }
        case "author", "creator", "name":
            if author == nil, !text.isEmpty { author = text }
        case "pubDate", "published", "updated", "date":
            if publishedRaw == nil, !text.isEmpty { publishedRaw = text }
        case "description", "summary", "content", "encoded":
            if descriptionRaw == nil, !text.isEmpty { descriptionRaw = text }
        case "item", "entry":
            finishItem()
            inItem = false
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

    private func finishItem() {
        guard candidates.count < limit else { return }
        let trimmedTitle = HTMLText.excerpt(from: title, limit: DecisionEngineLimits.maxTitleLength)
            ?? title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        guard let href = linkHref, let url = resolvedItemURL(href) else { return }

        candidates.append(
            CandidatePost(
                platform: .rss,
                title: trimmedTitle,
                url: url,
                author: author,
                body: HTMLText.excerpt(from: descriptionRaw, limit: SourceFetchLimits.excerptLength),
                publishedAt: publishedRaw.flatMap(parseDate),
                sourceID: sourceID
            )
        )
    }

    private func resolvedItemURL(_ href: String) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if let absolute = WebURL.httpURL(from: trimmed) {
            return absolute
        }
        guard let feedURL,
              let resolved = URL(string: trimmed, relativeTo: feedURL)?.absoluteURL
        else { return nil }
        return WebURL.httpURL(from: resolved)
    }

    private func resetItem() {
        title = ""
        linkHref = nil
        author = nil
        publishedRaw = nil
        descriptionRaw = nil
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

    private func parseDate(_ raw: String) -> Date? {
        if let date = RFC3339.parse(raw) {
            return date
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }
}
