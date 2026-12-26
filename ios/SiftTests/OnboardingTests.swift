import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
final class OnboardingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testDefaultBackendURLResolvesWhenNoCustomURLSaved() throws {
        let suite = "sift.onboarding.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults))
        XCTAssertNil(defaults.string(forKey: UserDefaultsSettingsPersistence.baseURLKey))
        XCTAssertEqual(try store.load().baseURLString, "https://sift-api-151782966477.asia-southeast1.run.app")

        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: UserDefaultsSettingsPersistence(defaults: defaults)
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
        XCTAssertEqual(model.settings.baseURLString, SiftAPIConfiguration.defaultBaseURLString)
        XCTAssertTrue(model.hasBackendURL)
    }

    func testTrailingSlashChangeDoesNotClearSession() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                XCTFail("trailing-slash save should not log out")
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence()),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
        try await signIn(model, baseURLString: "https://sift.test")
        model.posts = []
        XCTAssertTrue(model.isSignedIn)

        try await model.saveSettings(baseURLString: "https://sift.test/")
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "test-refresh-token")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/logout"), 0)

        try await model.saveSettings(baseURLString: "  https://sift.test  ")
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "test-refresh-token")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/logout"), 0)
    }

    func testChangingHostStillLogsOutAndClearsSession() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                XCTAssertEqual(request.url?.host, "sift-a.test")
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence()),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
        try await signIn(model, baseURLString: "https://sift-a.test")
        XCTAssertTrue(model.isSignedIn)

        try await model.saveSettings(baseURLString: "https://sift-b.test/")
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertEqual(MockURLProtocol.requests(path: "/v1/auth/logout").first?.request.url?.host, "sift-a.test")

        let leaked = MockURLProtocol.recordedRequests.filter { $0.request.url?.host == "sift-b.test" }
        XCTAssertTrue(leaked.isEmpty)
    }

    func testEmptyInstructionsShowOnboardingAfterSignIn() async throws {
        stubAuthenticatedAPI(instructions: "   ")

        let model = makeModel()
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")

        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.needsOnboarding)
        XCTAssertFalse(model.isCheckingOnboarding)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 0)
    }

    func testWhitespaceOnlyInstructionsShowOnboardingOnBootstrap() async throws {
        stubAuthenticatedAPI(instructions: "\n\t  ", includeRefreshAuth: true)

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test")
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        await model.bootstrap()

        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.needsOnboarding)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 0)
    }

    func testNonEmptyInstructionsSkipOnboardingAndLoadFeed() async throws {
        stubAuthenticatedAPI(instructions: "Prefer primary sources.", includeRefreshAuth: true, feedID: "fresh")

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test")
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        await model.bootstrap()

        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(model.instructions?.instructions, "Prefer primary sources.")
    }

    func testTransientInstructionsFailureDoesNotForceOnboarding() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/refresh":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-2","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-2","user_id":"joel"}"#.utf8)
                )
            case "/v1/instructions":
                throw URLError(.notConnectedToInternet)
            case "/v1/feed":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "cached").utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test")
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        await model.bootstrap()

        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertEqual(model.posts.map(\.id), ["cached"])
        XCTAssertNotNil(model.bannerError)
        XCTAssertEqual(model.instructionsState, .failed(model.bannerError ?? ""))
    }

    func testOnboardingSavePutsInstructionsRefreshesAndOpensFeed() async throws {
        var savedInstructions = ""
        MockURLProtocol.setHandler { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/auth/apple"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case ("GET", "/v1/instructions"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case ("PUT", "/v1/instructions"):
                let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
                savedInstructions = object?["instructions"] as? String ?? ""
                XCTAssertEqual(savedInstructions, "Climate research and Swift.")
                XCTAssertEqual(object?["trigger_refresh"] as? Bool, false)
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"Climate research and Swift.","updated_at":"2026-12-26T02:20:00Z","last_refresh_requested_at":null}"#.utf8)
                )
            case ("POST", "/v1/refresh"):
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested","retry_after_seconds":20}"#.utf8)
                )
            case ("GET", "/v1/feed"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let model = makeModel()
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertTrue(model.needsOnboarding)

        model.onboardingDraft = "  Climate research and Swift.  "
        await model.saveOnboardingPreferences()

        XCTAssertEqual(savedInstructions, "Climate research and Swift.")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/instructions"), 2)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.awaitingFirstCuration)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertNil(model.bannerError)
    }

    func testOnboardingSaveStillOpensFeedWhenRefreshIsCoolingDown() async throws {
        try await assertOnboardingRefreshFailureOpensFeed(
            refreshStatus: 429,
            refreshBody: #"{"error":"refresh cooldown active","retry_after_seconds":90}"#
        )
        XCTAssertFalse(modelCoolingDown)
    }

    func testOnboardingSaveStillOpensFeedWhenRefreshWebhookIsUnconfigured() async throws {
        try await assertOnboardingRefreshFailureOpensFeed(
            refreshStatus: 503,
            refreshBody: #"{"error":"refresh webhook is not configured"}"#
        )
    }

    func testOnboardingSaveStillOpensFeedWhenRefreshNetworkFails() async throws {
        MockURLProtocol.setHandler { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/auth/apple"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case ("GET", "/v1/instructions"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case ("PUT", "/v1/instructions"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"Design systems.","updated_at":"2026-12-26T02:20:00Z","last_refresh_requested_at":null}"#.utf8)
                )
            case ("POST", "/v1/refresh"):
                throw URLError(.notConnectedToInternet)
            case ("GET", "/v1/feed"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let model = makeModel()
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")
        model.onboardingDraft = "Design systems."
        await model.saveOnboardingPreferences()

        XCTAssertFalse(model.needsOnboarding)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertFalse(model.awaitingFirstCuration)
        XCTAssertNotNil(model.bannerError)
    }

    func testCustomServerURLCanResetToDefaultFromSignedOutState() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 500, headers: [:], body: Data())
        }

        let model = makeModel()
        XCTAssertFalse(model.isUsingCustomServerURL)

        try await model.saveSettings(baseURLString: "https://sift.test")
        XCTAssertTrue(model.isUsingCustomServerURL)
        XCTAssertEqual(model.settings.baseURLString, "https://sift.test")

        model.signInError = "Could not reach the custom server."
        await model.resetServerURLToDefault()

        XCTAssertFalse(model.isUsingCustomServerURL)
        XCTAssertEqual(model.settings.baseURLString, SiftAPIConfiguration.defaultBaseURLString)
        XCTAssertNil(model.signInError)
        XCTAssertFalse(model.isSignedIn)
    }

    func testPullToRefreshRechecksInstructionsAfterInitialFetchFailure() async throws {
        var instructionsShouldFail = true
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/refresh":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-2","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-2","user_id":"joel"}"#.utf8)
                )
            case "/v1/instructions":
                if instructionsShouldFail {
                    throw URLError(.notConnectedToInternet)
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case "/v1/feed":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let model = AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test")
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        await model.bootstrap()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertNil(model.instructions)
        XCTAssertNotNil(model.bannerError)

        instructionsShouldFail = false
        await model.refreshFeedFromPull()

        XCTAssertTrue(model.needsOnboarding)
        XCTAssertEqual(model.instructions?.instructions, "")
    }

    func testSignOutResetsOnboardingSoNextSignInRechecksInstructions() async throws {
        var instructions = ""
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/apple":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case "/v1/auth/logout":
                return .init(status: 204, headers: [:], body: Data())
            case "/v1/instructions":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"\#(instructions)","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case "/v1/feed":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "fresh").utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let model = makeModel()
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertTrue(model.needsOnboarding)

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertEqual(model.onboardingDraft, "")

        instructions = "Already curated."
        await model.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
    }

    private var modelCoolingDown = false

    private func assertOnboardingRefreshFailureOpensFeed(refreshStatus: Int, refreshBody: String) async throws {
        MockURLProtocol.setHandler { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/auth/apple"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case ("GET", "/v1/instructions"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case ("PUT", "/v1/instructions"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"Local news.","updated_at":"2026-12-26T02:20:00Z","last_refresh_requested_at":null}"#.utf8)
                )
            case ("POST", "/v1/refresh"):
                return .init(
                    status: refreshStatus,
                    headers: ["Content-Type": "application/json"],
                    body: Data(refreshBody.utf8)
                )
            case ("GET", "/v1/feed"):
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }

        let model = makeModel()
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertTrue(model.needsOnboarding)

        model.onboardingDraft = "Local news."
        await model.saveOnboardingPreferences()

        XCTAssertFalse(model.needsOnboarding)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertEqual(model.feedState, .loaded)
        XCTAssertFalse(model.awaitingFirstCuration)
        XCTAssertFalse(model.isRefreshLocked)
        if refreshStatus == 429 {
            XCTAssertEqual(model.bannerError, "refresh cooldown active")
            XCTAssertEqual(model.bottomBarText, "refresh cooldown active")
        } else {
            XCTAssertEqual(model.bannerError, "refresh webhook is not configured")
        }
        modelCoolingDown = model.isRefreshLocked
    }

    private func stubAuthenticatedAPI(
        instructions: String,
        includeRefreshAuth: Bool = false,
        feedID: String? = nil
    ) {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/apple":
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case "/v1/auth/refresh" where includeRefreshAuth:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-2","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-2","user_id":"joel"}"#.utf8)
                )
            case "/v1/instructions":
                let escaped = instructions
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                    .replacingOccurrences(of: "\n", with: "\\n")
                    .replacingOccurrences(of: "\t", with: "\\t")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"\#(escaped)","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            case "/v1/feed":
                if let feedID {
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(Self.feedJSON(id: feedID).utf8)
                    )
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            default:
                return .init(status: 500, headers: [:], body: Data())
            }
        }
    }

    private func makeModel() -> AppModel {
        let secrets = InMemorySecretStore()
        return AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshClock: ControllableRefreshClock()
        )
    }

    private func signIn(_ model: AppModel, baseURLString: String) async throws {
        try await model.saveSettings(baseURLString: baseURLString)
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token"
        )
    }

    private static func feedJSON(id: String) -> String {
        """
        {
          "posts": [
            {
              "id": "\(id)",
              "platform": "web",
              "url": "https://example.com/\(id)",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "Summary",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": null
        }
        """
    }
}
