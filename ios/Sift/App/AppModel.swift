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
    var posts: [Post] = [] {
        didSet { recomputeVisiblePosts() }
    }
    /// Newly arrived posts held off the visible timeline until the user taps the pill.
    var pendingPosts: [Post] = [] {
        didSet { refreshDismissalCanonicalKeyCache() }
    }
    var nextCursor: String?
    /// True after `loadFeed(reset: false)` has appended at least one later page.
    var hasLoadedAdditionalFeedPages = false
    /// Backend post IDs loaded during the current pagination session, including later dismissals.
    var loadedBackendPostIDs: Set<String> = []
    /// Canonical URLs for backend posts loaded during the current pagination session.
    var loadedBackendCanonicalKeys: Set<String> = []
    var feedFilter: FeedFilter = .all {
        didSet { recomputeVisiblePosts() }
    }
    /// Cached feed rows for the active source filter, excluding dismissed posts.
    /// Recomputed only when `posts`, `feedFilter`, or dismissal state changes.
    var visiblePosts: [Post] = []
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
    /// User-facing X source status. Never contains token material.
    var xSourceNotice: String?
    var xBearerTokenConfigured = false
    var xRefreshCadence: XRefreshCadence = .default
    var xSpendSettings: XSpendSettings = .default
    var xTodayPostReadCount = 0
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

    let settingsStore: SettingsStore
    let secrets: SecretStore
    private let session: URLSession
    let authSession: AuthSessionManager
    let injectedFeedSourceFetcher: (any FeedSourceFetching)?
    let xFetchStateStore: any XFetchStateStoring
    let youtubeHandleChannelIDStore: any YouTubeHandleChannelIDStoring
    let xFetchPersistenceGate = XFetchPersistenceGate()
    let sourceSession: URLSession?
    let wallClockNow: @Sendable () -> Date
    var cachedOnDeviceFetcher: FeedSourceFetcher?
    var cachedOnDeviceFetcherUserID: String?
    var lastKnownUserID: String?
    let decisionEngine: any PostDecisionEngine
    let leadFetcher: any ExpansionLeadFetching
    let leadRelevanceFilter: any PostDecisionEngine
    let refreshPollInterval: TimeInterval
    let refreshSafetyTimeout: TimeInterval
    let refreshClock: any RefreshClock
    /// Active-session silent refresh cadence. Default is 7 minutes.
    let backgroundRefreshInterval: TimeInterval
    var settingsGeneration = 0
    /// Bumped on sign-in, sign-out, and account switch so in-flight background
    /// checks cannot enqueue a previous user's posts.
    var authGeneration = 0
    var feedGeneration = 0
    /// Bumped only on clear/reset/sign-out. Progressive refresh merges must not
    /// invalidate in-flight background lead fetches.
    var feedResetGeneration = 0
    var feedSourcesUserID: String?
    var refreshPollGeneration = 0
    var refreshLockGeneration = 0
    var refreshRequestInFlight = false
    var backgroundCheckInFlight = false
    var backgroundRefreshLoopGeneration = 0
    var isSceneActive = false
    var lastBackgroundCheckElapsed: TimeInterval?
    /// Held off the main actor so `deinit` can cancel polling on Swift toolchains
    /// that do not support `isolated deinit`.
    nonisolated let refreshPollTaskBox = RefreshPollTaskBox()
    nonisolated let onDeviceRefreshTaskBox = RefreshPollTaskBox()
    nonisolated let pullRefreshTaskBox = RefreshPollTaskBox()
    nonisolated let backgroundRefreshTaskBox = RefreshPollTaskBox()
    nonisolated let feedReloadTaskBox = FeedReloadTaskBox()
    nonisolated let leadTaskBox = LeadWorkTaskBox()
    nonisolated let pageLeadFetchCoordinator = PageLeadFetchCoordinator()
    var refreshSnapshot: RefreshFeedSnapshot?
    var localPosts: [Post] = [] {
        didSet { refreshDismissalCanonicalKeyCache() }
    }
    var engagementSnapshot = EngagementSnapshot.empty
    var leadLedger = LeadLedger()
    var dismissedPostIDs: Set<String> = [] {
        didSet { recomputeVisiblePosts() }
    }
    /// Canonical URL keys for dismissed posts, kept in insertion order for FIFO eviction.
    var dismissedCanonicalURLs: Set<String> = [] {
        didSet { recomputeVisiblePosts() }
    }
    /// Canonical dismissal keys for currently loaded posts, keyed by `post.id`.
    /// Entries store `post.url` so a reused ID with a new URL cannot return a stale key.
    @ObservationIgnored
    var dismissalCanonicalKeyCache: [String: CachedDismissalCanonicalKey] = [:]
    var dismissedCanonicalURLOrder: [String] = []
    var schedulerPreset: SchedulerPreset = .default
    var cardAppearElapsed: [String: TimeInterval] = [:]
    var dwellRecordedPostIDs: Set<String> = []
    var lightboxRecordedPostIDs: Set<String> = []
    var videoPlayStartedElapsed: [String: TimeInterval] = [:]
    var videoRecordedPostIDs: Set<String> = []

    init(
        settingsStore: SettingsStore? = nil,
        secrets: SecretStore = KeychainSecretStore(),
        session: URLSession = .shared,
        refreshPollInterval: TimeInterval = 5,
        refreshSafetyTimeout: TimeInterval = 90,
        refreshClock: any RefreshClock = SystemRefreshClock(),
        backgroundRefreshInterval: TimeInterval = 420,
        feedSourceFetcher: (any FeedSourceFetching)? = nil,
        xFetchStateStore: any XFetchStateStoring = UserDefaultsXFetchStateStore(),
        youtubeHandleChannelIDStore: any YouTubeHandleChannelIDStoring = UserDefaultsYouTubeHandleChannelIDStore(),
        sourceSession: URLSession? = nil,
        wallClockNow: @escaping @Sendable () -> Date = { Date() },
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
        self.injectedFeedSourceFetcher = feedSourceFetcher
        self.xFetchStateStore = xFetchStateStore
        self.youtubeHandleChannelIDStore = youtubeHandleChannelIDStore
        self.sourceSession = sourceSession
        self.wallClockNow = wallClockNow
        self.lastKnownUserID = try? secrets.string(for: AuthSessionManager.userIDAccount)
        self.decisionEngine = decisionEngine
        self.leadFetcher = leadFetcher ?? ExpansionLeadFetcher(
            session: session,
            handleChannelIDStore: youtubeHandleChannelIDStore
        )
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
        feedReloadTaskBox.cancel()
        leadTaskBox.cancel()
        pageLeadFetchCoordinator.cancelAll()
    }

    var hasBackendURL: Bool { settings.isConfigured }

    var isConfigured: Bool { hasBackendURL && isSignedIn }

    /// Covers both the in-flight `POST /v1/refresh` and the post-refresh feed polling window.
    var isRefreshLocked: Bool { isRefreshing }

    /// Top orange warning shown on the feed. Currently the X source notice.
    var feedTopWarningBanner: String? {
        FeedWarningBanner.topMessage(xSourceNotice: xSourceNotice)
    }

    /// Bottom-bar copy: transient errors stay visible, then the in-flight refresh label.
    /// Hidden when the same message is already on the top warning banner.
    var bottomBarText: String? {
        FeedWarningBanner.footerMessage(
            bannerError: bannerError,
            refreshStatus: refreshStatus,
            topBanner: feedTopWarningBanner
        )
    }

    func makeClient() throws -> SiftAPIClient {
        let configuration = try SiftAPIConfiguration.parse(baseURLString: settings.baseURLString)
        return SiftAPIClient(configuration: configuration, tokenProvider: authSession, session: session)
    }

    func currentCurationInstructions() -> String {
        instructions?.instructions ?? ""
    }

    func isCurrentBackgroundSession(settings: Int, auth: Int, userID: String?) -> Bool {
        settings == settingsGeneration
            && auth == authGeneration
            && userID == feedSourcesUserID
            && isSignedIn
    }

    func isCurrentAuthenticatedLoad(settings: Int, auth: Int, signedIn: Bool) -> Bool {
        settings == settingsGeneration
            && auth == authGeneration
            && signedIn == isSignedIn
            && isSignedIn
    }

    func isCurrentFeedLoad(settings: Int, auth: Int, signedIn: Bool, feedToken: Int) -> Bool {
        isCurrentAuthenticatedLoad(settings: settings, auth: auth, signedIn: signedIn)
            && feedToken == feedGeneration
    }

    var hasActiveFeedReloadTask: Bool { feedReloadTaskBox.isActive }

    static func instructionsAreEmpty(_ instructions: String) -> Bool {
        instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func resetLoadedContent() {
        pullRefreshTaskBox.cancel()
        feedReloadTaskBox.cancel()
        leadTaskBox.cancel()
        pageLeadFetchCoordinator.cancelAll()
        cancelOnDeviceRefresh(clearStatus: true)
        cancelRefreshPollingAndClearLock()
        stopBackgroundRefreshLoop()
        clearPersistedHTTPValidators()
        // Wiping loaded feed state must drop any in-flight page write. Callers
        // that immediately reload capture the bumped token in `loadFeed(reset:)`.
        feedGeneration += 1
        feedResetGeneration += 1
        backgroundCheckInFlight = false
        lastBackgroundCheckElapsed = nil
        clearFeedSources()
        localPosts = []
        posts = []
        pendingPosts = []
        nextCursor = nil
        clearLoadedBackendPaginationSession()
        feedFilter = .all
        feedPagingPaused = false
        instructions = nil
        instructionsDraft = ""
        refreshStatus = nil
        bannerError = nil
        xSourceNotice = nil
        xBearerTokenConfigured = false
        xRefreshCadence = .default
        xSpendSettings = .default
        xTodayPostReadCount = 0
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
        dismissalCanonicalKeyCache = [:]
        visiblePosts = []
    }

    func isCancellation(_ error: Error) -> Bool {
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

    func isSessionExpired(_ error: Error) -> Bool {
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

final class LeadWorkTaskBox: @unchecked Sendable {
    /// Bound so rapid engagement cannot pile up unbounded unstructured tasks.
    static let maxPending = 16

    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var draining: [UUID: Task<Void, Never>] = [:]
    private var order: [UUID] = []
    /// IDs whose tasks finished before `add` stored the handle.
    private var finishedIDs: Set<UUID> = []
    /// IDs rejected before storage so completion does not leak into `finishedIDs`.
    private var rejectedIDs: Set<UUID> = []

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tasks.count + draining.count
    }

    func add(_ operation: @escaping @Sendable () async -> Void) {
        let id = UUID()
        let task = Task { [weak self] in
            await operation()
            self?.remove(id)
        }
        lock.lock()
        if finishedIDs.remove(id) != nil {
            lock.unlock()
            task.cancel()
            return
        }
        var overflow: Task<Void, Never>?
        if tasks.count >= Self.maxPending, let oldest = order.first {
            order.removeFirst()
            if let evicted = tasks.removeValue(forKey: oldest) {
                draining[oldest] = evicted
                overflow = evicted
            }
        }
        if draining.count > Self.maxPending {
            rejectedIDs.insert(id)
            lock.unlock()
            overflow?.cancel()
            task.cancel()
            return
        }
        tasks[id] = task
        order.append(id)
        lock.unlock()
        overflow?.cancel()
    }

    func cancel() {
        lock.lock()
        let running = Array(tasks.values) + Array(draining.values)
        tasks.removeAll()
        draining.removeAll()
        order.removeAll()
        finishedIDs.removeAll()
        rejectedIDs.removeAll()
        lock.unlock()
        running.forEach { $0.cancel() }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        if tasks.removeValue(forKey: id) != nil {
            order.removeAll { $0 == id }
        } else if draining.removeValue(forKey: id) != nil {
            // Cancelled overflow finished draining.
        } else if rejectedIDs.remove(id) == nil {
            finishedIDs.insert(id)
        }
        lock.unlock()
    }
}

final class RefreshPollTaskBox: @unchecked Sendable {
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

/// Stores the latest view-triggered feed reload so sign-out can cancel it.
final class FeedReloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var generation = 0

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return task != nil
    }

    func begin() -> Int {
        lock.lock()
        generation += 1
        let current = generation
        let previous = task
        task = nil
        lock.unlock()
        previous?.cancel()
        return current
    }

    func store(_ task: Task<Void, Never>, generation: Int) {
        lock.lock()
        guard self.generation == generation else {
            lock.unlock()
            task.cancel()
            return
        }
        self.task = task
        lock.unlock()
    }

    func clearIfCurrent(_ generation: Int) {
        lock.lock()
        if self.generation == generation {
            task = nil
        }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        generation += 1
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
    }
}

struct CachedDismissalCanonicalKey: Equatable {
    var url: URL
    var key: String?
}

struct RefreshFeedSnapshot: Equatable {
    var postIDs: Set<String>

    init(posts: [Post]) {
        postIDs = Set(posts.map(\.id))
    }

    func containsNewPosts(in posts: [Post]) -> Bool {
        posts.contains(where: { !postIDs.contains($0.id) })
    }
}

/// Keeps the feed warning banner and footer from showing the same message twice.
enum FeedWarningBanner {
    static func topMessage(xSourceNotice: String?) -> String? {
        guard let xSourceNotice else { return nil }
        let trimmed = xSourceNotice.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : xSourceNotice
    }

    static func footerMessage(
        bannerError: String?,
        refreshStatus: String?,
        topBanner: String?
    ) -> String? {
        let footer = bannerError ?? refreshStatus
        guard let footer else { return nil }
        if let topBanner, footer == topBanner {
            return nil
        }
        return footer
    }
}
