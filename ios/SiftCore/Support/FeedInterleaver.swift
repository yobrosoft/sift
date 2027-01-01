import Foundation

/// Deterministic display-order pass that breaks consecutive same-source runs
/// without dropping, duplicating, or reordering posts that share a source key.
public enum FeedInterleaver: Sendable {
    /// Greedy permutation of `posts`: emit the earliest remaining post whose
    /// source key differs from the previously emitted post, falling back to the
    /// earliest remaining post only when every leftover post shares that key.
    public static func interleave(
        _ posts: [Post],
        youtubeHandleChannelIDs: [String: String] = [:]
    ) -> [Post] {
        guard posts.count > 1 else { return posts }

        var remaining = posts
        var result: [Post] = []
        result.reserveCapacity(posts.count)
        var previousKey: String?

        while !remaining.isEmpty {
            let index: Int
            if let previousKey,
               let different = remaining.firstIndex(where: {
                   sourceKey(for: $0, youtubeHandleChannelIDs: youtubeHandleChannelIDs) != previousKey
               }) {
                index = different
            } else {
                index = 0
            }
            let post = remaining.remove(at: index)
            result.append(post)
            previousKey = sourceKey(for: post, youtubeHandleChannelIDs: youtubeHandleChannelIDs)
        }
        return result
    }

    /// Normalized creator/channel/site key so posts from the same source share one identity.
    public static func sourceKey(
        for post: Post,
        youtubeHandleChannelIDs: [String: String] = [:]
    ) -> String {
        switch post.platform {
        case .x:
            return normalizedHandle(post.authorHandle)
                ?? normalizedAuthorName(post.authorName)
                ?? post.id
        case .youtube:
            if let channelID = resolvedYouTubeChannelID(
                for: post,
                youtubeHandleChannelIDs: youtubeHandleChannelIDs
            ) {
                return channelID
            }
            return normalizedHandle(post.authorHandle)
                ?? normalizedAuthorName(post.authorName)
                ?? post.id
        case .hackernews:
            if let host = canonicalHost(of: post.url), host != "news.ycombinator.com" {
                return host
            }
            return normalizedHandle(post.authorHandle)
                ?? normalizedAuthorName(post.authorName)
                ?? post.id
        case .jack:
            return "jack"
        case .rss, .web, .instagram, .tiktok:
            return canonicalHost(of: post.url)
                ?? normalizedAuthorName(post.authorName)
                ?? post.id
        }
    }

    static func resolvedYouTubeChannelID(
        for post: Post,
        youtubeHandleChannelIDs: [String: String]
    ) -> String? {
        if let channelID = post.youtubeChannelID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !channelID.isEmpty {
            return channelID.lowercased()
        }
        guard let handle = normalizedHandle(post.authorHandle) else { return nil }
        let aliasKey = "@\(handle)"
        let mapped = youtubeHandleChannelIDs[aliasKey] ?? youtubeHandleChannelIDs[handle]
        guard let mapped else { return nil }
        let trimmed = mapped.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.lowercased()
    }

    static func canonicalHost(of url: URL) -> String? {
        guard var host = url.host.flatMap(WebURL.normalizedHost) else { return nil }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host.isEmpty ? nil : host
    }

    static func normalizedHandle(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix("@") {
            value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? nil : value
    }

    static func normalizedAuthorName(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty ? nil : value
    }
}
