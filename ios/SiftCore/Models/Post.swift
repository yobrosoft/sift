import Foundation

public struct Post: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var platform: Platform
    public var url: URL
    public var authorName: String
    public var authorHandle: String
    public var title: String?
    public var summary: String
    public var thumbnailURL: URL?
    public var tags: [String]
    public var publishedAt: Date
    public var curatedAt: Date

    public init(
        id: String,
        platform: Platform,
        url: URL,
        authorName: String,
        authorHandle: String,
        title: String? = nil,
        summary: String,
        thumbnailURL: URL? = nil,
        tags: [String] = [],
        publishedAt: Date,
        curatedAt: Date
    ) {
        self.id = id
        self.platform = platform
        self.url = url
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.title = title
        self.summary = summary
        self.thumbnailURL = thumbnailURL
        self.tags = tags
        self.publishedAt = publishedAt
        self.curatedAt = curatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case platform
        case url
        case authorName = "author_name"
        case authorHandle = "author_handle"
        case title
        case summary
        case thumbnailURL = "thumbnail_url"
        case tags
        case publishedAt = "published_at"
        case curatedAt = "curated_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        platform = try container.decode(Platform.self, forKey: .platform)
        url = try container.decode(URL.self, forKey: .url)
        authorName = try container.decode(String.self, forKey: .authorName)
        authorHandle = try container.decode(String.self, forKey: .authorHandle)
        title = try container.decodeIfPresent(String.self, forKey: .title).flatMap { $0.isEmpty ? nil : $0 }
        summary = try container.decode(String.self, forKey: .summary)
        if let rawThumb = try container.decodeIfPresent(String.self, forKey: .thumbnailURL), !rawThumb.isEmpty {
            thumbnailURL = URL(string: rawThumb)
        } else {
            thumbnailURL = nil
        }
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        publishedAt = try container.decode(Date.self, forKey: .publishedAt)
        curatedAt = try container.decode(Date.self, forKey: .curatedAt)
    }

    public var displayTitle: String {
        if let title, !title.isEmpty {
            return title
        }
        return summary
    }

    public var sourceLine: String {
        let handle = authorHandle.hasPrefix("@") ? authorHandle : "@\(authorHandle)"
        if authorName.isEmpty {
            return handle
        }
        return "\(authorName) · \(handle)"
    }
}
