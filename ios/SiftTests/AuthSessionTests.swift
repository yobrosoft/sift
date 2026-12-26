import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class AuthSessionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testAppleSignInStoresRefreshTokenInKeychainAndAccessTokenInMemory() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/apple")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
            XCTAssertEqual(object?["identity_token"] as? String, "apple-identity-token")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.tokenJSON(access: "access-1", refresh: "refresh-1").utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)

        let session = try await manager.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertEqual(session.accessToken, "access-1")
        XCTAssertEqual(session.userId, "joel")
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-1")
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.userIDAccount), "joel")
        let hasValidAccessToken = await manager.hasValidAccessToken()
        let currentAccessToken = try await manager.currentAccessToken()
        XCTAssertTrue(hasValidAccessToken)
        XCTAssertEqual(currentAccessToken, "access-1")
        XCTAssertNil(try secrets.string(for: "sift.accessToken"))
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/apple"), 1)
    }

    func testColdStartRefreshRotatesRefreshToken() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/refresh")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
            XCTAssertEqual(object?["refresh_token"] as? String, "refresh-1")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.tokenJSON(access: "access-2", refresh: "refresh-2").utf8)
            )
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertFalse(hasValidAccessToken)

        let session = try await manager.restoreSession()
        XCTAssertEqual(session.accessToken, "access-2")
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-2")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/refresh"), 1)
    }

    func testConcurrentUnauthorizedResponsesShareOneRefresh() async throws {
        let staleHold = DispatchSemaphore(value: 0)
        let staleStarted = expectation(description: "all stale feed requests started")
        staleStarted.expectedFulfillmentCount = 8
        let lock = NSLock()
        var refreshCalls = 0

        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed",
               request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1" {
                staleStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/refresh" {
                lock.lock()
                refreshCalls += 1
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.tokenJSON(access: "access-2", refresh: "refresh-2").utf8)
                )
            }

            let authorization = request.value(forHTTPHeaderField: "Authorization")
            if authorization == "Bearer access-1" {
                return .init(
                    status: 401,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"unauthorized"}"#.utf8),
                    hold: staleHold
                )
            }
            XCTAssertEqual(authorization, "Bearer access-2")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        await manager.adoptSessionForTesting(
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(900),
            userID: "joel"
        )

        let client = SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: URL(string: "https://sift.test")!),
            tokenProvider: manager,
            session: MockURLProtocol.makeSession()
        )

        let tasks = (0..<8).map { _ in
            Task { try await client.fetchFeed() }
        }
        await fulfillment(of: [staleStarted], timeout: 2)
        for _ in 0..<8 {
            staleHold.signal()
        }

        for task in tasks {
            let page = try await task.value
            XCTAssertTrue(page.posts.isEmpty)
        }

        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/refresh"), 1)
        let refreshBody = MockURLProtocol.requests(path: "/v1/auth/refresh").first?.body ?? Data()
        let refreshObject = try JSONSerialization.jsonObject(with: refreshBody) as? [String: Any]
        XCTAssertEqual(refreshObject?["refresh_token"] as? String, "refresh-1")
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-2")

        let reused = try await manager.refreshIfNeeded(failedAccessToken: "access-1")
        XCTAssertEqual(reused, "access-2")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/refresh"), 1)
        XCTAssertEqual(refreshCalls, 1)
    }

    func testAuthenticatedRequestRetriesOnlyOnceAfterRefresh() async throws {
        let lock = NSLock()
        var feedCalls = 0
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/refresh" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.tokenJSON(access: "access-2", refresh: "refresh-2").utf8)
                )
            }
            lock.lock()
            feedCalls += 1
            lock.unlock()
            return .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"unauthorized"}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        await manager.adoptSessionForTesting(
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(900),
            userID: "joel"
        )
        let client = SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: URL(string: "https://sift.test")!),
            tokenProvider: manager,
            session: MockURLProtocol.makeSession()
        )

        do {
            _ = try await client.fetchFeed()
            XCTFail("expected unauthorized")
        } catch let error as SiftAPIError {
            XCTAssertEqual(error, .unauthorized)
        }

        XCTAssertEqual(feedCalls, 2)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/refresh"), 1)
    }

    func testRefreshUnauthorizedClearsKeychainAndMemory() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/refresh")
            return .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"unauthorized"}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        try secrets.set("joel", for: AuthSessionManager.userIDAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        await manager.adoptSessionForTesting(
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(-10),
            userID: "joel"
        )

        do {
            _ = try await manager.restoreSession()
            XCTFail("expected session expiration")
        } catch let error as SiftAPIError {
            XCTAssertEqual(error, .sessionExpired)
        }

        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertNil(try secrets.string(for: AuthSessionManager.userIDAccount))
        let hasRefreshToken = await manager.hasRefreshToken()
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertFalse(hasRefreshToken)
        XCTAssertFalse(hasValidAccessToken)
    }

    func testLogoutPostsRefreshTokenAndClearsLocalSession() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/logout")
            let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
            XCTAssertEqual(object?["refresh_token"] as? String, "refresh-1")
            return .init(status: 204, headers: [:], body: Data())
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        await manager.adoptSessionForTesting(
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(900),
            userID: "joel"
        )

        await manager.logout()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/logout"), 1)
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        let hasRefreshToken = await manager.hasRefreshToken()
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertFalse(hasRefreshToken)
        XCTAssertFalse(hasValidAccessToken)
    }

    func testLogoutClearsLocalSessionWhenNetworkFails() async throws {
        MockURLProtocol.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        await manager.adoptSessionForTesting(
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(900),
            userID: "joel"
        )

        await manager.logout()
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        let hasRefreshToken = await manager.hasRefreshToken()
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertFalse(hasRefreshToken)
        XCTAssertFalse(hasValidAccessToken)
    }

    func testLogoutDuringInFlightRefreshLeavesSessionCleared() async throws {
        let hold = DispatchSemaphore(value: 0)
        let refreshStarted = expectation(description: "refresh started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/auth/refresh" {
                refreshStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/refresh" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.tokenJSON(access: "access-2", refresh: "refresh-2").utf8),
                    hold: hold
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 500, headers: [:], body: Data())
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)

        let refresh = Task { try await manager.restoreSession() }
        await fulfillment(of: [refreshStarted], timeout: 2)

        await manager.logout()
        hold.signal()
        _ = try? await refresh.value

        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertNil(try secrets.string(for: AuthSessionManager.userIDAccount))
        let hasRefreshToken = await manager.hasRefreshToken()
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertFalse(hasRefreshToken)
        XCTAssertFalse(hasValidAccessToken)
    }

    func testStaleRefreshUnauthorizedDoesNotClearFreshSignIn() async throws {
        let hold = DispatchSemaphore(value: 0)
        let refreshStarted = expectation(description: "stale refresh started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/auth/refresh" {
                refreshStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/refresh" {
                return .init(
                    status: 401,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"unauthorized"}"#.utf8),
                    hold: hold
                )
            }
            if request.url?.path == "/v1/auth/apple" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.tokenJSON(access: "access-new", refresh: "refresh-new").utf8)
                )
            }
            return .init(status: 500, headers: [:], body: Data())
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)

        let staleRefresh = Task { try await manager.restoreSession() }
        await fulfillment(of: [refreshStarted], timeout: 2)

        let signedIn = try await manager.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertEqual(signedIn.accessToken, "access-new")
        hold.signal()
        _ = try? await staleRefresh.value

        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-new")
        let currentAccessToken = try await manager.currentAccessToken()
        let hasValidAccessToken = await manager.hasValidAccessToken()
        XCTAssertEqual(currentAccessToken, "access-new")
        XCTAssertTrue(hasValidAccessToken)
    }

    func testTokensAreNeverWrittenToUserDefaults() async throws {
        let suite = "sift.auth.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.tokenJSON(access: "access-secret", refresh: "refresh-secret").utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let manager = AuthSessionManager(secrets: secrets, session: MockURLProtocol.makeSession())
        await manager.configure(baseURL: URL(string: "https://sift.test")!)
        _ = try await manager.signInWithApple(identityToken: "identity-secret")

        let dumped = defaults.dictionaryRepresentation().values.map { String(describing: $0) }.joined()
        XCTAssertFalse(dumped.contains("identity-secret"))
        XCTAssertFalse(dumped.contains("access-secret"))
        XCTAssertFalse(dumped.contains("refresh-secret"))
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-secret")
    }

    private static func tokenJSON(access: String, refresh: String) -> String {
        """
        {"access_token":"\(access)","token_type":"Bearer","expires_in":900,"refresh_token":"\(refresh)","user_id":"joel"}
        """
    }
}
