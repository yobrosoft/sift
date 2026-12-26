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
final class AppModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testAppleSignInTransitionsToSignedInAndLoadsFeed() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/apple":
                let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
                XCTAssertEqual(object?["identity_token"] as? String, "apple-identity-token")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
                )
            case "/v1/feed":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "fresh", summary: "fresh post").utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            }
        }

        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence()),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        await model.signInWithApple(identityToken: "apple-identity-token")

        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.isConfigured)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-1")
        XCTAssertNil(model.signInError)
    }

    func testColdStartRefreshLoadsFeedFromStoredRefreshToken() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/v1/auth/refresh":
                let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
                XCTAssertEqual(object?["refresh_token"] as? String, "refresh-1")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"access_token":"access-2","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-2","user_id":"joel"}"#.utf8)
                )
            case "/v1/feed":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-2")
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "fresh", summary: "fresh post").utf8)
                )
            default:
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            }
        }

        let secrets = InMemorySecretStore()
        try secrets.set("refresh-1", for: AuthSessionManager.refreshTokenAccount)
        let persistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        await model.bootstrap()

        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "refresh-2")
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/refresh"), 1)
    }

    func testRefreshUnauthorizedSignsOutAndClearsKeychain() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/refresh" {
                return .init(
                    status: 401,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"unauthorized"}"#.utf8)
                )
            }
            return .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"unauthorized"}"#.utf8)
            )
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

        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.sessionMessage, SiftAPIError.sessionExpired.localizedDescription)
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testSignOutClearsSessionEvenWhenLogoutNetworkFails() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                throw URLError(.notConnectedToInternet)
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
        XCTAssertTrue(model.isSignedIn)

        await model.signOut()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testSignOutPostsStoredRefreshToken() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                let object = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
                XCTAssertEqual(object?["refresh_token"] as? String, "test-refresh-token")
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.signOut()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/auth/logout"), 1)
    }

    func testChangingBaseURLClearsSessionAndDoesNotSendOldTokensToNewHost() async throws {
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

        try await model.saveSettings(baseURLString: "https://sift-b.test")
        await model.bootstrap()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.settings.baseURLString, "https://sift-b.test")
        XCTAssertNil(try secrets.string(for: AuthSessionManager.refreshTokenAccount))
        XCTAssertTrue(model.posts.isEmpty)

        let newHostRequests = [
            "/v1/feed",
            "/v1/instructions",
            "/v1/refresh",
            "/v1/auth/apple",
            "/v1/auth/refresh",
            "/v1/auth/logout",
        ].flatMap { MockURLProtocol.requests(path: $0) }
            .filter { $0.request.url?.host == "sift-b.test" }
        XCTAssertTrue(newHostRequests.isEmpty)
        for recorded in newHostRequests {
            XCTAssertNotEqual(recorded.request.value(forHTTPHeaderField: "Authorization"), "Bearer test-access-token")
            if let body = recorded.body,
               let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
                XCTAssertNotEqual(object["refresh_token"] as? String, "test-refresh-token")
            }
        }
        XCTAssertEqual(MockURLProtocol.requests(path: "/v1/auth/logout").first?.request.url?.host, "sift-a.test")
    }

    func testSaveSettingsClearsInstructionsDraft() async throws {
        let model = makeModel()
        model.instructionsDraft = "old draft from previous server"
        try await signIn(model, baseURLString: "https://sift-b.test")
        XCTAssertEqual(model.instructionsDraft, "")
        XCTAssertNil(model.instructions)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testRefreshDuringCooldownDoesNotCopyCountdownIntoRefreshStatus() async throws {
        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        let start = Date()
        model.applyCooldown(CooldownSnapshot(retryAt: start.addingTimeInterval(20)))
        model.now = start

        XCTAssertEqual(model.cooldownLabel, "Refresh in 20s")
        await model.requestRefresh()
        XCTAssertNil(model.refreshStatus)
        XCTAssertEqual(model.bottomBarText, "Refresh in 20s")

        model.now = start.addingTimeInterval(21)
        model.clearExpiredCooldownStatus()
        XCTAssertNil(model.cooldownLabel)
        XCTAssertNil(model.refreshStatus)
        XCTAssertNil(model.bottomBarText)
    }

    func testExpiredCooldownClearsStaleRefreshInStatus() async throws {
        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        let start = Date()
        model.applyCooldown(CooldownSnapshot(retryAt: start.addingTimeInterval(20)))
        model.now = start
        model.refreshStatus = "Refresh in 20s"

        model.now = start.addingTimeInterval(21)
        model.clearExpiredCooldownStatus()
        XCTAssertNil(model.cooldownLabel)
        XCTAssertNil(model.refreshStatus)
        XCTAssertNil(model.bottomBarText)
    }

    func testCooldownRefreshErrorDoesNotCopyCountdownLabel() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/refresh")
            return .init(
                status: 429,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"refresh cooldown active","retry_after_seconds":90}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertTrue(model.isCoolingDown)
        XCTAssertNil(model.refreshStatus)
        XCTAssertEqual(model.bottomBarText, model.cooldownLabel)
        XCTAssertEqual(model.cooldownLabel?.hasPrefix("Refresh in "), true)
    }

    func testLoadInstructionsPreservesUnsavedDraft() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/instructions")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadInstructions()
        XCTAssertEqual(model.instructionsDraft, "from server")
        XCTAssertFalse(model.hasUnsavedInstructionsEdits)

        model.instructionsDraft = "user edit in progress"
        XCTAssertTrue(model.hasUnsavedInstructionsEdits)

        await model.loadInstructions()
        XCTAssertEqual(model.instructionsDraft, "user edit in progress")
        XCTAssertEqual(model.instructions?.instructions, "from server")
        XCTAssertTrue(model.hasUnsavedInstructionsEdits)
    }

    func testLoadInstructionsUpdatesCleanDraftFromServer() async throws {
        var instructions = "first version"
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"\#(instructions)","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadInstructions()
        XCTAssertEqual(model.instructionsDraft, "first version")

        instructions = "second version"
        await model.loadInstructions()
        XCTAssertEqual(model.instructionsDraft, "second version")
        XCTAssertFalse(model.hasUnsavedInstructionsEdits)
    }

    func testSaveInstructionsSyncsDraftAfterSuccessfulSave() async throws {
        MockURLProtocol.setHandler { request in
            if request.httpMethod == "PUT" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"saved draft","updated_at":"2026-12-26T02:20:00Z","last_refresh_requested_at":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        model.instructionsDraft = "saved draft"
        await model.saveInstructions()

        XCTAssertEqual(model.instructionsDraft, "saved draft")
        XCTAssertEqual(model.instructions?.instructions, "saved draft")
        XCTAssertFalse(model.hasUnsavedInstructionsEdits)
        XCTAssertEqual(model.instructionsStatus, "Instructions saved.")
    }

    func testInvalidPostLinkErrorRemainsVisibleDuringCooldown() async throws {
        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        let start = Date()
        model.applyCooldown(CooldownSnapshot(retryAt: start.addingTimeInterval(45)))
        model.now = start

        model.openPost(Self.makePost(id: "bad", url: "javascript:alert(1)"))

        XCTAssertEqual(model.bannerError, "This post does not have a valid web link.")
        XCTAssertNotNil(model.cooldownLabel)
        XCTAssertEqual(model.bottomBarText, "This post does not have a valid web link.")
        XCTAssertNil(model.safariURL)

        model.openPost(Self.makePost(id: "good", url: "https://example.com/good"))
        XCTAssertNil(model.bannerError)
        XCTAssertEqual(model.bottomBarText, model.cooldownLabel)
    }

    func testPaginationErrorRemainsVisibleDuringCooldown() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 500,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"feed page failed"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])

        let start = Date()
        model.applyCooldown(CooldownSnapshot(retryAt: start.addingTimeInterval(45)))
        model.now = start
        await model.loadFeed(reset: false)

        XCTAssertEqual(model.bannerError, "feed page failed")
        XCTAssertNotNil(model.cooldownLabel)
        XCTAssertEqual(model.bottomBarText, "feed page failed")
    }

    func testSuccessfulRefreshShowsLiveCooldownThenClearsAfterExpiry() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested","retry_after_seconds":20}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertTrue(model.isCoolingDown)
        XCTAssertNil(model.bannerError)
        XCTAssertEqual(model.bottomBarText, model.cooldownLabel)
        XCTAssertEqual(model.cooldownLabel?.hasPrefix("Refresh in "), true)
        XCTAssertNotEqual(model.bottomBarText, "Refresh requested.")

        model.openPost(Self.makePost(id: "bad", url: "javascript:alert(1)"))
        XCTAssertEqual(model.bottomBarText, "This post does not have a valid web link.")
        XCTAssertNotNil(model.cooldownLabel)

        model.openPost(Self.makePost(id: "good", url: "https://example.com/good"))
        XCTAssertEqual(model.bottomBarText, model.cooldownLabel)

        model.now = model.now.addingTimeInterval(21)
        model.clearExpiredCooldownStatus()
        XCTAssertNil(model.cooldownLabel)
        XCTAssertNil(model.refreshStatus)
        XCTAssertNil(model.bannerError)
        XCTAssertNil(model.bottomBarText)
    }

    func testSuccessfulRefreshWithoutCooldownShowsRefreshRequested() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertFalse(model.isCoolingDown)
        XCTAssertEqual(model.refreshStatus, "Refresh requested.")
        XCTAssertEqual(model.bottomBarText, "Refresh requested.")

        model.clearExpiredCooldownStatus()
        XCTAssertEqual(model.bottomBarText, "Refresh requested.")

        let start = Date()
        model.applyCooldown(CooldownSnapshot(retryAt: start.addingTimeInterval(10)))
        model.now = start
        XCTAssertEqual(model.bottomBarText, model.cooldownLabel)

        model.now = start.addingTimeInterval(11)
        model.clearExpiredCooldownStatus()
        XCTAssertNil(model.cooldownLabel)
        XCTAssertNil(model.refreshStatus)
        XCTAssertNil(model.bottomBarText)
    }

    func testSuccessfulFeedReloadClearsTransientBannerError() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 500,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"feed page failed"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.loadFeed(reset: false)
        XCTAssertEqual(model.bannerError, "feed page failed")

        await model.loadFeed(reset: true)
        XCTAssertNil(model.bannerError)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
    }

    func testRetryAfterOnlyCooldownCountsDownAfterApply() async throws {
        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        model.applyCooldown(CooldownSnapshot(retryAfterSeconds: 20))

        XCTAssertNotNil(model.cooldown.retryAt)
        let remaining = model.remainingCooldownSeconds
        XCTAssertGreaterThan(remaining, 0)
        XCTAssertLessThanOrEqual(remaining, 20)

        model.now = model.now.addingTimeInterval(5)
        XCTAssertEqual(model.remainingCooldownSeconds, remaining - 5)
        XCTAssertNotEqual(model.cooldownLabel, "Refresh in 20s")
    }

    func testStaleFeedResponseIsDroppedAfterSettingsChange() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "first feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.host == "sift-a.test", request.url?.path == "/v1/feed" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.host == "sift-a.test", request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "old", summary: "stale post").utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift-a.test")

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)

        try await signIn(model, baseURLString: "https://sift-b.test")
        hold.signal()
        await load.value

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.settings.baseURLString, "https://sift-b.test")
    }

    func testStaleInstructionsResponseIsDroppedAfterSettingsChange() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "instructions request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/instructions", request.url?.host == "sift-a.test" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.host == "sift-a.test", request.url?.path == "/v1/instructions" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server A","updated_at":null,"last_refresh_requested_at":null}"#.utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server B","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift-a.test")
        model.instructionsDraft = "local draft"

        let load = Task { await model.loadInstructions() }
        await fulfillment(of: [started], timeout: 2)

        try await signIn(model, baseURLString: "https://sift-b.test")
        XCTAssertEqual(model.instructionsDraft, "")
        hold.signal()
        await load.value

        XCTAssertEqual(model.instructionsDraft, "")
        XCTAssertNil(model.instructions)
    }

    func testInFlightLoadMoreDoesNotAppendAfterFeedReset() async throws {
        let holdMore = DispatchSemaphore(value: 0)
        let moreStarted = expectation(description: "load more started")
        MockURLProtocol.onRequestStarted = { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                moreStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "stale-more", summary: "stale page").utf8),
                    hold: holdMore
                )
            }
            if request.url?.query?.contains("cursor=") == true {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(model.nextCursor, "page-2")

        let loadMore = Task { await model.loadFeed(reset: false) }
        await fulfillment(of: [moreStarted], timeout: 2)

        await model.loadFeed(reset: true)
        holdMore.signal()
        await loadMore.value

        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(model.nextCursor, "page-2")
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-more" }))
    }

    private func makeModel() -> AppModel {
        let secrets = InMemorySecretStore()
        return AppModel(
            settingsStore: SettingsStore(
                secrets: secrets,
                persistence: InMemorySettingsPersistence()
            ),
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
    }

    private func signIn(_ model: AppModel, baseURLString: String) async throws {
        try await model.saveSettings(baseURLString: baseURLString)
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token"
        )
    }

    private static func makePost(id: String, url: String) -> Post {
        Post(
            id: id,
            platform: .web,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Summary",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_286_400)
        )
    }

    private static func feedJSON(id: String, summary: String, nextCursor: String? = nil) -> String {
        let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
        return """
        {
          "posts": [
            {
              "id": "\(id)",
              "platform": "web",
              "url": "https://example.com/\(id)",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "\(summary)",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": \(cursor)
        }
        """
    }
}
