import Foundation

/// Parent-post context shown on an X reply card.
public struct ReplyContext: Codable, Equatable, Hashable, Sendable {
    public var authorName: String
    public var authorHandle: String
    public var text: String
    public var url: String?

    public init(
        authorName: String,
        authorHandle: String,
        text: String,
        url: String? = nil
    ) {
        self.authorName = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authorHandle = Post.formattedHandle(authorHandle)
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.url = Self.normalizedURL(url)
    }

    public var formattedAuthorHandle: String {
        Post.formattedHandle(authorHandle)
    }

    /// `"Replying to @handle"`, or `"Replying to <authorName>"` when the handle is empty.
    public var replyLabel: String {
        let handle = formattedAuthorHandle
        if !handle.isEmpty {
            return "Replying to \(handle)"
        }
        if !authorName.isEmpty {
            return "Replying to \(authorName)"
        }
        return "Replying to a post"
    }

    /// Parent display name when it is distinct from the handle already shown in `replyLabel`.
    public var distinctAuthorName: String? {
        guard !authorName.isEmpty else { return nil }
        let handle = formattedAuthorHandle
        if handle.isEmpty {
            return nil
        }
        let bareHandle = String(handle.drop(while: { $0 == "@" }))
        if authorName.caseInsensitiveCompare(handle) == .orderedSame {
            return nil
        }
        if authorName.caseInsensitiveCompare(bareHandle) == .orderedSame {
            return nil
        }
        return authorName
    }

    enum CodingKeys: String, CodingKey {
        case authorName = "author_name"
        case authorHandle = "author_handle"
        case text
        case url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            authorName: try container.decodeIfPresent(String.self, forKey: .authorName) ?? "",
            authorHandle: try container.decodeIfPresent(String.self, forKey: .authorHandle) ?? "",
            text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
            url: try container.decodeIfPresent(String.self, forKey: .url)
        )
    }

    private static func normalizedURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public struct Post: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var platform: Platform
    public var url: URL
    public var authorName: String
    public var authorHandle: String
    /// Resolved YouTube `UC…` channel ID used for source matching. Not shown in the feed UI.
    public var youtubeChannelID: String?
    public var title: String?
    public var summary: String
    public var body: String?
    public var thumbnailURL: URL?
    public var authorAvatarURL: URL?
    public var mediaURLs: [URL]
    public var tags: [String]
    public var publishedAt: Date
    public var curatedAt: Date
    /// On-device expansion-lead ID for discovered cards. Never sent off-device as engagement data.
    public var leadID: String?
    /// Human-readable discovery reason shown on the provenance pill.
    public var provenanceLabel: String?
    /// Original parent post when this card is an X reply.
    public var replyTo: ReplyContext?

    public init(
        id: String,
        platform: Platform,
        url: URL,
        authorName: String,
        authorHandle: String,
        youtubeChannelID: String? = nil,
        title: String? = nil,
        summary: String,
        body: String? = nil,
        thumbnailURL: URL? = nil,
        authorAvatarURL: URL? = nil,
        mediaURLs: [URL] = [],
        tags: [String] = [],
        publishedAt: Date,
        curatedAt: Date,
        leadID: String? = nil,
        provenanceLabel: String? = nil,
        replyTo: ReplyContext? = nil
    ) {
        self.id = id
        self.platform = platform
        self.url = url
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.youtubeChannelID = youtubeChannelID.flatMap(YouTubeSourceFetcher.validatedChannelID)
        self.title = title
        self.summary = summary
        self.body = Self.normalizedBody(body)
        self.thumbnailURL = thumbnailURL.flatMap(WebURL.httpURL(from:))
        self.authorAvatarURL = authorAvatarURL.flatMap(WebURL.httpURL(from:))
        self.mediaURLs = mediaURLs.compactMap(WebURL.httpURL(from:))
        self.tags = tags
        self.publishedAt = publishedAt
        self.curatedAt = curatedAt
        self.leadID = Self.normalizedOptional(leadID)
        self.provenanceLabel = Self.normalizedOptional(provenanceLabel)
        self.replyTo = Self.normalizedReplyTo(replyTo)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case platform
        case url
        case authorName = "author_name"
        case authorHandle = "author_handle"
        case youtubeChannelID = "youtube_channel_id"
        case title
        case summary
        case body
        case thumbnailURL = "thumbnail_url"
        case authorAvatarURL = "author_avatar_url"
        case mediaURLs = "media_urls"
        case tags
        case publishedAt = "published_at"
        case curatedAt = "curated_at"
        case leadID = "lead_id"
        case provenanceLabel = "provenance_label"
        case replyTo = "reply_to"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        platform = try container.decode(Platform.self, forKey: .platform)
        url = try container.decode(URL.self, forKey: .url)
        authorName = try container.decode(String.self, forKey: .authorName)
        authorHandle = try container.decode(String.self, forKey: .authorHandle)
        youtubeChannelID = try container.decodeIfPresent(String.self, forKey: .youtubeChannelID)
            .flatMap(YouTubeSourceFetcher.validatedChannelID)
        title = try container.decodeIfPresent(String.self, forKey: .title).flatMap { $0.isEmpty ? nil : $0 }
        summary = try container.decode(String.self, forKey: .summary)
        body = Self.normalizedBody(try container.decodeIfPresent(String.self, forKey: .body))
        if let rawThumb = try container.decodeIfPresent(String.self, forKey: .thumbnailURL) {
            thumbnailURL = WebURL.httpURL(from: rawThumb)
        } else {
            thumbnailURL = nil
        }
        if let rawAvatar = try container.decodeIfPresent(String.self, forKey: .authorAvatarURL) {
            authorAvatarURL = WebURL.httpURL(from: rawAvatar)
        } else {
            authorAvatarURL = nil
        }
        let rawMedia = try container.decodeIfPresent([String].self, forKey: .mediaURLs) ?? []
        mediaURLs = rawMedia.compactMap(WebURL.httpURL(from:))
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        publishedAt = try container.decode(Date.self, forKey: .publishedAt)
        curatedAt = try container.decode(Date.self, forKey: .curatedAt)
        leadID = Self.normalizedOptional(try container.decodeIfPresent(String.self, forKey: .leadID))
        provenanceLabel = Self.normalizedOptional(try container.decodeIfPresent(String.self, forKey: .provenanceLabel))
        replyTo = Self.normalizedReplyTo(try container.decodeIfPresent(ReplyContext.self, forKey: .replyTo))
    }

    public var isLeadDiscovered: Bool {
        !(leadID ?? "").isEmpty && !(provenanceLabel ?? "").isEmpty
    }

    public var displayTitle: String {
        if let title, !title.isEmpty {
            return title
        }
        return summary
    }

    public var sourceLine: String {
        let handle = formattedAuthorHandle
        if authorName.isEmpty {
            return handle
        }
        if handle.isEmpty {
            return authorName
        }
        return "\(authorName) · \(handle)"
    }

    public var formattedAuthorHandle: String {
        Self.formattedHandle(authorHandle)
    }

    public var authorInitials: String {
        Self.authorInitials(name: authorName, handle: authorHandle, platform: platform)
    }

    public var headlineText: String? {
        guard let title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let displayed = primaryBodyText
        if !displayed.isEmpty, Self.titleDuplicatesDisplayedText(trimmed, displayed: displayed) {
            return nil
        }
        return trimmed
    }

    public var primaryBodyText: String {
        if let body, !body.isEmpty {
            return body
        }
        return summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Body copy rendered under the optional headline on `PostRow` and `JackNewsCard`.
    public var displayedCardBodyText: String {
        primaryBodyText
    }

    public var distinctSummaryCaption: String? {
        guard let body, !body.isEmpty else { return nil }
        let caption = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !caption.isEmpty else { return nil }
        if Self.displayTextsMatch(caption, body) {
            return nil
        }
        if Self.titleDuplicatesDisplayedText(caption, displayed: body) {
            return nil
        }
        return caption
    }

    public var previewMediaURLs: [URL] {
        let safeMedia = mediaURLs.compactMap(WebURL.httpURL(from:))
        if !safeMedia.isEmpty {
            return Array(safeMedia.prefix(4))
        }
        if let thumbnailURL, let safeThumbnail = WebURL.httpURL(from: thumbnailURL) {
            return [safeThumbnail]
        }
        return []
    }

    public var sourceDomain: String? {
        guard var host = url.host.flatMap(WebURL.normalizedHost) else {
            return nil
        }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host
    }

    public static func formattedHandle(_ handle: String) -> String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let channelCandidate = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        if YouTubeSourceFetcher.validatedChannelID(channelCandidate) != nil {
            return ""
        }
        return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
    }

    public static func authorInitials(name: String, handle: String, platform: Platform) -> String {
        if let monogram = monogram(from: name) {
            return monogram
        }
        let strippedHandle = formattedHandle(handle).drop(while: { $0 == "@" })
        if let monogram = monogram(from: String(strippedHandle)) {
            return monogram
        }
        return String(platform.badgeLabel.prefix(2)).uppercased()
    }

    public static func displayTextsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.split(whereSeparator: \.isWhitespace)
        let right = rhs.split(whereSeparator: \.isWhitespace)
        guard left.count == right.count else { return false }
        return zip(left, right).allSatisfy { leftToken, rightToken in
            leftToken.caseInsensitiveCompare(rightToken) == .orderedSame
        }
    }

    /// True when `title` repeats the displayed body/summary after whitespace
    /// normalization. Exact matches always count. Prefix matches count only for
    /// truncated titles (`…` / `...`) or `XSourceFetcher`'s 280-character excerpt,
    /// so a short distinct headline such as "Swift" stays visible.
    public static func titleDuplicatesDisplayedText(_ title: String, displayed: String) -> Bool {
        let normalizedTitle = normalizedDisplayText(title)
        let normalizedDisplayed = normalizedDisplayText(displayed)
        guard !normalizedTitle.isEmpty, !normalizedDisplayed.isEmpty else { return false }
        if normalizedTitle == normalizedDisplayed {
            return true
        }

        let strippedTitle = strippingTrailingEllipsis(normalizedTitle)
        guard !strippedTitle.isEmpty else { return false }
        if strippedTitle == normalizedDisplayed {
            return true
        }
        guard normalizedDisplayed.hasPrefix(strippedTitle) else { return false }

        let wasTruncated = strippedTitle != normalizedTitle
        if wasTruncated {
            return true
        }
        // `HTMLText.plainExcerpt` clips at 280 characters and may trim a trailing space.
        return strippedTitle.count >= SourceFetchLimits.excerptLength - 1
    }

    static func normalizedDisplayText(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func strippingTrailingEllipsis(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("…") {
            value = String(value.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if value.hasSuffix("...") {
            value = String(value.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func normalizedBody(_ raw: String?) -> String? {
        normalizedOptional(raw)
    }

    private static func normalizedOptional(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedReplyTo(_ raw: ReplyContext?) -> ReplyContext? {
        guard let raw else { return nil }
        guard !raw.text.isEmpty else { return nil }
        return raw
    }

    private static func monogram(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let firstPart = parts.first else { return nil }
        if parts.count >= 2, let first = firstLetter(in: firstPart), let last = firstLetter(in: parts[parts.count - 1]) {
            return String([first, last]).uppercased()
        }
        let letters = firstPart.filter { $0.isLetter || $0.isNumber }
        if letters.count >= 2 {
            return String(letters.prefix(2)).uppercased()
        }
        if let first = letters.first {
            return String(first).uppercased()
        }
        return nil
    }

    private static func firstLetter(in raw: String) -> Character? {
        raw.first { $0.isLetter || $0.isNumber }
    }
}
