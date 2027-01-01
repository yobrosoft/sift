import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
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

        cacheUserIDForXCleanup()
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
        cacheUserIDForXCleanup()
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

    func loadAuthenticatedContent() async {
        isCheckingOnboarding = true
        let session = settingsGeneration
        let auth = authGeneration
        let signedIn = isSignedIn
        defer {
            if isCurrentAuthenticatedLoad(settings: session, auth: auth, signedIn: signedIn) {
                isCheckingOnboarding = false
            }
        }

        do {
            let document = try await makeClient().getInstructions()
            guard isCurrentAuthenticatedLoad(settings: session, auth: auth, signedIn: signedIn) else { return }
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
            guard isCurrentAuthenticatedLoad(settings: session, auth: auth, signedIn: signedIn) else { return }
            if isCancellation(error) || Task.isCancelled {
                return
            }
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

        guard isCurrentAuthenticatedLoad(settings: session, auth: auth, signedIn: signedIn) else { return }
        await loadFeed(reset: true, preserveBannerError: true)
        guard isCurrentAuthenticatedLoad(settings: session, auth: auth, signedIn: signedIn) else { return }
        startBackgroundRefreshLoopIfNeeded()
    }

    func configureAuthSession() async {
        let configuration = try? SiftAPIConfiguration.parse(baseURLString: settings.baseURLString)
        await authSession.configure(baseURL: configuration?.baseURL)
    }

    private func handleSessionInvalidated() async {
        applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
    }

    func applySignedOutState(message: String?) {
        cacheUserIDForXCleanup()
        let signedOutUserID = resolvedUserIDForXCleanup()
        flushPendingPersistence()
        authGeneration += 1
        feedGeneration += 1
        feedResetGeneration += 1
        isSignedIn = false
        sessionMessage = message
        signInError = nil
        clearXCredentialsAndState(forUserID: signedOutUserID)
        clearPersistedHTTPValidators()
        lastKnownUserID = nil
        resetLoadedContent()
        feedState = .idle
    }

    func cacheUserIDForXCleanup() {
        if let feedSourcesUserID, !feedSourcesUserID.isEmpty {
            lastKnownUserID = feedSourcesUserID
            return
        }
        if lastKnownUserID == nil || lastKnownUserID?.isEmpty == true {
            lastKnownUserID = (try? secrets.string(for: AuthSessionManager.userIDAccount))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func resolvedUserIDForXCleanup() -> String? {
        let candidates = [
            feedSourcesUserID,
            lastKnownUserID,
            try? secrets.string(for: AuthSessionManager.userIDAccount),
        ]
        for candidate in candidates {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private func reloadFeedSourcesForAuthenticatedUser() async {
        guard let userID = await authSession.currentUserID()?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !userID.isEmpty
        else {
            clearFeedSources()
            return
        }
        if cachedOnDeviceFetcherUserID != userID {
            invalidateCachedOnDeviceFetcher()
        }
        feedSourcesUserID = userID
        lastKnownUserID = userID
        xFetchPersistenceGate.activate(userID: userID)
        feedSources = settingsStore.feedSources(forUserID: userID)
        localPosts = settingsStore.localPosts(forUserID: userID)
        loadEngagement(forUserID: userID)
        reloadXCredentialState()
    }

    func clearFeedSources() {
        feedSources = []
        feedSourcesUserID = nil
        localPosts = []
        xBearerTokenConfigured = false
        xRefreshCadence = .default
        xSpendSettings = .default
        xTodayPostReadCount = 0
        xSourceNotice = nil
        clearEngagement()
    }
}
