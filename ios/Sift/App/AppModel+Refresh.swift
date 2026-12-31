import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    /// Silent, non-destructive fetch that buffers genuinely new posts into
    /// `pendingPosts` without mutating the visible feed or showing errors.
    @discardableResult
    func checkForNewPostsInBackground() async -> Bool {
        guard isConfigured, isSignedIn, !needsOnboarding else { return false }
        guard !backgroundCheckInFlight else { return false }
        backgroundCheckInFlight = true
        defer { backgroundCheckInFlight = false }

        let session = settingsGeneration
        let auth = authGeneration
        let userID = feedSourcesUserID

        do {
            let page = try await makeClient().fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: nil
            )
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else {
                return true
            }
            pendingPosts = PendingFeedQueue.enqueue(
                incoming: excludingDismissedPosts(page.posts),
                visible: posts,
                existingPending: pendingPosts
            )
            pendingPosts = excludingDismissedPosts(pendingPosts)
        } catch {
            guard session == settingsGeneration, auth == authGeneration else { return true }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return true
            }
            // Swallow transport and server errors so a background poll never
            // interrupts reading with a banner or a failed feed state.
        }

        if decisionModelMode == .appleIntelligence {
            await bufferOnDevicePostsInBackground(session: session, auth: auth, userID: userID)
        }
        await bufferExpansionLeadPostsInBackground(session: session, auth: auth, userID: userID)

        lastBackgroundCheckElapsed = refreshClock.monotonicElapsed
        return true
    }

    /// Restores a signed-in session for a headless background launch without
    /// requiring the SwiftUI view tree to appear.
    func prepareForBackgroundRefresh() async {
        if !isSignedIn || !isConfigured {
            await bootstrap()
        }
    }

    /// Observes scene activity so the polite refresh loop pauses in background
    /// and resumes without an immediate duplicate fetch on a quick app switch.
    func setScenePhaseActive(_ active: Bool) {
        isSceneActive = active
        if active {
            startBackgroundRefreshLoopIfNeeded()
        } else {
            stopBackgroundRefreshLoop()
        }
    }

    func startBackgroundRefreshLoopIfNeeded() {
        guard isSceneActive, isConfigured, isSignedIn, !needsOnboarding else { return }
        backgroundRefreshLoopGeneration += 1
        let generation = backgroundRefreshLoopGeneration
        backgroundRefreshTaskBox.replace(with: Task { [weak self] in
            await self?.runBackgroundRefreshLoop(generation: generation)
        })
    }

    func stopBackgroundRefreshLoop() {
        backgroundRefreshLoopGeneration += 1
        backgroundRefreshTaskBox.cancel()
    }

    func requestRefresh(reloadFeed: Bool = true) async {
        guard isConfigured else {
            bannerError = SiftAPIError.notConfigured.localizedDescription
            showSettings = true
            return
        }
        if isRefreshLocked {
            return
        }

        if decisionModelMode == .appleIntelligence {
            beginRefreshLock(status: "Refreshing via Apple Intelligence…")
            refreshRequestInFlight = true
            let lockToken = refreshLockGeneration
            let session = settingsGeneration
            let task = Task { [weak self] in
                guard let self else { return }
                await self.performOnDeviceRefresh(lockToken: lockToken, session: session)
            }
            onDeviceRefreshTaskBox.replace(with: task)
            await task.value
            return
        }

        let session = settingsGeneration
        refreshStatus = nil
        bannerError = nil
        _ = await performRefresh(session: session, reloadFeed: reloadFeed)
    }

    func refreshFeedFromPull() async {
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performPullRefreshWork()
        }
        pullRefreshTaskBox.replace(with: task)
        await task.value
    }

    private func performPullRefreshWork() async {
        if instructions == nil, isConfigured {
            await loadAuthenticatedContent()
            return
        }
        let refreshAlreadyLocked = isRefreshLocked
        await loadFeed(reset: true)
        applyPendingPosts()
        await loadInstructions()
        // Finish the pull gesture after the cached feed reload; curate in the background.
        if !refreshAlreadyLocked, !isRefreshLocked {
            startBackgroundRefreshAfterPull()
        }
    }

    private func startBackgroundRefreshAfterPull() {
        let task = Task { [weak self] in
            await self?.requestRefresh(reloadFeed: false)
            return
        }
        pullRefreshTaskBox.replace(with: task)
    }

    @discardableResult
    func performRefresh(session: Int, reloadFeed: Bool) async -> Bool {
        guard !isRefreshLocked else { return false }
        beginRefreshLock()
        let lockToken = refreshLockGeneration
        refreshRequestInFlight = true

        do {
            _ = try await makeClient().refresh()
            guard isCurrentRefreshLock(lockToken, session: session) else { return false }
            refreshRequestInFlight = false
            refreshStatus = "Refreshing…"
            if unlockRefreshLockIfNewPostsArrived(in: posts) {
                scheduleLeadFetchDuringManualRefresh(session: session)
                return true
            }
            if reloadFeed {
                await loadFeed(reset: true, preserveBannerError: true)
                guard isCurrentRefreshLock(lockToken, session: session) else { return false }
            }
            if isRefreshLocked {
                startRefreshPolling(session: session, lockToken: lockToken)
            }
            scheduleLeadFetchDuringManualRefresh(session: session)
            return true
        } catch let error as SiftAPIError {
            guard isCurrentRefreshLock(lockToken, session: session) else { return false }
            refreshRequestInFlight = false
            releaseRefreshLock()
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return false
            }
            if case .cooldown(_, let message) = error {
                bannerError = message
            } else {
                bannerError = error.localizedDescription
            }
            return false
        } catch {
            guard isCurrentRefreshLock(lockToken, session: session) else { return false }
            refreshRequestInFlight = false
            releaseRefreshLock()
            bannerError = error.localizedDescription
            return false
        }
    }

    func beginRefreshLockIfNeeded() {
        guard !isRefreshLocked else { return }
        beginRefreshLock()
    }

    private func beginRefreshLock(status: String = "Refreshing…") {
        refreshLockGeneration += 1
        refreshSnapshot = RefreshFeedSnapshot(posts: posts)
        isRefreshing = true
        refreshStatus = status
        bannerError = nil
    }

    private func performOnDeviceRefresh(lockToken: Int, session: Int) async {
        defer {
            if lockToken == refreshLockGeneration {
                refreshRequestInFlight = false
            }
        }
        if Task.isCancelled {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        }

        let auth = authGeneration
        let userID = feedSourcesUserID
        reloadXCredentialState()
        let fetchableSources = sourcesForOnDeviceFetch(trigger: .manual)
        if fetchableSources.isEmpty {
            guard isCurrentRefreshLock(lockToken, session: session) else { return }
            if hasEnabledXSources, !xBearerTokenConfigured {
                xSourceNotice = XSourceNotice.missingToken
                refreshStatus = XSourceNotice.missingToken
            } else {
                refreshStatus = "Add or enable a Hacker News or YouTube source in Settings → Sources."
            }
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            scheduleLeadFetchDuringManualRefresh(session: session)
            return
        }

        let progressBox = OnDeviceRefreshProgressBox(
            progress: OnDeviceRefreshProgress(
                existingKeys: currentCanonicalKeys(),
                remainingModelInputs: DecisionEngineLimits.maxModelInputCandidates,
                requestedSourceCount: fetchableSources.count
            ),
            feedToken: feedGeneration
        )

        let fetchResult: FeedSourceFetchResult
        do {
            fetchResult = try await resolvedFeedSourceFetcher().fetchCandidates(
                from: fetchableSources,
                limit: SourceFetchLimits.defaultLimit,
                onBatch: { [weak self] batch in
                    await self?.applyProgressiveOnDeviceBatch(
                        batch,
                        requestedSources: fetchableSources,
                        progressBox: progressBox,
                        lockToken: lockToken,
                        session: session,
                        auth: auth,
                        userID: userID,
                        destination: .visibleFeed
                    )
                }
            )
        } catch is CancellationError {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        } catch {
            guard isCurrentOnDeviceRefresh(
                lockToken: lockToken,
                session: session,
                auth: auth,
                userID: userID
            ) else { return }
            bannerError = error.localizedDescription
            refreshStatus = nil
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        guard isCurrentOnDeviceRefresh(
            lockToken: lockToken,
            session: session,
            auth: auth,
            userID: userID
        ) else { return }
        if Task.isCancelled {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        }
        if let decisionError = progressBox.progress.decisionError {
            if decisionError is CancellationError {
                finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
                return
            }
            bannerError = decisionError.localizedDescription
            refreshStatus = nil
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        if progressBox.progress.remainingModelInputs > 0, !progressBox.progress.deferredCandidates.isEmpty {
            do {
                try await decideAndMergeOnDeviceCandidates(
                    progressBox.progress.deferredCandidates,
                    requestedSources: fetchableSources,
                    progressBox: progressBox,
                    lockToken: lockToken,
                    session: session,
                    auth: auth,
                    userID: userID,
                    destination: .visibleFeed,
                    backfill: true
                )
            } catch is CancellationError {
                finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
                return
            } catch {
                guard isCurrentOnDeviceRefresh(
                    lockToken: lockToken,
                    session: session,
                    auth: auth,
                    userID: userID
                ) else { return }
                bannerError = error.localizedDescription
                refreshStatus = nil
                releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
                return
            }
        }

        guard isCurrentOnDeviceRefresh(
            lockToken: lockToken,
            session: session,
            auth: auth,
            userID: userID
        ) else { return }

        applyXFetchOutcome(
            requestedSources: fetchableSources,
            result: fetchResult,
            auth: auth,
            userID: userID
        )
        markUnmarkedFetchedSources(
            fetchableSources,
            result: fetchResult,
            progressBox: progressBox
        )

        pendingPosts = excludingDismissedPosts(
            PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
        )
        feedGeneration += 1
        progressBox.feedToken = feedGeneration
        isLoadingMore = false

        if progressBox.progress.newPosts.isEmpty {
            if fetchResult.candidates.isEmpty, !fetchResult.errors.isEmpty, progressBox.progress.seenCandidateCount == 0 {
                bannerError = Self.onDeviceFetchFailureMessage(fetchResult.errors)
                refreshStatus = xSourceNotice
            } else {
                refreshStatus = Self.statusWithPartialFetchNote(
                    "No new matching posts found.",
                    errors: fetchResult.errors,
                    xNotice: xSourceNotice
                )
                surfaceOnDeviceFetchNotice(result: fetchResult, requestedSources: fetchableSources)
            }
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            scheduleLeadFetchDuringManualRefresh(session: session)
            return
        }

        let visibleNewCount = progressBox.progress.newPosts.filter { post in
            visiblePosts.contains(where: { $0.id == post.id })
        }.count
        let baseStatus: String
        if visibleNewCount == 0 {
            baseStatus = "No new matching posts found."
        } else if visibleNewCount == 1 {
            baseStatus = "Updated with 1 new post via Apple Intelligence"
        } else {
            baseStatus = "Updated with \(visibleNewCount) new posts via Apple Intelligence"
        }
        refreshStatus = Self.statusWithPartialFetchNote(
            baseStatus,
            errors: fetchResult.errors,
            xNotice: xSourceNotice
        )
        surfaceOnDeviceFetchNotice(result: fetchResult, requestedSources: fetchableSources)
        releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
        scheduleLeadFetchDuringManualRefresh(session: session)
    }

    /// Fetches due expansion leads during a user-initiated refresh, using the same
    /// caps, cooldowns, and session guards as background lead expansion.
    static func successfullyFetchedSources(
        _ sources: [FeedSource],
        result: FeedSourceFetchResult
    ) -> [FeedSource] {
        if !result.fetchedSourceIDs.isEmpty {
            let fetched = Set(result.fetchedSourceIDs)
            return sources.filter { fetched.contains($0.id) }
        }
        let failed = Set(result.errors.map(\.sourceID))
        return sources.filter { !failed.contains($0.id) }
    }

    func fetchLeadsDuringManualRefresh(session: Int) async {
        guard isSignedIn else { return }
        let auth = authGeneration
        let userID = feedSourcesUserID
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        await bufferExpansionLeadPostsInBackground(session: session, auth: auth, userID: userID)
    }

    /// Runs lead expansion off the refresh lock so pull-to-refresh is not held
    /// through lead network fetches. Cancelled on sign-out/reset via `leadTaskBox`.
    func scheduleLeadFetchDuringManualRefresh(session: Int) {
        guard isSignedIn else { return }
        let auth = authGeneration
        let userID = feedSourcesUserID
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        leadTaskBox.add { [weak self] in
            await self?.fetchLeadsDuringManualRefresh(session: session)
        }
    }

    private func finishCancelledOnDeviceRefresh(lockToken: Int, session: Int) {
        guard isCurrentRefreshLock(lockToken, session: session) else { return }
        refreshStatus = nil
        releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
    }

    private func releaseRefreshLockIfCurrent(lockToken: Int, session: Int) {
        guard isCurrentRefreshLock(lockToken, session: session) else { return }
        releaseRefreshLock()
    }

    func cancelOnDeviceRefresh(clearStatus: Bool) {
        onDeviceRefreshTaskBox.cancel()
        if isRefreshing, decisionModelMode == .appleIntelligence || clearStatus {
            refreshStatus = clearStatus ? nil : refreshStatus
            releaseRefreshLock()
        }
    }

    private func runBackgroundRefreshLoop(generation: Int) async {
        while !Task.isCancelled {
            guard generation == backgroundRefreshLoopGeneration, isSceneActive else { return }

            let interval = backgroundRefreshInterval
            let elapsedSinceLast: TimeInterval
            if let lastBackgroundCheckElapsed {
                elapsedSinceLast = refreshClock.monotonicElapsed - lastBackgroundCheckElapsed
            } else {
                elapsedSinceLast = 0
            }
            let remaining = lastBackgroundCheckElapsed == nil
                ? interval
                : max(0, interval - elapsedSinceLast)

            if remaining > 0 {
                do {
                    try await refreshClock.sleep(for: remaining)
                } catch {
                    return
                }
            }

            guard !Task.isCancelled,
                  generation == backgroundRefreshLoopGeneration,
                  isSceneActive
            else { return }

            let didCheck = await checkForNewPostsInBackground()
            if !didCheck {
                // A skipped in-flight check must not leave remaining == 0, or
                // the loop would spin on the MainActor until the other check
                // finishes.
                lastBackgroundCheckElapsed = refreshClock.monotonicElapsed
            }
        }
    }

    private func bufferOnDevicePostsInBackground(session: Int, auth: Int, userID: String?) async {
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        reloadXCredentialState()
        let fetchableSources = sourcesForOnDeviceFetch(trigger: .background)
        if fetchableSources.isEmpty {
            refreshXSourceNoticeForCurrentConfiguration()
            return
        }

        let progressBox = OnDeviceRefreshProgressBox(
            progress: OnDeviceRefreshProgress(
                existingKeys: currentCanonicalKeys(),
                remainingModelInputs: DecisionEngineLimits.maxModelInputCandidates,
                requestedSourceCount: fetchableSources.count
            ),
            feedToken: feedGeneration
        )

        let fetchResult: FeedSourceFetchResult
        do {
            fetchResult = try await resolvedFeedSourceFetcher().fetchCandidates(
                from: fetchableSources,
                limit: SourceFetchLimits.defaultLimit,
                onBatch: { [weak self] batch in
                    await self?.applyProgressiveOnDeviceBatch(
                        batch,
                        requestedSources: fetchableSources,
                        progressBox: progressBox,
                        lockToken: nil,
                        session: session,
                        auth: auth,
                        userID: userID,
                        destination: .pendingQueue
                    )
                }
            )
        } catch {
            return
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        guard isSignedIn else { return }
        if progressBox.feedToken != feedGeneration {
            progressBox.feedToken = feedGeneration
        }
        if progressBox.progress.remainingModelInputs > 0, !progressBox.progress.deferredCandidates.isEmpty {
            do {
                try await decideAndMergeOnDeviceCandidates(
                    progressBox.progress.deferredCandidates,
                    requestedSources: fetchableSources,
                    progressBox: progressBox,
                    lockToken: nil,
                    session: session,
                    auth: auth,
                    userID: userID,
                    destination: .pendingQueue,
                    backfill: true
                )
            } catch {
                return
            }
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        guard isSignedIn else { return }
        if progressBox.feedToken != feedGeneration {
            progressBox.feedToken = feedGeneration
        }
        applyXFetchOutcome(
            requestedSources: fetchableSources,
            result: fetchResult,
            auth: auth,
            userID: userID
        )
        markUnmarkedFetchedSources(
            fetchableSources,
            result: fetchResult,
            progressBox: progressBox
        )
    }

    private static func statusWithPartialFetchNote(
        _ status: String,
        errors: [SourceFetchFailure],
        xNotice: String? = nil
    ) -> String {
        if let xNotice, errors.contains(where: { $0.kind == .x }) {
            let prefix = status.hasSuffix(".") ? status : "\(status)."
            return "\(prefix) \(xNotice)"
        }
        guard !errors.isEmpty else { return status }
        let prefix = status.hasSuffix(".") ? status : "\(status)."
        if errors.count == 1, let first = errors.first {
            return "\(prefix) Could not fetch \(first.kind.displayName)."
        }
        return "\(prefix) Some sources could not be fetched."
    }

    private static func onDeviceFetchFailureMessage(_ errors: [SourceFetchFailure]) -> String {
        let xNotice = XSourceNotice.message(from: errors)
        let nonXErrors = errors.filter { $0.kind != .x }
        if let xNotice, nonXErrors.isEmpty {
            return xNotice
        }
        if let xNotice, !nonXErrors.isEmpty {
            return "\(xNotice) Some other sources could not be fetched."
        }
        if errors.count == 1, let first = errors.first {
            return "Could not fetch \(first.kind.displayName) posts. \(first.error.localizedDescription)"
        }
        return "Could not fetch posts from your enabled sources. Check Settings → Sources and try again."
    }

    func startRefreshPolling(session: Int, lockToken: Int) {
        refreshPollTaskBox.cancel()
        refreshPollGeneration += 1
        let generation = refreshPollGeneration
        let snapshot = refreshSnapshot ?? RefreshFeedSnapshot(posts: posts)
        let startedAt = refreshClock.monotonicElapsed
        let timeout = refreshSafetyTimeout

        refreshPollTaskBox.replace(with: Task { [weak self] in
            while !Task.isCancelled {
                // Load the clock weakly so this task does not keep AppModel
                // alive across the poll interval; deinit can still cancel it.
                guard let pollInterval = self?.refreshPollInterval else { return }
                do {
                    try await self?.refreshClock.sleep(for: pollInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }

                guard let self else { return }
                guard generation == self.refreshPollGeneration,
                      lockToken == self.refreshLockGeneration,
                      session == self.settingsGeneration
                else { return }

                if self.releaseRefreshPollLockIfTimedOut(
                    startedAt: startedAt,
                    timeout: timeout,
                    generation: generation,
                    lockToken: lockToken,
                    session: session
                ) {
                    return
                }

                await self.pollFeedDuringRefresh(
                    generation: generation,
                    lockToken: lockToken,
                    session: session,
                    snapshot: snapshot
                )

                guard generation == self.refreshPollGeneration,
                      lockToken == self.refreshLockGeneration,
                      session == self.settingsGeneration
                else { return }
                if !self.isRefreshLocked {
                    return
                }
                if self.releaseRefreshPollLockIfTimedOut(
                    startedAt: startedAt,
                    timeout: timeout,
                    generation: generation,
                    lockToken: lockToken,
                    session: session
                ) {
                    return
                }
            }
        })
    }

    /// Releases the refresh lock when polling has reached `refreshSafetyTimeout`.
    /// Call after sleep and again after a poll so a slow feed request cannot
    /// keep the lock for an extra interval.
    private func releaseRefreshPollLockIfTimedOut(
        startedAt: TimeInterval,
        timeout: TimeInterval,
        generation: Int,
        lockToken: Int,
        session: Int
    ) -> Bool {
        guard refreshClock.monotonicElapsed - startedAt >= timeout else { return false }
        releaseRefreshLockIfCurrent(
            generation: generation,
            lockToken: lockToken,
            session: session
        )
        return true
    }

    private func pollFeedDuringRefresh(
        generation: Int,
        lockToken: Int,
        session: Int,
        snapshot: RefreshFeedSnapshot
    ) async {
        do {
            let page = try await makeClient().fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: nil
            )
            guard generation == refreshPollGeneration,
                  lockToken == refreshLockGeneration,
                  session == settingsGeneration
            else { return }
            if snapshot.containsNewPosts(in: page.posts) {
                feedGeneration += 1
                isLoadingMore = false
                if shouldPreserveLoadedPagesDuringRefreshPoll(against: page) {
                    applyRefreshPollPagePreservingLoadedPages(page)
                } else {
                    posts = excludingDismissedPosts(LocalPostMerge.merge(backend: page.posts, local: localPosts))
                    pendingPosts = excludingDismissedPosts(
                        PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                    )
                    nextCursor = FeedPagination.normalizedCursor(page.nextCursor)
                    clearLoadedBackendPaginationSession()
                    recordLoadedBackendPosts(page.posts)
                }
                feedState = .loaded
                if !posts.isEmpty {
                    awaitingFirstCuration = false
                }
                releaseRefreshLockIfCurrent(
                    generation: generation,
                    lockToken: lockToken,
                    session: session
                )
            }
        } catch {
            guard generation == refreshPollGeneration,
                  lockToken == refreshLockGeneration,
                  session == settingsGeneration
            else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
            }
        }
    }

    /// Preserve later pages only when they were actually loaded and the fresh
    /// page 1 still overlaps backend posts from this pagination session,
    /// including posts the user later dismissed. A disjoint page 1 (for
    /// example a burst larger than `defaultFeedLimit`) falls back to the
    /// normal page-1 refresh so posts ranked 21...N stay reachable.
    private func shouldPreserveLoadedPagesDuringRefreshPoll(against page: FeedPage) -> Bool {
        hasLoadedAdditionalFeedPages && refreshPollPageOverlapsLoadedBackendPosts(page)
    }

    private func refreshPollPageOverlapsLoadedBackendPosts(_ page: FeedPage) -> Bool {
        page.posts.contains { post in
            loadedBackendPostIDs.contains(post.id)
                || loadedBackendCanonicalKeys.contains(LocalPostID.canonicalKey(for: post.url))
        }
    }

    /// Surfaces newly arrived page-1 posts while keeping already loaded later
    /// pages and the deeper pagination cursor.
    private func applyRefreshPollPagePreservingLoadedPages(_ page: FeedPage) {
        let previouslyLoaded = posts
        let preservedCursor = nextCursor
        let merged = LocalPostMerge.merge(backend: page.posts, local: localPosts)
        posts = excludingDismissedPosts(LocalPostMerge.appending(previouslyLoaded, onto: merged))
        pendingPosts = excludingDismissedPosts(
            PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
        )
        nextCursor = preservedCursor
        recordLoadedBackendPosts(page.posts)
    }

    @discardableResult
    func unlockRefreshLockIfNewPostsArrived(in posts: [Post]) -> Bool {
        guard isRefreshLocked, let snapshot = refreshSnapshot else { return false }
        guard snapshot.containsNewPosts(in: posts) else { return false }
        // Keep the lock while POST /v1/refresh is still in flight so a concurrent
        // feed load cannot re-enable Refresh and start a second request.
        guard !refreshRequestInFlight else { return false }
        releaseRefreshLock()
        return true
    }

    private func isCurrentRefreshLock(_ lockToken: Int, session: Int) -> Bool {
        lockToken == refreshLockGeneration && session == settingsGeneration
    }

    private func releaseRefreshLockIfCurrent(generation: Int, lockToken: Int, session: Int) {
        guard generation == refreshPollGeneration,
              lockToken == refreshLockGeneration,
              session == settingsGeneration
        else { return }
        releaseRefreshLock()
    }

    private func releaseRefreshLock() {
        refreshLockGeneration += 1
        refreshPollGeneration += 1
        refreshPollTaskBox.cancel()
        refreshSnapshot = nil
        refreshRequestInFlight = false
        isRefreshing = false
        if refreshStatus == "Refreshing…" || refreshStatus == "Refreshing via Apple Intelligence…" {
            refreshStatus = nil
        }
    }

    func cancelRefreshPollingAndClearLock() {
        releaseRefreshLock()
        refreshStatus = nil
    }

    private func currentCanonicalKeys() -> Set<String> {
        var keys = Set(
            (posts + pendingPosts + localPosts).map { LocalPostID.canonicalKey(for: $0.url) }
        )
        keys.formUnion(dismissedCanonicalURLs)
        return keys
    }

    private func isCurrentOnDeviceRefresh(
        lockToken: Int?,
        session: Int,
        auth: Int,
        userID: String?
    ) -> Bool {
        guard isSignedIn,
              session == settingsGeneration,
              auth == authGeneration,
              userID == feedSourcesUserID
        else { return false }
        if let lockToken, !isCurrentRefreshLock(lockToken, session: session) {
            return false
        }
        return true
    }

    private func applyProgressiveOnDeviceBatch(
        _ batch: FeedSourceFetchResult,
        requestedSources: [FeedSource],
        progressBox: OnDeviceRefreshProgressBox,
        lockToken: Int?,
        session: Int,
        auth: Int,
        userID: String?,
        destination: OnDeviceMergeDestination
    ) async {
        guard isCurrentOnDeviceRefresh(
            lockToken: lockToken,
            session: session,
            auth: auth,
            userID: userID
        ) else { return }
        if Task.isCancelled { return }
        if progressBox.feedToken != feedGeneration {
            progressBox.feedToken = feedGeneration
        }

        let fetched = Self.successfullyFetchedSources(requestedSources, result: batch)
        let unmarked = fetched.filter { !progressBox.progress.markedSourceIDs.contains($0.id) }
        if !unmarked.isEmpty || !batch.validatorsBySourceID.isEmpty {
            markFetchedSources(unmarked, validatorsBySourceID: batch.validatorsBySourceID)
            progressBox.progress.markedSourceIDs.formUnion(unmarked.map(\.id))
        }
        progressBox.progress.completedSourceCount += max(
            batch.fetchedSourceIDs.count + batch.errors.count,
            unmarked.count + batch.errors.count
        )
        progressBox.progress.errors.append(contentsOf: batch.errors)

        var fresh: [CandidatePost] = []
        for candidate in FeedSourceFetcher.deduplicated(batch.candidates) {
            let key = LocalPostID.canonicalKey(for: candidate.url)
            if progressBox.progress.existingKeys.contains(key) { continue }
            if !progressBox.progress.seenCandidateKeys.insert(key).inserted { continue }
            fresh.append(candidate)
        }
        progressBox.progress.seenCandidateCount += fresh.count
        guard !fresh.isEmpty else { return }

        let remainingSources = max(
            0,
            progressBox.progress.requestedSourceCount - progressBox.progress.completedSourceCount
        )
        let allowBackfill = remainingSources == 0
        do {
            try await decideAndMergeOnDeviceCandidates(
                fresh,
                requestedSources: requestedSources,
                progressBox: progressBox,
                lockToken: lockToken,
                session: session,
                auth: auth,
                userID: userID,
                destination: destination,
                backfill: allowBackfill
            )
        } catch {
            progressBox.progress.decisionError = error
        }
    }

    private func decideAndMergeOnDeviceCandidates(
        _ candidates: [CandidatePost],
        requestedSources: [FeedSource],
        progressBox: OnDeviceRefreshProgressBox,
        lockToken: Int?,
        session: Int,
        auth: Int,
        userID: String?,
        destination: OnDeviceMergeDestination,
        backfill: Bool
    ) async throws {
        guard progressBox.progress.remainingModelInputs > 0 else {
            progressBox.progress.deferredCandidates.append(contentsOf: candidates)
            return
        }
        let slice = FeedCandidateRanker.modelInputCandidates(
            candidates,
            sources: requestedSources,
            excludingCanonicalKeys: progressBox.progress.existingKeys,
            limit: progressBox.progress.remainingModelInputs,
            backfill: backfill
        )
        let selectedKeys = Set(slice.map { LocalPostID.canonicalKey(for: $0.url) })
        for candidate in candidates {
            let key = LocalPostID.canonicalKey(for: candidate.url)
            if !selectedKeys.contains(key) {
                progressBox.progress.deferredCandidates.append(candidate)
            }
        }
        guard !slice.isEmpty else { return }

        let decisions = try await decisionEngine.decide(
            candidates: slice,
            instructions: currentCurationInstructions()
        )
        guard isCurrentOnDeviceRefresh(
            lockToken: lockToken,
            session: session,
            auth: auth,
            userID: userID
        ) else { return }
        if Task.isCancelled { throw CancellationError() }
        if progressBox.feedToken != feedGeneration {
            progressBox.feedToken = feedGeneration
        }

        progressBox.progress.remainingModelInputs = max(
            0,
            progressBox.progress.remainingModelInputs - slice.count
        )

        let curatedAt = Date()
        var newPosts: [Post] = []
        for decision in decisions where decision.keep {
            let post = decision.candidate.curatedPost(summary: decision.summary, curatedAt: curatedAt)
            let key = LocalPostID.canonicalKey(for: post.url)
            if progressBox.progress.existingKeys.contains(key) { continue }
            progressBox.progress.existingKeys.insert(key)
            if isPostDismissed(post) { continue }
            newPosts.append(post)
        }
        newPosts = LocalPostMerge.sortedForFeed(newPosts)
        guard !newPosts.isEmpty else { return }

        progressBox.progress.newPosts.append(contentsOf: newPosts)
        localPosts = Array((newPosts + localPosts).prefix(DecisionEngineLimits.maxLocalPosts))
        persistLocalPosts()
        switch destination {
        case .visibleFeed:
            posts = excludingDismissedPosts(LocalPostMerge.merge(backend: posts, local: newPosts))
            pendingPosts = excludingDismissedPosts(
                PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
            )
            feedState = .loaded
            awaitingFirstCuration = false
        case .pendingQueue:
            pendingPosts = PendingFeedQueue.enqueue(
                incoming: excludingDismissedPosts(newPosts),
                visible: posts,
                existingPending: pendingPosts
            )
            pendingPosts = excludingDismissedPosts(pendingPosts)
        }
        feedGeneration += 1
        progressBox.feedToken = feedGeneration
        isLoadingMore = false
    }

    private func markUnmarkedFetchedSources(
        _ sources: [FeedSource],
        result: FeedSourceFetchResult,
        progressBox: OnDeviceRefreshProgressBox
    ) {
        let fetched = Self.successfullyFetchedSources(sources, result: result)
        let unmarked = fetched.filter { !progressBox.progress.markedSourceIDs.contains($0.id) }
        guard !unmarked.isEmpty || !result.validatorsBySourceID.isEmpty else { return }
        markFetchedSources(unmarked, validatorsBySourceID: result.validatorsBySourceID)
        progressBox.progress.markedSourceIDs.formUnion(unmarked.map(\.id))
    }
}

private enum OnDeviceMergeDestination {
    case visibleFeed
    case pendingQueue
}

private struct OnDeviceRefreshProgress {
    var existingKeys: Set<String>
    var remainingModelInputs: Int
    var requestedSourceCount: Int
    var completedSourceCount = 0
    var seenCandidateKeys: Set<String> = []
    var seenCandidateCount = 0
    var deferredCandidates: [CandidatePost] = []
    var newPosts: [Post] = []
    var errors: [SourceFetchFailure] = []
    var markedSourceIDs: Set<UUID> = []
    var decisionError: Error?
}

private final class OnDeviceRefreshProgressBox: @unchecked Sendable {
    var progress: OnDeviceRefreshProgress
    var feedToken: Int

    init(progress: OnDeviceRefreshProgress, feedToken: Int) {
        self.progress = progress
        self.feedToken = feedToken
    }
}
