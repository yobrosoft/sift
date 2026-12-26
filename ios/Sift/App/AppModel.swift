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

@MainActor
@Observable
final class AppModel {
    var settings: AppSettings
    var posts: [Post] = []
    var nextCursor: String?
    var feedState: LoadState = .idle
    var isLoadingMore = false
    var instructions: InstructionsDocument?
    var instructionsDraft = ""
    var triggerRefreshOnSave = false
    var instructionsState: LoadState = .idle
    var instructionsStatus: String?
    var refreshStatus: String?
    var bannerError: String?
    var isRefreshing = false
    var cooldown = CooldownSnapshot.default
    var now = Date()
    var showSettings = false
    var showInstructions = false
    var safariURL: URL?
    var isSignedIn = false
    var isSigningIn = false
    var isRestoringSession = false
    var signInError: String?
    var sessionMessage: String?

    private let settingsStore: SettingsStore
    private let secrets: SecretStore
    private let session: URLSession
    private let authSession: AuthSessionManager
    private var clockTask: Task<Void, Never>?
    private var settingsGeneration = 0
    private var feedGeneration = 0
    private var cooldownWasActive = false

    init(
        settingsStore: SettingsStore? = nil,
        secrets: SecretStore = KeychainSecretStore(),
        session: URLSession = .shared
    ) {
        self.secrets = secrets
        self.settingsStore = settingsStore ?? SettingsStore(
            secrets: secrets,
            persistence: UserDefaultsSettingsPersistence()
        )
        self.session = session
        self.settings = (try? self.settingsStore.load()) ?? AppSettings()
        self.authSession = AuthSessionManager(secrets: secrets, session: session)
        startClock()
        Task { await self.configureAuthSession() }
    }

    var hasBackendURL: Bool { settings.isConfigured }

    var isConfigured: Bool { hasBackendURL && isSignedIn }

    var remainingCooldownSeconds: Int {
        RefreshCooldown.remainingSeconds(from: cooldown, now: now)
    }

    var isCoolingDown: Bool { remainingCooldownSeconds > 0 }

    var cooldownLabel: String? {
        let remaining = remainingCooldownSeconds
        guard remaining > 0 else { return nil }
        let minutes = remaining / 60
        let seconds = remaining % 60
        if minutes > 0 {
            return String(format: "Refresh in %d:%02d", minutes, seconds)
        }
        return "Refresh in \(seconds)s"
    }

    /// Bottom-bar copy: transient errors stay visible during cooldown, the live
    /// countdown wins over success text, and leftover status is last.
    var bottomBarText: String? {
        bannerError ?? cooldownLabel ?? refreshStatus
    }

    var hasUnsavedInstructionsEdits: Bool {
        instructionsDraft != (instructions?.instructions ?? "")
    }

    func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.now = Date()
                self.clearExpiredCooldownStatus()
            }
        }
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
    }

    func saveSettings(baseURLString: String) async throws {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            _ = try SiftAPIConfiguration.parse(baseURLString: trimmed)
        }
        let previous = settings.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlChanged = previous != trimmed
        if urlChanged {
            await configureAuthSession()
            await authSession.logout()
            applySignedOutState(message: nil)
        }
        try settingsStore.save(AppSettings(baseURLString: trimmed))
        settings = try settingsStore.load()
        settingsGeneration += 1
        feedGeneration += 1
        resetLoadedContent()
        await configureAuthSession()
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
            isSignedIn = true
            sessionMessage = nil
            await loadAuthenticatedContent()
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
        showInstructions = false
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
        await loadAuthenticatedContent()
    }

    func loadFeed(reset: Bool) async {
        guard isConfigured else {
            feedState = .idle
            posts = []
            nextCursor = nil
            return
        }

        let session = settingsGeneration
        let feedToken: Int
        if reset {
            feedGeneration += 1
            feedToken = feedGeneration
            feedState = .loading
            isLoadingMore = false
        } else {
            guard nextCursor != nil, !isLoadingMore, feedState != .loading else { return }
            feedToken = feedGeneration
            isLoadingMore = true
        }

        do {
            let client = try makeClient()
            let page = try await client.fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: reset ? nil : nextCursor
            )
            guard session == settingsGeneration, feedToken == feedGeneration else { return }
            if reset {
                posts = page.posts
            } else {
                let existing = Set(posts.map(\.id))
                posts.append(contentsOf: page.posts.filter { !existing.contains($0.id) })
            }
            nextCursor = page.nextCursor
            feedState = .loaded
            bannerError = nil
        } catch {
            guard session == settingsGeneration, feedToken == feedGeneration else { return }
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
        if feedToken == feedGeneration {
            isLoadingMore = false
        }
    }

    func loadMoreIfNeeded(current post: Post) async {
        guard post.id == posts.last?.id else { return }
        await loadFeed(reset: false)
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
            applyCooldown(document.cooldown)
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
            applyCooldown(saved.cooldown)
            instructionsState = .loaded

            if triggerRefreshOnSave {
                if let refresh = saved.refresh {
                    instructionsStatus = refresh.userFacingMessage
                    applyCooldown(refresh.cooldown.merging(saved.cooldown))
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

    func requestRefresh() async {
        guard isConfigured else {
            bannerError = SiftAPIError.notConfigured.localizedDescription
            showSettings = true
            return
        }
        if isCoolingDown {
            return
        }

        let session = settingsGeneration
        isRefreshing = true
        refreshStatus = nil
        bannerError = nil
        defer {
            if session == settingsGeneration {
                isRefreshing = false
            }
        }

        do {
            let response = try await makeClient().refresh()
            guard session == settingsGeneration else { return }
            applyCooldown(response.cooldown)
            if cooldownLabel == nil {
                refreshStatus = "Refresh requested."
            }
            await loadFeed(reset: true)
        } catch let error as SiftAPIError {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            if case .cooldown(let snapshot, let message) = error {
                applyCooldown(snapshot)
                if cooldownLabel == nil {
                    bannerError = message
                }
            } else {
                bannerError = error.localizedDescription
            }
        } catch {
            guard session == settingsGeneration else { return }
            bannerError = error.localizedDescription
        }
    }

    func applyCooldown(_ snapshot: CooldownSnapshot) {
        var merged = snapshot
        if merged.lastRefreshRequestedAt == nil {
            merged.lastRefreshRequestedAt = cooldown.lastRefreshRequestedAt
        }
        if merged.cooldownSeconds == nil {
            merged.cooldownSeconds = cooldown.cooldownSeconds
        }
        cooldown = RefreshCooldown.anchored(merged, now: Date())
        now = Date()
        clearExpiredCooldownStatus()
    }

    func clearExpiredCooldownStatus() {
        if remainingCooldownSeconds > 0 {
            cooldownWasActive = true
            return
        }
        if let refreshStatus, refreshStatus.hasPrefix("Refresh in ") {
            self.refreshStatus = nil
        } else if cooldownWasActive, refreshStatus == "Refresh requested." {
            self.refreshStatus = nil
        }
        cooldownWasActive = false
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
        isSignedIn = true
        sessionMessage = nil
        signInError = nil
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
            isSignedIn = true
            sessionMessage = nil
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
        async let feed: Void = loadFeed(reset: true)
        async let instructions: Void = loadInstructions()
        _ = await (feed, instructions)
    }

    private func configureAuthSession() async {
        let configuration = try? SiftAPIConfiguration.parse(baseURLString: settings.baseURLString)
        await authSession.configure(baseURL: configuration?.baseURL)
    }

    private func handleSessionInvalidated() async {
        applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
    }

    private func applySignedOutState(message: String?) {
        isSignedIn = false
        sessionMessage = message
        signInError = nil
        resetLoadedContent()
        feedState = .idle
    }

    private func resetLoadedContent() {
        posts = []
        nextCursor = nil
        instructions = nil
        instructionsDraft = ""
        cooldown = .default
        cooldownWasActive = false
        refreshStatus = nil
        bannerError = nil
        instructionsStatus = nil
        feedState = .idle
        isLoadingMore = false
        isRefreshing = false
        safariURL = nil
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

private extension CooldownSnapshot {
    func merging(_ other: CooldownSnapshot) -> CooldownSnapshot {
        CooldownSnapshot(
            retryAt: retryAt ?? other.retryAt,
            cooldownSeconds: cooldownSeconds ?? other.cooldownSeconds,
            retryAfterSeconds: retryAfterSeconds ?? other.retryAfterSeconds,
            lastRefreshRequestedAt: lastRefreshRequestedAt ?? other.lastRefreshRequestedAt
        )
    }
}
