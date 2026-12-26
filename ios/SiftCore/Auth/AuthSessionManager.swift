import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Holds the short-lived access JWT in memory and the rotating refresh token in Keychain.
/// Concurrent 401s share one in-flight `POST /v1/auth/refresh` so a refresh token is never submitted twice.
public actor AuthSessionManager: AccessTokenProviding {
    public static let refreshTokenAccount = "sift.refreshToken"
    public static let userIDAccount = "sift.userID"
    public static let expiryLeeway: TimeInterval = 30

    private let secrets: SecretStore
    private let session: URLSession
    private let now: @Sendable () -> Date
    private var baseURL: URL?
    private var accessToken: String?
    private var accessTokenExpiresAt: Date?
    private var userID: String?
    private var inFlightRefresh: Task<AuthSession, Error>?
    private var invalidationHandler: (@Sendable () async -> Void)?
    private var sessionGeneration: UInt64 = 0

    public init(
        secrets: SecretStore,
        session: URLSession = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secrets = secrets
        self.session = session
        self.now = now
        self.userID = try? secrets.string(for: Self.userIDAccount)
    }

    public func setInvalidationHandler(_ handler: (@Sendable () async -> Void)?) {
        invalidationHandler = handler
    }

    public func configure(baseURL: URL?) {
        if self.baseURL != baseURL {
            sessionGeneration += 1
            inFlightRefresh?.cancel()
            inFlightRefresh = nil
        }
        self.baseURL = baseURL
    }

    public func currentUserID() -> String? {
        userID
    }

    public func hasRefreshToken() -> Bool {
        let value = (try? secrets.string(for: Self.refreshTokenAccount)) ?? ""
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func hasValidAccessToken() -> Bool {
        guard let accessToken, !accessToken.isEmpty, let accessTokenExpiresAt else {
            return false
        }
        return accessTokenExpiresAt.timeIntervalSince(now()) > Self.expiryLeeway
    }

    public func signInWithApple(identityToken: String) async throws -> AuthSession {
        let trimmed = identityToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SiftAPIError.unauthorized
        }
        sessionGeneration += 1
        inFlightRefresh?.cancel()
        inFlightRefresh = nil
        let generation = sessionGeneration
        let client = try makeUnauthenticatedClient()
        let response = try await client.signInWithApple(identityToken: trimmed)
        try ensureCurrent(generation)
        return try persist(response, generation: generation)
    }

    public func restoreSession() async throws -> AuthSession {
        try await refreshSession(failedAccessToken: nil)
    }

    public func currentAccessToken() async throws -> String {
        if hasValidAccessToken(), let accessToken {
            return accessToken
        }
        return try await refreshSession(failedAccessToken: accessToken).accessToken
    }

    public func refreshIfNeeded(failedAccessToken: String?) async throws -> String {
        try await refreshSession(failedAccessToken: failedAccessToken).accessToken
    }

    public func logout() async {
        sessionGeneration += 1
        let refreshToken = (try? secrets.string(for: Self.refreshTokenAccount)) ?? ""
        let logoutBaseURL = baseURL
        clearLocalSession()
        guard !refreshToken.isEmpty, let logoutBaseURL else { return }
        let client = SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: logoutBaseURL),
            tokenProvider: nil,
            session: session
        )
        try? await client.logout(refreshToken: refreshToken)
    }

    public func clearLocalSession() {
        sessionGeneration += 1
        inFlightRefresh?.cancel()
        inFlightRefresh = nil
        accessToken = nil
        accessTokenExpiresAt = nil
        userID = nil
        try? secrets.remove(account: Self.refreshTokenAccount)
        try? secrets.remove(account: Self.userIDAccount)
        try? secrets.remove(account: SettingsStore.legacyAPIKeyAccount)
    }

    /// Installs an in-memory access token for unit tests. Production sign-in always persists through `persist`.
    public func adoptSessionForTesting(accessToken: String, expiresAt: Date, userID: String?) {
        self.accessToken = accessToken
        self.accessTokenExpiresAt = expiresAt
        if let userID, !userID.isEmpty {
            self.userID = userID
        }
    }

    private func refreshSession(failedAccessToken: String?) async throws -> AuthSession {
        if let current = currentSession(), let failedAccessToken, current.accessToken != failedAccessToken, !isExpired(current) {
            return current
        }
        if failedAccessToken == nil, let current = currentSession(), !isExpired(current) {
            return current
        }
        if let inFlightRefresh {
            return try await inFlightRefresh.value
        }

        let generation = sessionGeneration
        let task = Task { try await self.performRefresh(generation: generation) }
        inFlightRefresh = task
        do {
            let session = try await task.value
            if generation == sessionGeneration, inFlightRefresh == task {
                inFlightRefresh = nil
            }
            return session
        } catch {
            if generation == sessionGeneration, inFlightRefresh == task {
                inFlightRefresh = nil
            }
            throw error
        }
    }

    private func performRefresh(generation: UInt64) async throws -> AuthSession {
        try ensureCurrent(generation)
        guard let refreshToken = try secrets.string(for: Self.refreshTokenAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !refreshToken.isEmpty
        else {
            throw SiftAPIError.unauthorized
        }

        let client = try makeUnauthenticatedClient()
        do {
            let response = try await client.refreshSession(refreshToken: refreshToken)
            try ensureCurrent(generation)
            return try persist(response, generation: generation)
        } catch let error as SiftAPIError {
            if case .unauthorized = error {
                try ensureCurrent(generation)
                clearLocalSession()
                await invalidationHandler?()
                throw SiftAPIError.sessionExpired
            }
            try ensureCurrent(generation)
            throw error
        } catch {
            try ensureCurrent(generation)
            throw error
        }
    }

    private func persist(_ response: AuthTokenResponse, generation: UInt64) throws -> AuthSession {
        try ensureCurrent(generation)
        let refresh = response.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let access = response.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refresh.isEmpty, !access.isEmpty else {
            throw SiftAPIError.decoding("Could not decode the server response.")
        }

        try secrets.set(refresh, for: Self.refreshTokenAccount)
        if let userId = response.userId?.trimmingCharacters(in: .whitespacesAndNewlines), !userId.isEmpty {
            try secrets.set(userId, for: Self.userIDAccount)
            userID = userId
        }

        let ttl = TimeInterval(max(response.expiresIn, 0))
        accessToken = access
        accessTokenExpiresAt = now().addingTimeInterval(ttl)
        return AuthSession(accessToken: access, expiresAt: accessTokenExpiresAt ?? now(), userId: userID)
    }

    private func ensureCurrent(_ generation: UInt64) throws {
        if generation != sessionGeneration || Task.isCancelled {
            throw CancellationError()
        }
    }

    private func currentSession() -> AuthSession? {
        guard let accessToken, !accessToken.isEmpty, let accessTokenExpiresAt else {
            return nil
        }
        return AuthSession(accessToken: accessToken, expiresAt: accessTokenExpiresAt, userId: userID)
    }

    private func isExpired(_ session: AuthSession) -> Bool {
        session.expiresAt.timeIntervalSince(now()) <= Self.expiryLeeway
    }

    private func makeUnauthenticatedClient() throws -> SiftAPIClient {
        guard let baseURL else {
            throw SiftAPIError.notConfigured
        }
        return SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: baseURL),
            tokenProvider: nil,
            session: session
        )
    }
}
