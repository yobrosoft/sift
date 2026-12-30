import Foundation

public struct CandidatePost: Sendable, Equatable, Hashable {
    public var platform: Platform
    public var title: String
    public var url: URL
    public var author: String?
    public var authorHandle: String = ""
    public var body: String?
    public var thumbnailURL: URL?
    public var mediaURLs: [String] = []
    public var publishedAt: Date?
    public var sourceID: UUID?
    public var replyTo: ReplyContext?

    public init(
        platform: Platform,
        title: String,
        url: URL,
        author: String? = nil,
        authorHandle: String = "",
        body: String? = nil,
        thumbnailURL: URL? = nil,
        mediaURLs: [String] = [],
        publishedAt: Date? = nil,
        sourceID: UUID? = nil,
        replyTo: ReplyContext? = nil
    ) {
        self.platform = platform
        self.title = title
        self.url = url
        self.author = author
        self.authorHandle = authorHandle
        self.body = body
        self.thumbnailURL = thumbnailURL
        self.mediaURLs = mediaURLs
        self.publishedAt = publishedAt
        self.sourceID = sourceID
        self.replyTo = replyTo
    }
}
