import Foundation

public enum FeedFilter: Equatable, Hashable, Sendable {
    case all
    case platform(Platform)

    public var title: String {
        switch self {
        case .all:
            return "All"
        case .platform(let platform):
            return platform.displayName
        }
    }

    public var symbolName: String {
        switch self {
        case .all:
            return "square.stack.3d.up.fill"
        case .platform(let platform):
            return platform.symbolName
        }
    }
}

public enum FeedFiltering {
    /// Always-visible source chips besides All and Jack.
    public static let standardSourcePlatforms: [Platform] = [.x, .hackernews, .youtube]

    public static func filters(for posts: [Post]) -> [FeedFilter] {
        var seen: Set<Platform> = [.jack]
        var platforms: [Platform] = [.jack]
        for platform in standardSourcePlatforms {
            if seen.insert(platform).inserted {
                platforms.append(platform)
            }
        }
        let present = Set(posts.map(\.platform))
        for platform in Platform.allCases where present.contains(platform) {
            if seen.insert(platform).inserted {
                platforms.append(platform)
            }
        }
        return [.all] + platforms.map(FeedFilter.platform)
    }

    public static func posts(_ posts: [Post], matching filter: FeedFilter) -> [Post] {
        switch filter {
        case .all:
            return posts
        case .platform(let platform):
            return posts.filter { $0.platform == platform }
        }
    }
}

public enum FeedPagination {
    /// Matches the backend scan-cap batch budget so empty TTL pages cannot stall the client.
    public static let maxEmptyPageAdvances = 10

    public static func hasMore(nextCursor: String?) -> Bool {
        normalizedCursor(nextCursor) != nil
    }

    /// Empty or whitespace-only cursors mean the feed is exhausted.
    public static func normalizedCursor(_ cursor: String?) -> String? {
        guard let cursor else { return nil }
        let trimmed = cursor.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
