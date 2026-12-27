import Foundation

/// Pure pending-queue operations for buffering newly arrived posts without
/// mutating the visible feed. Dedupes by post `id` and canonical URL.
public enum PendingFeedQueue: Sendable {
    /// Visible feed cap applied when pending posts are merged into the timeline.
    public static let maxFeedPosts = 200

    /// Adds genuinely new posts that are not already in `visible` or
    /// `existingPending`. Incoming duplicates keep the first occurrence.
    /// The result is newest-first by `curatedAt`, with a stable original-order
    /// tie-breaker.
    public static func enqueue(
        incoming: [Post],
        visible: [Post],
        existingPending: [Post]
    ) -> [Post] {
        var seenIDs = Set<String>()
        var seenURLs = Set<String>()
        absorb(visible, seenIDs: &seenIDs, seenURLs: &seenURLs)
        absorb(existingPending, seenIDs: &seenIDs, seenURLs: &seenURLs)

        var added: [Post] = []
        added.reserveCapacity(incoming.count)
        for post in incoming {
            let urlKey = LocalPostID.canonicalKey(for: post.url)
            if seenIDs.contains(post.id) || seenURLs.contains(urlKey) {
                continue
            }
            seenIDs.insert(post.id)
            seenURLs.insert(urlKey)
            added.append(post)
        }
        return sortedNewestFirst(added + existingPending)
    }

    /// Drops pending posts that are already present in `visible`.
    public static func reconcile(pending: [Post], visible: [Post]) -> [Post] {
        enqueue(incoming: pending, visible: visible, existingPending: [])
    }

    /// Merges `pending` into `visible`, dropping duplicates, ordering with the
    /// same `publishedAt` then `curatedAt` rules as `LocalPostMerge`, and
    /// capping at `limit` posts.
    public static func merge(
        pending: [Post],
        visible: [Post],
        limit: Int = maxFeedPosts
    ) -> [Post] {
        var seenIDs = Set<String>()
        var seenURLs = Set<String>()
        var merged: [Post] = []
        merged.reserveCapacity(pending.count + visible.count)
        for post in pending + visible {
            let urlKey = LocalPostID.canonicalKey(for: post.url)
            if seenIDs.contains(post.id) || seenURLs.contains(urlKey) {
                continue
            }
            seenIDs.insert(post.id)
            seenURLs.insert(urlKey)
            merged.append(post)
        }
        let ordered = sortedLikeVisibleFeed(merged)
        guard limit > 0 else { return [] }
        return Array(ordered.prefix(limit))
    }

    /// Singular/plural label for the floating new-posts pill.
    public static func pillLabel(forCount count: Int) -> String {
        count == 1 ? "1 new post" : "\(count) new posts"
    }

    private static func absorb(
        _ posts: [Post],
        seenIDs: inout Set<String>,
        seenURLs: inout Set<String>
    ) {
        for post in posts {
            seenIDs.insert(post.id)
            seenURLs.insert(LocalPostID.canonicalKey(for: post.url))
        }
    }

    private static func sortedNewestFirst(_ posts: [Post]) -> [Post] {
        posts.enumerated().sorted { lhs, rhs in
            if lhs.element.curatedAt != rhs.element.curatedAt {
                return lhs.element.curatedAt > rhs.element.curatedAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Matches `LocalPostMerge.merge`: newest `publishedAt`, then `curatedAt`,
    /// then original relative order.
    private static func sortedLikeVisibleFeed(_ posts: [Post]) -> [Post] {
        posts.enumerated().sorted { lhs, rhs in
            if lhs.element.publishedAt != rhs.element.publishedAt {
                return lhs.element.publishedAt > rhs.element.publishedAt
            }
            if lhs.element.curatedAt != rhs.element.curatedAt {
                return lhs.element.curatedAt > rhs.element.curatedAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
