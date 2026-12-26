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
        let client = try makeUnauthenticatedClient()
        let response = try await client.signInWithApple(identityToken: trimmed)
        return try persist(response)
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
        let refreshToken = (try? secrets.string(for: Self.refreshTokenAccount)) ?? ""
        if !refreshToken.isEmpty, baseURL != nil {
            if let client = try? makeUnauthenticatedClient() {
                try? await client.logout(refreshToken: refreshToken)
            }
        }
        clearLocalSession()
    }

    public func clearLocalSession() {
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

        let task = Task { try await self.performRefresh() }
        inFlightRefresh = task
        do {
            let session = try await task.value
            if inFlightRefresh == task {
                inFlightRefresh = nil
            }
            return session
        } catch {
            if inFlightRefresh == task {
                inFlightRefresh = nil
            }
            throw error
        }
    }

    private func performRefresh() async throws -> AuthSession {
        guard let refreshToken = try secrets.string(for: Self.refreshTokenAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !refreshToken.isEmpty
        else {
            throw SiftAPIError.unauthorized
        }

        let client = try makeUnauthenticatedClient()
        do {
            let response = try await client.refreshSession(refreshToken: refreshToken)
            return try persist(response)
        } catch let error as SiftAPIError {
            if case .unauthorized = error {
                clearLocalSession()
                await invalidationHandler?()
                throw SiftAPIError.sessionExpired
            }
            throw error
        }
    }

    private func persist(_ response: AuthTokenResponse) throws -> AuthSession {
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
