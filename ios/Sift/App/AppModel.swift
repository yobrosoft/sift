import Foundation
import Observation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum LoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

protocol RefreshClock: Sendable {
    /// Monotonic seconds from a fixed origin. Unaffected by wall-clock jumps.
    var monotonicElapsed: TimeInterval { get }
    func sleep(for interval: TimeInterval) async throws
}

struct SystemRefreshClock: RefreshClock {
    private let origin = ContinuousClock.now

    var monotonicElapsed: TimeInterval {
        let duration = origin.duration(to: ContinuousClock.now)
        return TimeInterval(duration.components.seconds)
            + TimeInterval(duration.components.attoseconds) / 1_000_000_000_000_000_000
    }

    func sleep(for interval: TimeInterval) async throws {
        if interval <= 0 {
            await Task.yield()
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: .seconds(interval))
    }
}

@MainActor
@Observable
final class AppModel {
    var settings: AppSettings
    var decisionModelMode: DecisionModelMode
    var feedSources: [FeedSource]
    var posts: [Post] = []
    /// Newly arrived posts held off the visible timeline until the user taps the pill.
    var pendingPosts: [Post] = []
    var nextCursor: String?
    var feedFilter: FeedFilter = .all
    var feedState: LoadState = .idle
    var isLoadingMore = false
    /// Set when a scan-cap page returns no new posts but still has a cursor, so the UI does not spin forever.
    var feedPagingPaused = false
    var instructions: InstructionsDocument?
    var instructionsDraft = ""
    var triggerRefreshOnSave = false
    var instructionsState: LoadState = .idle
    var instructionsStatus: String?
    var refreshStatus: String?
    var bannerError: String?
    var isRefreshing = false
    var showSettings = false
    var safariURL: URL?
    var isSignedIn = false
    var isSigningIn = false
    var isRestoringSession = false
    var isCheckingOnboarding = false
    var needsOnboarding = false
    var onboardingDraft = ""
    var onboardingError: String?
    var isSavingOnboarding = false
    var awaitingFirstCuration = false
    var signInError: String?
    var sessionMessage: String?

    private let settingsStore: SettingsStore
    private let secrets: SecretStore
    private let session: URLSession
    private let authSession: AuthSessionManager
    private let feedSourceFetcher: any FeedSourceFetching
    private let decisionEngine: any PostDecisionEngine
    private let leadFetcher: any ExpansionLeadFetching
    private let leadRelevanceFilter: any PostDecisionEngine
    private let refreshPollInterval: TimeInterval
    private let refreshSafetyTimeout: TimeInterval
    private let refreshClock: any RefreshClock
    /// Active-session silent refresh cadence. Default is 7 minutes.
    let backgroundRefreshInterval: TimeInterval
    private var settingsGeneration = 0
    /// Bumped on sign-in, sign-out, and account switch so in-flight background
    /// checks cannot enqueue a previous user's posts.
    private var authGeneration = 0
    private var feedGeneration = 0
    private var feedSourcesUserID: String?
    private var refreshPollGeneration = 0
    private var refreshLockGeneration = 0
    private var refreshRequestInFlight = false
    private var backgroundCheckInFlight = false
    private var backgroundRefreshLoopGeneration = 0
    private var isSceneActive = false
    private var lastBackgroundCheckElapsed: TimeInterval?
    /// Held off the main actor so `deinit` can cancel polling on Swift toolchains
    /// that do not support `isolated deinit`.
    nonisolated private let refreshPollTaskBox = RefreshPollTaskBox()
    nonisolated private let onDeviceRefreshTaskBox = RefreshPollTaskBox()
    nonisolated private let pullRefreshTaskBox = RefreshPollTaskBox()
    nonisolated private let backgroundRefreshTaskBox = RefreshPollTaskBox()
    nonisolated private let leadTaskBox = LeadWorkTaskBox()
    private var refreshSnapshot: RefreshFeedSnapshot?
    private var localPosts: [Post] = []
    private var engagementSnapshot = EngagementSnapshot.empty
    private var leadLedger = LeadLedger()
    private var dismissedPostIDs: Set<String> = []
    private var cardAppearElapsed: [String: TimeInterval] = [:]
    private var dwellRecordedPostIDs: Set<String> = []
    private var lightboxRecordedPostIDs: Set<String> = []
    private var videoPlayStartedElapsed: [String: TimeInterval] = [:]
    private var videoRecordedPostIDs: Set<String> = []

    init(
        settingsStore: SettingsStore? = nil,
        secrets: SecretStore = KeychainSecretStore(),
        session: URLSession = .shared,
        refreshPollInterval: TimeInterval = 5,
        refreshSafetyTimeout: TimeInterval = 90,
        refreshClock: any RefreshClock = SystemRefreshClock(),
        backgroundRefreshInterval: TimeInterval = 420,
        feedSourceFetcher: any FeedSourceFetching = FeedSourceFetcher(),
        decisionEngine: any PostDecisionEngine = AppleIntelligenceDecisionEngine(),
        leadFetcher: (any ExpansionLeadFetching)? = nil,
        leadRelevanceFilter: (any PostDecisionEngine)? = nil
    ) {
        self.secrets = secrets
        self.settingsStore = settingsStore ?? SettingsStore(
            secrets: secrets,
            persistence: UserDefaultsSettingsPersistence()
        )
        self.session = session
        self.feedSourceFetcher = feedSourceFetcher
        self.decisionEngine = decisionEngine
        self.leadFetcher = leadFetcher ?? ExpansionLeadFetcher(session: session)
        self.leadRelevanceFilter = leadRelevanceFilter ?? LeadRelevanceFilter(primary: decisionEngine)
        self.refreshPollInterval = refreshPollInterval
        self.refreshSafetyTimeout = refreshSafetyTimeout
        self.refreshClock = refreshClock
        self.backgroundRefreshInterval = backgroundRefreshInterval
        self.settings = (try? self.settingsStore.load()) ?? AppSettings()
        self.decisionModelMode = self.settingsStore.loadDecisionModelMode()
        self.feedSources = []
        self.authSession = AuthSessionManager(secrets: secrets, session: session)
        Task { await self.configureAuthSession() }
    }

    deinit {
        refreshPollTaskBox.cancel()
        onDeviceRefreshTaskBox.cancel()
        pullRefreshTaskBox.cancel()
        backgroundRefreshTaskBox.cancel()
        leadTaskBox.cancel()
    }

    var hasBackendURL: Bool { settings.isConfigured }

    var enabledSourceCount: Int {
        feedSources.filter(\.isEnabled).count
    }

    var sourceCountLabel: String {
        "\(enabledSourceCount)/\(feedSources.count)"
    }

    func setDecisionModelMode(_ mode: DecisionModelMode) {
        if mode != decisionModelMode {
            cancelOnDeviceRefresh(clearStatus: true)
        }
        settingsStore.saveDecisionModelMode(mode)
        decisionModelMode = mode
    }

    @discardableResult
    func addSource(kind: SourceKind, identifier: String) throws -> FeedSource {
        guard let userID = feedSourcesUserID else {
            throw FeedSourceError.notSignedIn
        }
        let source = try settingsStore.addSource(kind: kind, identifier: identifier, forUserID: userID)
        feedSources = settingsStore.feedSources(forUserID: userID)
        return source
    }

    func toggleSource(id: UUID) {
        guard let userID = feedSourcesUserID else {
            bannerError = FeedSourceError.notSignedIn.localizedDescription
            return
        }
        do {
            try settingsStore.toggleSource(id: id, forUserID: userID)
            feedSources = settingsStore.feedSources(forUserID: userID)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func deleteSource(id: UUID) {
        guard let userID = feedSourcesUserID else {
            bannerError = FeedSourceError.notSignedIn.localizedDescription
            return
        }
        do {
            try settingsStore.deleteSource(id: id, forUserID: userID)
            feedSources = settingsStore.feedSources(forUserID: userID)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    var isConfigured: Bool { hasBackendURL && isSignedIn }

    var isUsingCustomServerURL: Bool {
        !SiftAPIConfiguration.isDefaultBaseURL(settings.baseURLString)
    }

    /// Covers both the in-flight `POST /v1/refresh` and the post-refresh feed polling window.
    var isRefreshLocked: Bool { isRefreshing }

    /// Bottom-bar copy: transient errors stay visible, then the in-flight refresh label.
    var bottomBarText: String? {
        bannerError ?? refreshStatus
    }

    var hasUnsavedInstructionsEdits: Bool {
        instructionsDraft != (instructions?.instructions ?? "")
    }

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

    func makeClient() throws -> SiftAPIClient {
        let configuration = try SiftAPIConfiguration.parse(baseURLString: settings.baseURLString)
        return SiftAPIClient(configuration: configuration, tokenProvider: authSession, session: session)
    }

    func openPost(_ post: Post) {
        guard let url = WebURL.safariURL(from: post.url) else {
            bannerError = "This post does not have a valid web link."
            safariURL = nil
            return
        }
        bannerError = nil
        safariURL = url
        recordEngagement(post, kind: .openedLink)
    }

    func cardDidAppear(_ post: Post) {
        cardAppearElapsed[post.id] = refreshClock.monotonicElapsed
    }

    func cardDidDisappear(_ post: Post) {
        guard let started = cardAppearElapsed.removeValue(forKey: post.id) else { return }
        let duration = refreshClock.monotonicElapsed - started
        guard let kind = EngagementCapture.dwellKind(visibleDuration: duration) else { return }
        guard dwellRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: kind)
    }

    func lightboxDidOpen(_ post: Post) {
        guard lightboxRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: .lightboxZoom)
    }

    func videoPlaybackStarted(_ post: Post) {
        videoPlayStartedElapsed[post.id] = refreshClock.monotonicElapsed
    }

    func videoPlaybackStopped(_ post: Post) {
        guard let started = videoPlayStartedElapsed.removeValue(forKey: post.id) else { return }
        let duration = refreshClock.monotonicElapsed - started
        recordWatchedVideoIfNeeded(post, duration: duration)
    }

    func videoPlaybackReachedThreshold(_ post: Post) {
        guard let started = videoPlayStartedElapsed[post.id] else { return }
        let duration = refreshClock.monotonicElapsed - started
        recordWatchedVideoIfNeeded(post, duration: duration)
    }

    private func recordWatchedVideoIfNeeded(_ post: Post, duration: TimeInterval) {
        guard EngagementCapture.videoKind(playDuration: duration) != nil else { return }
        guard videoRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: .watchedVideo)
    }

    func boostPost(_ post: Post) {
        recordEngagement(post, kind: .boost)
    }

    func dismissPost(_ post: Post) {
        recordEngagement(post, kind: .dismiss)
        dismissedPostIDs.insert(post.id)
        posts.removeAll { $0.id == post.id }
        pendingPosts.removeAll { $0.id == post.id }
        persistEngagement()
    }

    /// Test hook for dwell / playback evaluation without driving SwiftUI timers.
    func recordEngagementForTesting(_ post: Post, kind: EngagementKind) {
        recordEngagement(post, kind: kind)
    }

    var engagementEventsForTesting: [EngagementEvent] { engagementSnapshot.events }
    var expansionLeadsForTesting: [ExpansionLead] { leadLedger.leads }

    func saveSettings(baseURLString: String) async throws {
        let resolved = SiftAPIConfiguration.resolvedBaseURLString(baseURLString)
        _ = try SiftAPIConfiguration.parse(baseURLString: resolved)
        let previous = SiftAPIConfiguration.normalizedBaseURLString(settings.baseURLString)
        let next = SiftAPIConfiguration.normalizedBaseURLString(resolved)
        let urlChanged = previous != next
        if urlChanged {
            await configureAuthSession()
            await authSession.logout()
            applySignedOutState(message: nil)
            settingsGeneration += 1
            feedGeneration += 1
            resetLoadedContent()
        }
        try settingsStore.save(AppSettings(baseURLString: resolved))
        settings = try settingsStore.load()
        await configureAuthSession()
    }

    func resetServerURLToDefault() async {
        do {
            try await saveSettings(baseURLString: "")
            signInError = nil
            sessionMessage = nil
        } catch {
            signInError = error.localizedDescription
        }
    }

    func signInWithApple(identityToken: String) async {
        signInError = nil
        guard hasBackendURL else {
            signInError = SiftAPIError.notConfigured.localizedDescription
            return
        }
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            await configureAuthSession()
            _ = try await authSession.signInWithApple(identityToken: identityToken)
            authGeneration += 1
            isSignedIn = true
            sessionMessage = nil
            await reloadFeedSourcesForAuthenticatedUser()
            isCheckingOnboarding = true
            await loadAuthenticatedContent()
            startBackgroundRefreshLoopIfNeeded()
        } catch {
            isSignedIn = false
            signInError = error.localizedDescription
        }
    }

    func signOut() async {
        await configureAuthSession()
        await authSession.logout()
        applySignedOutState(message: nil)
        showSettings = false
    }

    func bootstrap() async {
        await configureAuthSession()
        await authSession.setInvalidationHandler { [weak self] in
            await self?.handleSessionInvalidated()
        }

        guard hasBackendURL else {
            feedState = .idle
            isSignedIn = false
            return
        }

        if !isSignedIn {
            await restoreSessionIfNeeded()
        }
        guard isSignedIn else {
            feedState = .idle
            return
        }
        await reloadFeedSourcesForAuthenticatedUser()
        isCheckingOnboarding = true
        await loadAuthenticatedContent()
        startBackgroundRefreshLoopIfNeeded()
    }

    func loadFeed(reset: Bool, preserveBannerError: Bool = false) async {
        guard isConfigured else {
            feedState = .idle
            posts = []
            pendingPosts = []
            nextCursor = nil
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
            } else {
                posts = LocalPostMerge.appending(page.posts, onto: posts)
                posts = LocalPostMerge.appending(localPosts, onto: posts)
                pendingPosts = PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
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
                incoming: page.posts,
                visible: posts,
                existingPending: pendingPosts
            )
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

    func loadInstructions() async {
        guard isConfigured else { return }
        let session = settingsGeneration
        instructionsState = .loading
        do {
            let document = try await makeClient().getInstructions()
            guard session == settingsGeneration else { return }
            let preserveDraft = hasUnsavedInstructionsEdits
            instructions = document
            if !preserveDraft {
                instructionsDraft = document.instructions
            }
            instructionsState = .loaded
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            instructionsState = .failed(error.localizedDescription)
        }
    }

    func saveOnboardingPreferences() async {
        guard isConfigured else {
            onboardingError = SiftAPIError.notConfigured.localizedDescription
            return
        }
        let trimmed = onboardingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onboardingError = "Tell Sift what you want curated."
            return
        }

        let session = settingsGeneration
        isSavingOnboarding = true
        onboardingError = nil
        defer {
            if session == settingsGeneration {
                isSavingOnboarding = false
            }
        }

        do {
            let saved = try await makeClient().putInstructions(
                PutInstructionsRequest(instructions: trimmed, triggerRefresh: false)
            )
            guard session == settingsGeneration else { return }
            instructions = saved
            instructionsDraft = saved.instructions
            instructionsState = .loaded
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            onboardingError = error.localizedDescription
            return
        }

        let refreshSucceeded = await performRefresh(session: session, reloadFeed: false)
        guard session == settingsGeneration, isSignedIn else { return }
        awaitingFirstCuration = refreshSucceeded
        needsOnboarding = false
        onboardingDraft = ""
        onboardingError = nil
        await loadFeed(reset: true, preserveBannerError: true)
    }

    func saveInstructions() async {
        guard isConfigured else {
            instructionsStatus = SiftAPIError.notConfigured.localizedDescription
            return
        }
        let session = settingsGeneration
        instructionsState = .loading
        instructionsStatus = nil
        do {
            let saved = try await makeClient().putInstructions(
                PutInstructionsRequest(
                    instructions: instructionsDraft,
                    triggerRefresh: triggerRefreshOnSave
                )
            )
            guard session == settingsGeneration else { return }
            instructions = saved
            instructionsDraft = saved.instructions
            instructionsState = .loaded

            if triggerRefreshOnSave {
                if let refresh = saved.refresh {
                    instructionsStatus = refresh.userFacingMessage
                    if refresh.status == "requested" {
                        beginRefreshLockIfNeeded()
                        let lockToken = refreshLockGeneration
                        refreshStatus = "Refreshing…"
                        if unlockRefreshLockIfNewPostsArrived(in: posts) == false {
                            startRefreshPolling(session: session, lockToken: lockToken)
                        }
                    }
                } else {
                    instructionsStatus = "Instructions saved."
                }
            } else {
                instructionsStatus = "Instructions saved."
            }
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            instructionsState = .failed(error.localizedDescription)
            instructionsStatus = error.localizedDescription
        }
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
        await loadInstructions()
        // Finish the pull gesture after the cached feed reload; curate in the background.
        if !refreshAlreadyLocked, !isRefreshLocked {
            startBackgroundRefreshAfterPull()
        }
    }

    private func startBackgroundRefreshAfterPull() {
        Task { [weak self] in
            await self?.requestRefresh(reloadFeed: false)
        }
    }

    func applyAuthenticatedSessionForTesting(
        accessToken: String,
        refreshToken: String,
        expiresIn: TimeInterval = 900,
        userID: String? = "joel"
    ) async throws {
        try secrets.set(refreshToken, for: AuthSessionManager.refreshTokenAccount)
        if let userID, !userID.isEmpty {
            try secrets.set(userID, for: AuthSessionManager.userIDAccount)
        }
        await configureAuthSession()
        await authSession.adoptSessionForTesting(
            accessToken: accessToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            userID: userID
        )
        authGeneration += 1
        isSignedIn = true
        sessionMessage = nil
        signInError = nil
        await reloadFeedSourcesForAuthenticatedUser()
    }

    private func restoreSessionIfNeeded() async {
        guard await authSession.hasRefreshToken() else {
            isSignedIn = false
            return
        }
        isRestoringSession = true
        defer { isRestoringSession = false }
        do {
            _ = try await authSession.restoreSession()
            authGeneration += 1
            isSignedIn = true
            sessionMessage = nil
            await reloadFeedSourcesForAuthenticatedUser()
        } catch is CancellationError {
            return
        } catch {
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
            } else {
                isSignedIn = false
                signInError = error.localizedDescription
            }
        }
    }

    private func loadAuthenticatedContent() async {
        isCheckingOnboarding = true
        defer { isCheckingOnboarding = false }

        let session = settingsGeneration
        do {
            let document = try await makeClient().getInstructions()
            guard session == settingsGeneration else { return }
            instructions = document
            instructionsDraft = document.instructions
            instructionsState = .loaded
            if Self.instructionsAreEmpty(document.instructions) {
                needsOnboarding = true
                onboardingDraft = ""
                onboardingError = nil
                return
            }
            needsOnboarding = false
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            // A failed fetch is not the same as empty instructions. Returning
            // users should land on the feed instead of being trapped in onboarding.
            needsOnboarding = false
            instructionsState = .failed(error.localizedDescription)
            bannerError = error.localizedDescription
        }

        await loadFeed(reset: true, preserveBannerError: true)
        startBackgroundRefreshLoopIfNeeded()
    }

    @discardableResult
    private func performRefresh(session: Int, reloadFeed: Bool) async -> Bool {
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
                return true
            }
            if reloadFeed {
                await loadFeed(reset: true, preserveBannerError: true)
                guard isCurrentRefreshLock(lockToken, session: session) else { return false }
            }
            if isRefreshLocked {
                startRefreshPolling(session: session, lockToken: lockToken)
            }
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

    private func beginRefreshLockIfNeeded() {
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

        let enabledSources = feedSources.filter(\.isEnabled)
        let fetchableSources = enabledSources.filter { $0.kind == .hackernews || $0.kind == .youtube }
        if fetchableSources.isEmpty {
            guard isCurrentRefreshLock(lockToken, session: session) else { return }
            if enabledSources.contains(where: { $0.kind == .x }) {
                refreshStatus = "On-device X fetching isn't supported yet. Add a Hacker News or YouTube source in Settings → Sources."
            } else {
                refreshStatus = "Add or enable a Hacker News or YouTube source in Settings → Sources."
            }
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        let fetchResult: FeedSourceFetchResult
        do {
            fetchResult = try await feedSourceFetcher.fetchCandidates(
                from: fetchableSources,
                limit: SourceFetchLimits.defaultLimit
            )
        } catch is CancellationError {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        } catch {
            guard isCurrentRefreshLock(lockToken, session: session) else { return }
            bannerError = error.localizedDescription
            refreshStatus = nil
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        guard isCurrentRefreshLock(lockToken, session: session) else { return }
        if Task.isCancelled {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        }

        let existingKeys = Set(
            (posts + localPosts).map { LocalPostID.canonicalKey(for: $0.url) }
        )
        let unseenCandidates = DecisionPromptBuilder.boundedCandidates(
            fetchResult.candidates,
            excludingCanonicalKeys: existingKeys
        )

        if unseenCandidates.isEmpty {
            if fetchResult.candidates.isEmpty, !fetchResult.errors.isEmpty {
                bannerError = Self.onDeviceFetchFailureMessage(fetchResult.errors)
                refreshStatus = nil
            } else {
                refreshStatus = Self.statusWithPartialFetchNote(
                    "No new matching posts found.",
                    errors: fetchResult.errors
                )
            }
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        let instructionText = currentCurationInstructions()
        let decisions: [CandidateDecision]
        do {
            decisions = try await decisionEngine.decide(
                candidates: unseenCandidates,
                instructions: instructionText
            )
        } catch is CancellationError {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        } catch {
            guard isCurrentRefreshLock(lockToken, session: session) else { return }
            bannerError = error.localizedDescription
            refreshStatus = nil
            releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
            return
        }

        guard isCurrentRefreshLock(lockToken, session: session) else { return }
        if Task.isCancelled {
            finishCancelledOnDeviceRefresh(lockToken: lockToken, session: session)
            return
        }

        let curatedAt = Date()
        var mergedKeys = existingKeys
        var newPosts: [Post] = []
        for decision in decisions where decision.keep {
            let post = decision.candidate.curatedPost(summary: decision.summary, curatedAt: curatedAt)
            let key = LocalPostID.canonicalKey(for: post.url)
            if mergedKeys.contains(key) {
                continue
            }
            mergedKeys.insert(key)
            newPosts.append(post)
        }
        newPosts.sort { lhs, rhs in
            if lhs.publishedAt != rhs.publishedAt {
                return lhs.publishedAt > rhs.publishedAt
            }
            return lhs.id < rhs.id
        }

        if !newPosts.isEmpty {
            localPosts = Array((newPosts + localPosts).prefix(DecisionEngineLimits.maxLocalPosts))
            persistLocalPosts()
            posts = LocalPostMerge.merge(backend: posts, local: newPosts)
            feedState = .loaded
            awaitingFirstCuration = false
        }
        feedGeneration += 1
        isLoadingMore = false

        let baseStatus: String
        if newPosts.isEmpty {
            baseStatus = "No new matching posts found."
        } else if newPosts.count == 1 {
            baseStatus = "Updated with 1 new post via Apple Intelligence"
        } else {
            baseStatus = "Updated with \(newPosts.count) new posts via Apple Intelligence"
        }
        refreshStatus = Self.statusWithPartialFetchNote(baseStatus, errors: fetchResult.errors)
        releaseRefreshLockIfCurrent(lockToken: lockToken, session: session)
    }

    private func currentCurationInstructions() -> String {
        instructions?.instructions ?? ""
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

    private func cancelOnDeviceRefresh(clearStatus: Bool) {
        onDeviceRefreshTaskBox.cancel()
        if isRefreshing, decisionModelMode == .appleIntelligence || clearStatus {
            refreshStatus = clearStatus ? nil : refreshStatus
            releaseRefreshLock()
        }
    }

    private func persistLocalPosts() {
        guard let userID = feedSourcesUserID else { return }
        try? settingsStore.saveLocalPosts(localPosts, forUserID: userID)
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
        let enabledSources = feedSources.filter(\.isEnabled)
        let fetchableSources = enabledSources.filter { $0.kind == .hackernews || $0.kind == .youtube }
        guard !fetchableSources.isEmpty else { return }

        let fetchResult: FeedSourceFetchResult
        do {
            fetchResult = try await feedSourceFetcher.fetchCandidates(
                from: fetchableSources,
                limit: SourceFetchLimits.defaultLimit
            )
        } catch {
            return
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }

        let existingKeys = Set(
            (posts + pendingPosts + localPosts).map { LocalPostID.canonicalKey(for: $0.url) }
        )
        let unseenCandidates = DecisionPromptBuilder.boundedCandidates(
            fetchResult.candidates,
            excludingCanonicalKeys: existingKeys
        )
        guard !unseenCandidates.isEmpty else { return }

        let decisions: [CandidateDecision]
        do {
            decisions = try await decisionEngine.decide(
                candidates: unseenCandidates,
                instructions: currentCurationInstructions()
            )
        } catch {
            return
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }

        let curatedAt = Date()
        var mergedKeys = existingKeys
        var newPosts: [Post] = []
        for decision in decisions where decision.keep {
            let post = decision.candidate.curatedPost(summary: decision.summary, curatedAt: curatedAt)
            let key = LocalPostID.canonicalKey(for: post.url)
            if mergedKeys.contains(key) {
                continue
            }
            mergedKeys.insert(key)
            newPosts.append(post)
        }
        guard !newPosts.isEmpty else { return }
        pendingPosts = PendingFeedQueue.enqueue(
            incoming: newPosts,
            visible: posts,
            existingPending: pendingPosts
        )
    }

    private func isCurrentBackgroundSession(settings: Int, auth: Int, userID: String?) -> Bool {
        settings == settingsGeneration
            && auth == authGeneration
            && userID == feedSourcesUserID
            && isSignedIn
    }

    private static func statusWithPartialFetchNote(_ status: String, errors: [SourceFetchFailure]) -> String {
        guard !errors.isEmpty else { return status }
        let prefix = status.hasSuffix(".") ? status : "\(status)."
        if errors.count == 1, let first = errors.first {
            return "\(prefix) Could not fetch \(first.kind.displayName)."
        }
        return "\(prefix) Some sources could not be fetched."
    }

    private static func onDeviceFetchFailureMessage(_ errors: [SourceFetchFailure]) -> String {
        if errors.count == 1, let first = errors.first {
            return "Could not fetch \(first.kind.displayName) posts. \(first.error.localizedDescription)"
        }
        return "Could not fetch posts from your enabled sources. Check Settings → Sources and try again."
    }

    private func startRefreshPolling(session: Int, lockToken: Int) {
        refreshPollTaskBox.cancel()
        refreshPollGeneration += 1
        let generation = refreshPollGeneration
        let snapshot = refreshSnapshot ?? RefreshFeedSnapshot(posts: posts)
        let startedAt = refreshClock.monotonicElapsed
        let timeout = refreshSafetyTimeout

        refreshPollTaskBox.replace(with: Task { [weak self] in
            while !Task.isCancelled {
                let sleepConfig: (clock: any RefreshClock, interval: TimeInterval)?
                sleepConfig = self.map { ($0.refreshClock, $0.refreshPollInterval) }
                guard let sleepConfig else { return }

                do {
                    try await sleepConfig.clock.sleep(for: sleepConfig.interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }

                let shouldPoll: Bool
                if let modelAfterSleep = self {
                    guard generation == modelAfterSleep.refreshPollGeneration,
                          lockToken == modelAfterSleep.refreshLockGeneration,
                          session == modelAfterSleep.settingsGeneration
                    else { return }

                    if modelAfterSleep.refreshClock.monotonicElapsed - startedAt >= timeout {
                        modelAfterSleep.releaseRefreshLockIfCurrent(
                            generation: generation,
                            lockToken: lockToken,
                            session: session
                        )
                        return
                    }
                    shouldPoll = true
                } else {
                    return
                }

                if shouldPoll {
                    await self?.pollFeedDuringRefresh(
                        generation: generation,
                        lockToken: lockToken,
                        session: session,
                        snapshot: snapshot
                    )
                }

                guard let modelAfterPoll = self else { return }
                guard generation == modelAfterPoll.refreshPollGeneration,
                      lockToken == modelAfterPoll.refreshLockGeneration,
                      session == modelAfterPoll.settingsGeneration
                else { return }
                if !modelAfterPoll.isRefreshLocked {
                    return
                }
                if modelAfterPoll.refreshClock.monotonicElapsed - startedAt >= timeout {
                    modelAfterPoll.releaseRefreshLockIfCurrent(
                        generation: generation,
                        lockToken: lockToken,
                        session: session
                    )
                    return
                }
            }
        })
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
                posts = LocalPostMerge.merge(backend: page.posts, local: localPosts)
                pendingPosts = PendingFeedQueue.reconcile(pending: pendingPosts, visible: posts)
                nextCursor = FeedPagination.normalizedCursor(page.nextCursor)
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

    @discardableResult
    private func unlockRefreshLockIfNewPostsArrived(in posts: [Post]) -> Bool {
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

    private func cancelRefreshPollingAndClearLock() {
        releaseRefreshLock()
        refreshStatus = nil
    }

    private static func instructionsAreEmpty(_ instructions: String) -> Bool {
        instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func recordEngagement(_ post: Post, kind: EngagementKind) {
        guard isSignedIn, let userID = feedSourcesUserID else { return }
        let event = EngagementCapture.event(for: post, kind: kind)
        engagementSnapshot.events.append(event)
        engagementSnapshot.events = Array(engagementSnapshot.events.suffix(EngagementLimits.maxEvents))

        if kind == .dismiss {
            muteLeads(from: post)
            persistEngagement()
            let session = settingsGeneration
            let auth = authGeneration
            leadTaskBox.add(Task { [weak self] in
                await self?.muteDiscoveredLeads(
                    from: post,
                    session: session,
                    auth: auth,
                    userID: userID
                )
            })
            return
        }

        persistEngagement()
        guard kind.isPositive else { return }

        let session = settingsGeneration
        let auth = authGeneration
        let weight = kind.weight ?? 0
        leadTaskBox.add(Task { [weak self] in
            await self?.extractAndBufferLeads(
                from: post,
                weight: weight,
                session: session,
                auth: auth,
                userID: userID
            )
        })
    }

    private func muteLeads(from post: Post) {
        leadLedger.dismissLeads(provenancePostID: post.id)
        let extracted = LeadExtractor.leads(from: post, weight: 0)
        if extracted.isEmpty {
            // Still mute a synthetic lead keyed by the post URL so rediscovery of
            // the same target cannot revive it after a dismiss.
            if let repo = LeadExtractor.githubRepo(from: post.url) {
                leadLedger.dismiss(id: LeadExtractor.githubLeadID(ownerRepo: repo))
            } else if let channel = LeadExtractor.youtubeChannel(from: post.url) {
                if let id = LeadExtractor.youtubeLeadID(channel: channel) {
                    leadLedger.dismiss(id: id)
                }
            }
        }
        for lead in extracted {
            leadLedger.dismiss(id: lead.id, seed: lead)
        }
        syncLeadsIntoSnapshot()
    }

    private func muteDiscoveredLeads(
        from post: Post,
        session: Int,
        auth: Int,
        userID: String
    ) async {
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        var html: String?
        if shouldFetchPageHTML(for: post.url) {
            html = try? await leadFetcher.fetchHTML(from: post.url)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(fromHTML: html)
        let extracted = LeadExtractor.leads(from: post, html: html, pageURL: post.url, weight: 0)
        for lead in extracted {
            leadLedger.dismiss(id: lead.id, seed: lead)
        }
        persistEngagement()
    }

    private func extractAndBufferLeads(
        from post: Post,
        weight: Double,
        session: Int,
        auth: Int,
        userID: String
    ) async {
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }

        var html: String?
        if shouldFetchPageHTML(for: post.url) {
            html = try? await leadFetcher.fetchHTML(from: post.url)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }

        if html == nil, let videoID = MediaClassifier.youtubeVideoID(from: post),
           let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") {
            html = try? await leadFetcher.fetchHTML(from: watchURL)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(fromHTML: html)

        let extracted = LeadExtractor.leads(
            from: post,
            html: html,
            pageURL: post.url,
            weight: weight
        )
        var upserted: [ExpansionLead] = []
        for lead in extracted {
            if leadLedger.isDismissed(lead.id) {
                continue
            }
            if let stored = leadLedger.upsert(lead), stored.isActive {
                upserted.append(stored)
            }
        }
        syncLeadsIntoSnapshot()
        persistEngagement()

        await fetchAndEnqueue(
            leads: LeadFetchScheduler.dueLeads(from: leadLedger).filter { due in
                upserted.contains(where: { $0.id == due.id })
            },
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func linkYouTubeAliases(fromHTML html: String?) {
        guard let html else { return }
        let identity = LeadExtractor.youtubeIdentity(fromHTML: html)
        if let handle = identity.handle, let channelID = identity.channelID {
            leadLedger.linkYouTube(handle: handle, channelID: channelID)
        }
    }

    private func shouldFetchPageHTML(for url: URL) -> Bool {
        guard WebURL.httpURL(from: url) != nil else { return false }
        if LeadExtractor.githubRepo(from: url) != nil { return false }
        if MediaClassifier.youtubeVideoID(from: url) != nil { return true }
        if LeadExtractor.youtubeChannel(from: url) != nil { return false }
        return true
    }

    private func bufferExpansionLeadPostsInBackground(session: Int, auth: Int, userID: String?) async {
        guard let userID, isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        await fetchAndEnqueue(
            leads: LeadFetchScheduler.dueLeads(from: leadLedger),
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func fetchAndEnqueue(
        leads: [ExpansionLead],
        session: Int,
        auth: Int,
        userID: String
    ) async {
        for lead in leads {
            if Task.isCancelled { return }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard leadLedger.shouldFetch(lead) else { continue }
            if lead.kind == .youtubeChannel,
               let handle = LeadExtractor.normalizedYouTubeChannel(lead.value),
               handle.hasPrefix("@"),
               let channelID = try? await leadFetcher.canonicalYouTubeChannelID(for: handle) {
                leadLedger.linkYouTube(handle: handle, channelID: channelID)
            }
            let fetchedAt = Date()
            leadLedger.markFetched(id: lead.id, at: fetchedAt)
            let canonicalID = leadLedger.canonicalLeadID(for: lead)
            if canonicalID != lead.id {
                leadLedger.markFetched(id: canonicalID, at: fetchedAt)
            }
            persistEngagement()
            let candidates: [CandidatePost]
            do {
                candidates = try await leadFetcher.fetchCandidates(for: lead, limit: 8)
            } catch {
                continue
            }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard !leadLedger.isDismissed(lead.id) else { continue }

            let kept: [Post]
            do {
                kept = try await LeadFilterGate.curatedPosts(
                    from: candidates,
                    lead: lead,
                    instructions: currentCurationInstructions(),
                    visible: posts,
                    localPosts: localPosts,
                    pendingPosts: pendingPosts,
                    engine: leadRelevanceFilter
                )
            } catch {
                continue
            }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard !kept.isEmpty else { continue }
            pendingPosts = PendingFeedQueue.enqueue(
                incoming: kept.filter { !dismissedPostIDs.contains($0.id) },
                visible: posts,
                existingPending: pendingPosts
            )
        }
    }

    private func loadEngagement(forUserID userID: String) {
        engagementSnapshot = settingsStore.engagementSnapshot(forUserID: userID)
        leadLedger = LeadLedger(
            leads: engagementSnapshot.leads,
            dismissedIDs: Set(engagementSnapshot.dismissedLeadIDs),
            youtubeChannelAliases: engagementSnapshot.youtubeChannelAliases
        )
        dismissedPostIDs = Set(engagementSnapshot.dismissedPostIDs)
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoRecordedPostIDs = []
        cardAppearElapsed = [:]
        videoPlayStartedElapsed = [:]
    }

    private func persistEngagement() {
        guard let userID = feedSourcesUserID else { return }
        syncLeadsIntoSnapshot()
        engagementSnapshot.dismissedPostIDs = Array(dismissedPostIDs)
        try? settingsStore.saveEngagementSnapshot(engagementSnapshot, forUserID: userID)
    }

    private func syncLeadsIntoSnapshot() {
        engagementSnapshot.leads = leadLedger.leads
        engagementSnapshot.dismissedLeadIDs = Array(leadLedger.dismissedIDs)
        engagementSnapshot.youtubeChannelAliases = leadLedger.youtubeChannelAliases
    }

    private func clearEngagement() {
        engagementSnapshot = .empty
        leadLedger = LeadLedger()
        dismissedPostIDs = []
        cardAppearElapsed = [:]
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoPlayStartedElapsed = [:]
        videoRecordedPostIDs = []
    }

    private func configureAuthSession() async {
        let configuration = try? SiftAPIConfiguration.parse(baseURLString: settings.baseURLString)
        await authSession.configure(baseURL: configuration?.baseURL)
    }

    private func handleSessionInvalidated() async {
        applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
    }

    private func applySignedOutState(message: String?) {
        authGeneration += 1
        isSignedIn = false
        sessionMessage = message
        signInError = nil
        resetLoadedContent()
        feedState = .idle
    }

    private func reloadFeedSourcesForAuthenticatedUser() async {
        guard let userID = await authSession.currentUserID()?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !userID.isEmpty
        else {
            clearFeedSources()
            return
        }
        feedSourcesUserID = userID
        feedSources = settingsStore.feedSources(forUserID: userID)
        localPosts = settingsStore.localPosts(forUserID: userID)
        loadEngagement(forUserID: userID)
    }

    private func clearFeedSources() {
        feedSources = []
        feedSourcesUserID = nil
        localPosts = []
        clearEngagement()
    }

    private func resetLoadedContent() {
        pullRefreshTaskBox.cancel()
        leadTaskBox.cancel()
        cancelOnDeviceRefresh(clearStatus: true)
        cancelRefreshPollingAndClearLock()
        stopBackgroundRefreshLoop()
        backgroundCheckInFlight = false
        lastBackgroundCheckElapsed = nil
        clearFeedSources()
        localPosts = []
        posts = []
        pendingPosts = []
        nextCursor = nil
        feedFilter = .all
        feedPagingPaused = false
        instructions = nil
        instructionsDraft = ""
        refreshStatus = nil
        bannerError = nil
        instructionsStatus = nil
        feedState = .idle
        isLoadingMore = false
        isRefreshing = false
        safariURL = nil
        needsOnboarding = false
        isCheckingOnboarding = false
        onboardingDraft = ""
        onboardingError = nil
        isSavingOnboarding = false
        awaitingFirstCuration = false
        clearEngagement()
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

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        if case .transport(let message) = error as? SiftAPIError {
            let lowered = message.lowercased()
            if lowered.contains("cancelled") || lowered.contains("canceled") || lowered.contains("-999") {
                return true
            }
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == URLError.cancelled.rawValue
    }

    private func isSessionExpired(_ error: Error) -> Bool {
        if let error = error as? SiftAPIError {
            switch error {
            case .sessionExpired:
                return true
            default:
                return false
            }
        }
        return false
    }
}

private final class LeadWorkTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.lock()
        tasks.removeAll { $0.isCancelled }
        tasks.append(task)
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        lock.unlock()
    }
}

private final class RefreshPollTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(with task: Task<Void, Never>) {
        lock.lock()
        self.task?.cancel()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        task?.cancel()
        task = nil
        lock.unlock()
    }
}

private struct RefreshFeedSnapshot: Equatable {
    var postIDs: Set<String>

    init(posts: [Post]) {
        postIDs = Set(posts.map(\.id))
    }

    func containsNewPosts(in posts: [Post]) -> Bool {
        posts.contains(where: { !postIDs.contains($0.id) })
    }
}
