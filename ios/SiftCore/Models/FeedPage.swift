import Foundation

public struct FeedPage: Codable, Equatable, Sendable {
    public var posts: [Post]
    public var nextCursor: String?

    public init(posts: [Post], nextCursor: String?) {
        self.posts = posts
        self.nextCursor = nextCursor
    }

    enum CodingKeys: String, CodingKey {
        case posts
        case nextCursor = "next_cursor"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        posts = try container.decodeIfPresent([Post].self, forKey: .posts) ?? []
        if let cursor = try container.decodeIfPresent(String.self, forKey: .nextCursor), !cursor.isEmpty {
            nextCursor = cursor
        } else {
            nextCursor = nil
        }
    }
}
