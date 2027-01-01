import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    /// Rebuilds `visiblePosts` from the current posts, source filter, and dismissals.
    /// Display order is interleaved by source after filtering so `posts` stays in
    /// canonical `curatedAt` / `publishedAt` / `id` order for storage and merge.
    func recomputeVisiblePosts() {
        refreshDismissalCanonicalKeyCache()
        let filtered = FeedFiltering.posts(posts, matching: feedFilter).filter { !isPostDismissed($0) }
        visiblePosts = FeedInterleaver.interleave(
            filtered,
            youtubeHandleChannelIDs: youtubeAliasMap()
        )
    }

    /// Pending posts that would appear under the active source filter.
    var pendingPostsForActiveFilter: [Post] {
        FeedFiltering.posts(pendingPosts, matching: feedFilter).filter { !isPostDismissed($0) }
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

    func loadFeed(reset: Bool, preserveBannerError: Bool = false, advanceEmptyFeed: Bool = true) async {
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
        let auth = authGeneration
        let signedIn = isSignedIn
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
                auth: auth,
                signedIn: signedIn,
                feedToken: feedToken
            ) else { return }
            guard isCurrentFeedLoad(
                settings: session,
                auth: auth,
                signedIn: signedIn,
                feedToken: feedToken
            ) else { return }
            if Task.isCancelled {
                if reset { feedState = posts.isEmpty ? .idle : .loaded }
                return
            }
            let unfilteredCount: Int
            if reset {
                let merged = LocalPostMerge.merge(backend: page.posts, local: localPosts)
                unfilteredCount = merged.count
                posts = excludingDismissedPosts(merged)
                pendingPosts = excludingDismissedPosts(
                    PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                )
                clearLoadedBackendPaginationSession()
                recordLoadedBackendPosts(page.posts)
            } else {
                var appended = LocalPostMerge.appending(page.posts, onto: posts)
                appended = LocalPostMerge.appending(localPosts, onto: appended)
                unfilteredCount = appended.count
                posts = excludingDismissedPosts(appended)
                pendingPosts = excludingDismissedPosts(
                    PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                )
                hasLoadedAdditionalFeedPages = true
                recordLoadedBackendPosts(page.posts)
            }
            nextCursor = FeedPagination.normalizedCursor(page.nextCursor)
            // Pause on raw server/merge progress so an all-dismissed page with a
            // remaining cursor can still advance to later undismissed posts.
            if reset {
                feedPagingPaused = unfilteredCount == 0 && hasMorePages
            } else {
                feedPagingPaused = unfilteredCount == previousCount && hasMorePages
            }
            feedState = .loaded
            bannerError = preserveBannerError ? preservedBannerError : nil
            if !posts.isEmpty {
                awaitingFirstCuration = false
            }
            unlockRefreshLockIfNewPostsArrived(in: posts)
            if advanceEmptyFeed, posts.isEmpty, hasMorePages, !feedPagingPaused {
                // Nested page loads need `isLoadingMore == false` to start; the
                // empty-feed ProgressView stays mounted via `shouldShowEmptyFeedAutoAdvance`.
                isLoadingMore = false
                await advanceEmptyFeedUntilPostsAppear(
                    session: session,
                    auth: auth,
                    feedToken: feedToken
                )
            }
        } catch {
            guard isCurrentFeedLoad(
                settings: session,
                auth: auth,
                signedIn: signedIn,
                feedToken: feedToken
            ) else { return }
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

    /// Starts a cancellable feed reload owned by Retry/Reload buttons in `FeedView`.
    func reloadFeedFromView() {
        let generation = feedReloadTaskBox.begin()
        let task = Task { [weak self] in
            await self?.loadFeed(reset: true)
            self?.feedReloadTaskBox.clearIfCurrent(generation)
        }
        feedReloadTaskBox.store(task, generation: generation)
    }

    /// Merges `pendingPosts` into the visible feed, preserving on-device posts
    /// and enforcing the 200-post cap, then clears the pending buffer.
    func applyPendingPosts() {
        guard !pendingPosts.isEmpty else { return }
        let incoming = excludingDismissedPosts(pendingPosts)
        persistLocalPostsFromPending(incoming)
        let visibleWithLocal = LocalPostMerge.merge(backend: posts, local: localPosts)
        posts = excludingDismissedPosts(PendingFeedQueue.merge(pending: incoming, visible: visibleWithLocal))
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

    /// Keeps the empty-feed ProgressView mounted while a bounded auto-advance is in flight.
    var shouldShowEmptyFeedAutoAdvance: Bool {
        posts.isEmpty
            && hasMorePages
            && !feedPagingPaused
            && (isLoadingMore || shouldAutoAdvanceFeed)
    }

    /// Loads later pages while the visible feed is empty because every returned
    /// post was dismissed. Caps consecutive advances so a fully dismissed feed
    /// cannot spin forever.
    private func advanceEmptyFeedUntilPostsAppear(session: Int, auth: Int, feedToken: Int) async {
        var advances = 0
        while posts.isEmpty,
              hasMorePages,
              !feedPagingPaused,
              advances < FeedPagination.maxEmptyPageAdvances {
            if Task.isCancelled { return }
            guard isCurrentFeedLoad(
                settings: session,
                auth: auth,
                signedIn: true,
                feedToken: feedToken
            ) else { return }
            let cursorBefore = nextCursor
            let countBefore = posts.count
            await loadFeed(reset: false, advanceEmptyFeed: false)
            advances += 1
            if Task.isCancelled { return }
            if !posts.isEmpty {
                return
            }
            if nextCursor == cursorBefore, posts.count == countBefore {
                break
            }
        }
        if Task.isCancelled { return }
        guard isCurrentFeedLoad(
            settings: session,
            auth: auth,
            signedIn: true,
            feedToken: feedToken
        ) else { return }
        if posts.isEmpty, hasMorePages {
            feedPagingPaused = true
        }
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
        let localIncoming = excludingDismissedPosts(incoming).filter { $0.id.hasPrefix(LocalPostID.prefix) }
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
        auth: Int,
        signedIn: Bool,
        feedToken: Int
    ) async throws -> FeedPage? {
        var currentCursor = FeedPagination.normalizedCursor(cursor)
        var advances = 0
        while true {
            let page = try await client.fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: currentCursor
            )
            guard isCurrentFeedLoad(
                settings: session,
                auth: auth,
                signedIn: signedIn,
                feedToken: feedToken
            ) else { return nil }
            let next = FeedPagination.normalizedCursor(page.nextCursor)
            if !page.posts.isEmpty || next == nil || advances >= FeedPagination.maxEmptyPageAdvances {
                return FeedPage(posts: page.posts, nextCursor: next)
            }
            currentCursor = next
            advances += 1
        }
    }
}
