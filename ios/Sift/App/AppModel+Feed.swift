import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    var visiblePosts: [Post] {
        FeedFiltering.posts(posts, matching: feedFilter).filter { !dismissedPostIDs.contains($0.id) }
    }

    /// Pending posts that would appear under the active source filter.
    var pendingPostsForActiveFilter: [Post] {
        FeedFiltering.posts(pendingPosts, matching: feedFilter).filter { !dismissedPostIDs.contains($0.id) }
    }

    var feedFilters: [FeedFilter] {
        FeedFiltering.filters(for: posts)
    }

    var hasMorePages: Bool {
        FeedPagination.hasMore(nextCursor: nextCursor)
    }

    func setFeedFilter(_ filter: FeedFilter) {
        feedFilter = filter
        feedPagingPaused = false
    }

    /// Advances pages while the active source filter has no visible posts.
    func ensureVisiblePostsForActiveFilter() async {
        guard feedFilter != .all, visiblePosts.isEmpty else { return }
        guard !isLoadingMore, feedState != .loading else { return }
        await advanceFeedUntilVisiblePostsGrow(from: 0)
    }

    func loadFeed(reset: Bool, preserveBannerError: Bool = false) async {
        guard isConfigured else {
            feedState = .idle
            posts = []
            pendingPosts = []
            nextCursor = nil
            clearLoadedBackendPaginationSession()
            feedFilter = .all
            feedPagingPaused = false
            return
        }

        let session = settingsGeneration
        let feedToken: Int
        let preservedBannerError = preserveBannerError ? bannerError : nil
        if reset {
            feedGeneration += 1
            feedToken = feedGeneration
            feedState = .loading
            isLoadingMore = false
            feedPagingPaused = false
        } else {
            guard nextCursor != nil, !isLoadingMore, feedState != .loading else { return }
            feedToken = feedGeneration
            isLoadingMore = true
        }
        defer {
            if feedToken == feedGeneration {
                isLoadingMore = false
            }
        }

        do {
            let client = try makeClient()
            let previousCount = posts.count
            guard let page = try await fetchFeedSkippingEmptyPages(
                client: client,
                cursor: reset ? nil : nextCursor,
                session: session,
                feedToken: feedToken
            ) else { return }
            if reset {
                posts = LocalPostMerge.merge(backend: page.posts, local: localPosts)
                pendingPosts = PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                clearLoadedBackendPaginationSession()
                recordLoadedBackendPosts(page.posts)
            } else {
                posts = LocalPostMerge.appending(page.posts, onto: posts)
                posts = LocalPostMerge.appending(localPosts, onto: posts)
                pendingPosts = PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                hasLoadedAdditionalFeedPages = true
                recordLoadedBackendPosts(page.posts)
            }
            nextCursor = FeedPagination.normalizedCursor(page.nextCursor)
            if reset {
                feedPagingPaused = posts.isEmpty && hasMorePages
            } else {
                feedPagingPaused = posts.count == previousCount && hasMorePages
            }
            feedState = .loaded
            bannerError = preserveBannerError ? preservedBannerError : nil
            if !posts.isEmpty {
                awaitingFirstCuration = false
            }
            unlockRefreshLockIfNewPostsArrived(in: posts)
        } catch {
            guard session == settingsGeneration, feedToken == feedGeneration else { return }
            if isCancellation(error) || Task.isCancelled {
                if reset { feedState = posts.isEmpty ? .idle : .loaded }
                return
            }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            if reset && posts.isEmpty {
                feedState = .failed(error.localizedDescription)
            } else {
                bannerError = error.localizedDescription
                if reset {
                    feedState = posts.isEmpty ? .failed(error.localizedDescription) : .loaded
                }
            }
        }
    }

    /// Merges `pendingPosts` into the visible feed, preserving on-device posts
    /// and enforcing the 200-post cap, then clears the pending buffer.
    func applyPendingPosts() {
        guard !pendingPosts.isEmpty else { return }
        let incoming = pendingPosts
        persistLocalPostsFromPending(incoming)
        let visibleWithLocal = LocalPostMerge.merge(backend: posts, local: localPosts)
        posts = PendingFeedQueue.merge(pending: incoming, visible: visibleWithLocal)
        pendingPosts = []
        if !posts.isEmpty {
            feedState = .loaded
            awaitingFirstCuration = false
        }
    }

    func loadMoreIfNeeded(current post: Post) async {
        guard post.id == visiblePosts.last?.id else { return }
        await advanceFeedUntilVisiblePostsGrow(from: visiblePosts.count)
    }

    func loadMoreIfFeedHasCursor() async {
        guard hasMorePages, !feedPagingPaused else { return }
        await loadFeed(reset: false)
    }

    /// Fetches more pages until `visiblePosts` grows, the cursor is exhausted, or the scan bound is hit.
    func advanceFeedUntilVisiblePostsGrow(from visibleBefore: Int) async {
        var advances = 0
        while hasMorePages, !feedPagingPaused, advances < FeedPagination.maxEmptyPageAdvances {
            if Task.isCancelled { return }
            if isLoadingMore { return }
            let cursorBefore = nextCursor
            let countBefore = posts.count
            await loadFeed(reset: false)
            advances += 1
            if Task.isCancelled { return }
            if visiblePosts.count > visibleBefore {
                return
            }
            if nextCursor == cursorBefore, posts.count == countBefore {
                break
            }
        }
        if Task.isCancelled { return }
        if hasMorePages, visiblePosts.count == visibleBefore {
            feedPagingPaused = true
        }
    }

    var shouldAutoAdvanceFeed: Bool {
        hasMorePages && !feedPagingPaused && !isLoadingMore
    }

    func persistLocalPosts() {
        guard let userID = feedSourcesUserID else { return }
        try? settingsStore.saveLocalPosts(localPosts, forUserID: userID)
    }

    func recordLoadedBackendPosts(_ backendPosts: [Post]) {
        for post in backendPosts where !post.id.hasPrefix(LocalPostID.prefix) {
            loadedBackendPostIDs.insert(post.id)
            loadedBackendCanonicalKeys.insert(LocalPostID.canonicalKey(for: post.url))
        }
    }

    func clearLoadedBackendPaginationSession() {
        hasLoadedAdditionalFeedPages = false
        loadedBackendPostIDs = []
        loadedBackendCanonicalKeys = []
    }

    private func persistLocalPostsFromPending(_ incoming: [Post]) {
        let localIncoming = incoming.filter { $0.id.hasPrefix(LocalPostID.prefix) }
        guard !localIncoming.isEmpty else { return }
        var seen = Set(localPosts.map { LocalPostID.canonicalKey(for: $0.url) })
        var merged = localPosts
        for post in localIncoming {
            let key = LocalPostID.canonicalKey(for: post.url)
            if seen.contains(key) { continue }
            seen.insert(key)
            merged.insert(post, at: 0)
        }
        localPosts = Array(merged.prefix(DecisionEngineLimits.maxLocalPosts))
        persistLocalPosts()
    }

    /// Advances through empty scan-cap pages while `next_cursor` remains set, up to a bound.
    private func fetchFeedSkippingEmptyPages(
        client: SiftAPIClient,
        cursor: String?,
        session: Int,
        feedToken: Int
    ) async throws -> FeedPage? {
        var currentCursor = FeedPagination.normalizedCursor(cursor)
        var advances = 0
        while true {
            let page = try await client.fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: currentCursor
            )
            guard session == settingsGeneration, feedToken == feedGeneration else { return nil }
            let next = FeedPagination.normalizedCursor(page.nextCursor)
            if !page.posts.isEmpty || next == nil || advances >= FeedPagination.maxEmptyPageAdvances {
                return FeedPage(posts: page.posts, nextCursor: next)
            }
            currentCursor = next
            advances += 1
        }
    }
}
