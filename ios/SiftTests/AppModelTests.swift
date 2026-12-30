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
                    body: Data(feedJSON(id: "fresh", summary: "fresh post").utf8)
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
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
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
                    body: Data(feedJSON(id: "fresh", summary: "fresh post").utf8)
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
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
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
                persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test"),
                storageDirectory: makeTestSnapshotDirectory(),
                debounceInterval: 0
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
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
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
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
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

    func testRefreshErrorReleasesLockAndSurfacesMessage() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/refresh")
            return .init(
                status: 429,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"refresh cooldown active","retry_after_seconds":90}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.bannerError, "refresh cooldown active")
        XCTAssertEqual(model.bottomBarText, "refresh cooldown active")
        XCTAssertNil(model.refreshStatus)

        await model.requestRefresh()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 2)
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

    func testInvalidPostLinkErrorRemainsVisibleInBottomBar() async throws {
        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")

        model.openPost(Self.makePost(id: "bad", url: "javascript:alert(1)"))

        XCTAssertEqual(model.bannerError, "This post does not have a valid web link.")
        XCTAssertEqual(model.bottomBarText, "This post does not have a valid web link.")
        XCTAssertNil(model.safariURL)

        model.openPost(Self.makePost(id: "good", url: "https://example.com/good"))
        XCTAssertNil(model.bannerError)
        XCTAssertNil(model.bottomBarText)
    }

    func testPaginationErrorRemainsVisibleInBottomBar() async throws {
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
                body: Data(feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])

        await model.loadFeed(reset: false)

        XCTAssertEqual(model.bannerError, "feed page failed")
        XCTAssertEqual(model.bottomBarText, "feed page failed")
    }

    func testLoadMoreAppendsNewerPublishedPageWithoutReorderingVisiblePosts() async throws {
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(
                        """
                        {
                          "posts": [
                            {
                              "id": "page-1-dup",
                              "platform": "web",
                              "url": "https://example.com/page-1-older/?utm_source=feed",
                              "author_name": "Ada",
                              "author_handle": "@ada",
                              "summary": "Duplicate of page 1",
                              "tags": [],
                              "published_at": "2026-12-26T13:00:00Z",
                              "curated_at": "2026-12-26T02:20:00Z"
                            },
                            {
                              "id": "page-2-newer",
                              "platform": "web",
                              "url": "https://example.com/page-2-newer",
                              "author_name": "Ada",
                              "author_handle": "@ada",
                              "summary": "Newer page 2 post",
                              "tags": [],
                              "published_at": "2026-12-26T12:00:00Z",
                              "curated_at": "2026-12-26T02:20:00Z"
                            }
                          ],
                          "next_cursor": null
                        }
                        """.utf8
                    )
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(
                    feedJSON(
                        id: "page-1-older",
                        nextCursor: "page-2",
                        publishedAt: "2026-12-25T12:00:00Z"
                    ).utf8
                )
            )
        }

        let model = makeModel()
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["page-1-older"])

        await model.loadFeed(reset: false)
        XCTAssertEqual(model.posts.map(\.id), ["page-1-older", "page-2-newer"])
        XCTAssertNil(model.nextCursor)
    }

    func testSuccessfulRefreshIgnoresServerCooldownAndShowsRefreshing() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested","retry_after_seconds":20,"retry_at":"2026-12-26T02:26:00Z"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertTrue(model.isRefreshing)
        XCTAssertNil(model.bannerError)
        XCTAssertEqual(model.refreshStatus, "Refreshing…")
        XCTAssertEqual(model.bottomBarText, "Refreshing…")

        model.openPost(Self.makePost(id: "bad", url: "javascript:alert(1)"))
        XCTAssertEqual(model.bottomBarText, "This post does not have a valid web link.")

        model.openPost(Self.makePost(id: "good", url: "https://example.com/good"))
        XCTAssertEqual(model.bottomBarText, "Refreshing…")
    }

    func testSuccessfulRefreshWithoutCooldownShowsRefreshingUntilUnlock() async throws {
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

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(model.refreshStatus, "Refreshing…")
        XCTAssertEqual(model.bottomBarText, "Refreshing…")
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
                body: Data(feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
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
                    body: Data(feedJSON(id: "old", summary: "stale post").utf8),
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
                    body: Data(feedJSON(id: "stale-more", summary: "stale page").utf8),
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
                body: Data(feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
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

    func testDoubleTapDuringInFlightRefreshSendsOnlyOnePost() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "refresh request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/refresh" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")

        let first = Task { await model.requestRefresh() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isRefreshLocked)

        await model.requestRefresh()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)

        hold.signal()
        await first.value
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertTrue(model.isRefreshLocked)
    }

    func testDoubleTapDuringPostRefreshPollingSendsOnlyOnePost() async throws {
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
                body: Data(feedJSON(id: "existing", summary: "existing post").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)

        await model.requestRefresh()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertTrue(model.isRefreshLocked)
    }

    func testRefreshLockReleasesWhenPollFindsNewPosts() async throws {
        var feedIDs = ["existing"]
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
                body: Data(feedJSON(ids: feedIDs).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()

        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        feedIDs = ["fresh", "existing"]
        await waitForPendingSleep(clock)
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertNil(model.refreshStatus)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
    }

    func testRefreshLockReleasesWhenManualLoadBringsNewPosts() async throws {
        var feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            if request.url?.path == "/v1/instructions" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(ids: feedIDs).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.loadInstructions()
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)

        feedIDs = ["fresh", "existing"]
        await model.refreshFeedFromPull()

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
    }

    func testRefreshLockReleasesAfterSafetyTimeoutWhenFeedUnchanged() async throws {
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
                body: Data(feedJSON(id: "existing", summary: "existing post").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(
            refreshPollInterval: 5,
            refreshSafetyTimeout: 90,
            refreshClock: clock
        )
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)

        for _ in 0..<17 {
            await waitForPendingSleep(clock)
            clock.advance(by: 5)
            await waitUntil { clock.pendingSleepCount > 0 || !model.isRefreshLocked }
            XCTAssertTrue(model.isRefreshLocked)
        }

        await waitForPendingSleep(clock)
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertNil(model.refreshStatus)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
    }

    func testRefreshLockReleasesImmediatelyWhenPollCrossesSafetyTimeout() async throws {
        let clock = ControllableRefreshClock()
        var advanceClockDuringPoll = false
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            if advanceClockDuringPoll {
                clock.advance(by: 90)
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(id: "existing", summary: "existing post").utf8)
            )
        }

        let model = makeModel(
            refreshPollInterval: 5,
            refreshSafetyTimeout: 90,
            refreshClock: clock
        )
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)

        await waitForPendingSleep(clock)
        advanceClockDuringPoll = true
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(clock.pendingSleepCount, 0)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertNil(model.refreshStatus)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
    }

    func testSignOutCancelsPollingAndClearsRefreshLock() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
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
                body: Data(feedJSON(id: "existing", summary: "existing post").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        await waitForPendingSleep(clock)

        await model.signOut()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)
        XCTAssertTrue(model.posts.isEmpty)

        clock.advance(by: 5)
        await Task.yield()
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testSettingsResetCancelsPollingAndClearsRefreshLock() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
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
                body: Data(feedJSON(id: "existing", summary: "existing post").utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift-a.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)
        await waitForPendingSleep(clock)

        try await model.saveSettings(baseURLString: "https://sift-b.test")

        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.refreshStatus)
        XCTAssertTrue(model.posts.isEmpty)

        clock.advance(by: 90)
        await Task.yield()
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testNetworkRefreshErrorReleasesLockWithoutWedgingButton() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                throw URLError(.notConnectedToInternet)
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.requestRefresh()

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNotNil(model.bannerError)
        XCTAssertEqual(model.bottomBarText, model.bannerError)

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
        await model.requestRefresh()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 2)
        XCTAssertTrue(model.isRefreshLocked)
    }

    func testImmediateFeedReloadUnlocksWhenNewPostsAlreadyArrived() async throws {
        var feedIDs = ["existing"]
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                feedIDs = ["fresh", "existing"]
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(ids: feedIDs).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        await model.requestRefresh()

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertNil(model.refreshStatus)
    }

    func testRefreshPollHitDropsInFlightPaginationResponse() async throws {
        var firstPageIDs = ["existing"]
        let holdMore = DispatchSemaphore(value: 0)
        let moreStarted = expectation(description: "pagination request started")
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
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8)
                )
            }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "stale-more", summary: "stale page").utf8),
                    hold: holdMore
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(ids: firstPageIDs, nextCursor: firstPageIDs == ["existing"] ? "page-2" : nil).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])
        XCTAssertEqual(model.nextCursor, "page-2")

        await model.requestRefresh()
        XCTAssertTrue(model.isRefreshLocked)

        let loadMore = Task { await model.loadFeed(reset: false) }
        await fulfillment(of: [moreStarted], timeout: 2)
        XCTAssertTrue(model.isLoadingMore)

        firstPageIDs = ["fresh", "existing"]
        await waitForPendingSleep(clock)
        clock.advance(by: 5)
        await waitUntil { !model.isRefreshLocked }

        holdMore.signal()
        await loadMore.value

        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-more" }))
        XCTAssertNil(model.nextCursor)
        XCTAssertFalse(model.isLoadingMore)
    }

    func testLoadFeedDuringInFlightRefreshDoesNotAllowSecondPost() async throws {
        let holdRefresh = DispatchSemaphore(value: 0)
        let refreshStarted = expectation(description: "refresh request started")
        var feedIDs = ["existing"]
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/refresh" {
                refreshStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8),
                    hold: holdRefresh
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(feedJSON(ids: feedIDs).utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing"])

        let refresh = Task { await model.requestRefresh() }
        await fulfillment(of: [refreshStarted], timeout: 2)
        XCTAssertTrue(model.isRefreshLocked)

        feedIDs = ["fresh", "existing"]
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
        XCTAssertTrue(model.isRefreshLocked)

        await model.requestRefresh()
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)

        holdRefresh.signal()
        await refresh.value

        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/refresh"), 1)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertEqual(model.posts.map(\.id), ["existing", "fresh"])
    }

    func testSignOutDuringInFlightRefreshDoesNotRestoreRefreshingStatus() async throws {
        let holdRefresh = DispatchSemaphore(value: 0)
        let refreshStarted = expectation(description: "refresh request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/refresh" {
                refreshStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/refresh" {
                return .init(
                    status: 202,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"status":"refresh_requested"}"#.utf8),
                    hold: holdRefresh
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let clock = ControllableRefreshClock()
        let model = makeModel(refreshClock: clock)
        try await signIn(model, baseURLString: "https://sift.test")

        let refresh = Task { await model.requestRefresh() }
        await fulfillment(of: [refreshStarted], timeout: 2)
        XCTAssertTrue(model.isRefreshLocked)
        XCTAssertEqual(model.refreshStatus, "Refreshing…")

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.refreshStatus)

        holdRefresh.signal()
        await refresh.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isRefreshLocked)
        XCTAssertNil(model.refreshStatus)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testInFlightFeedLoadCannotRepopulateStateAfterSignOut() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "stale", summary: "stale post", nextCursor: "page-2").utf8),
                    hold: hold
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
        model.pendingPosts = [
            Self.makePost(id: "pending", url: "https://example.com/pending")
        ]

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)

        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertEqual(model.feedState, .idle)
        XCTAssertNil(model.nextCursor)

        hold.signal()
        await load.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertNil(model.nextCursor)
        XCTAssertEqual(model.feedState, .idle)
        XCTAssertNotEqual(model.feedState, .loaded)
    }

    func testInFlightFeedErrorCannotSetFailedStateAfterSignOut() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 500,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"error":"feed failed"}"#.utf8),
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
        try await signIn(model, baseURLString: "https://sift.test")

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)

        await model.signOut()
        hold.signal()
        await load.value

        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.feedState, .idle)
        if case .failed = model.feedState {
            XCTFail("signed-out feed load must not set feedState to failed")
        }
        XCTAssertNil(model.bannerError)
    }

    func testAuthGenerationBumpInvalidatesInFlightLoadFeed() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "previous-user", summary: "stale post").utf8),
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
        try await signIn(model, baseURLString: "https://sift.test")

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "switched-access-token",
            refreshToken: "switched-refresh-token",
            userID: "other-user"
        )
        XCTAssertTrue(model.isSignedIn)

        hold.signal()
        await load.value

        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.posts.contains(where: { $0.id == "previous-user" }))
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertNotEqual(model.feedState, .loaded)
    }

    func testAuthGenerationBumpInvalidatesInFlightLoadAuthenticatedContent() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "instructions request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/instructions" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/instructions" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"previous user instructions","updated_at":null,"last_refresh_requested_at":null}"#.utf8),
                    hold: hold
                )
            }
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "previous-user", summary: "stale post").utf8)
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

        let load = Task { await model.loadAuthenticatedContent() }
        await fulfillment(of: [started], timeout: 2)

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "switched-access-token",
            refreshToken: "switched-refresh-token",
            userID: "other-user"
        )

        hold.signal()
        await load.value

        XCTAssertTrue(model.isSignedIn)
        XCTAssertNil(model.instructions)
        XCTAssertEqual(model.instructionsDraft, "")
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertNotEqual(model.feedState, .loaded)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/v1/feed"), 0)
    }

    func testCancelledFeedLoadRestoresStateWhenStillSignedIn() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/feed" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "fresh", summary: "fresh post").utf8),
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
        try await signIn(model, baseURLString: "https://sift.test")

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(model.feedState, .loading)

        load.cancel()
        hold.signal()
        await load.value

        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.feedState, .idle)
        XCTAssertFalse(model.isLoadingMore)
    }

    func testViewReloadTaskIsCancelledByResetLoadedContentAndSignOut() async throws {
        let holdReset = DispatchSemaphore(value: 0)
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "stale-reload", summary: "stale post").utf8),
                    hold: holdReset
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

        model.reloadFeedFromView()
        await waitUntil { MockURLProtocol.requestCount(path: "/v1/feed") == 1 }
        XCTAssertTrue(model.hasActiveFeedReloadTask)
        XCTAssertEqual(model.feedState, .loading)

        model.resetLoadedContent()
        XCTAssertFalse(model.hasActiveFeedReloadTask)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.feedState, .idle)

        holdReset.signal()
        await waitUntil { model.posts.isEmpty && model.feedState == .idle }
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-reload" }))

        let holdSignOut = DispatchSemaphore(value: 0)
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/feed" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(feedJSON(id: "stale-reload", summary: "stale post").utf8),
                    hold: holdSignOut
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        model.reloadFeedFromView()
        await waitUntil { MockURLProtocol.requestCount(path: "/v1/feed") == 2 }
        XCTAssertTrue(model.hasActiveFeedReloadTask)

        await model.signOut()
        XCTAssertFalse(model.hasActiveFeedReloadTask)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.feedState, .idle)

        holdSignOut.signal()
        await waitUntil { !model.isSignedIn && model.posts.isEmpty && model.feedState == .idle }
        XCTAssertTrue(model.pendingPosts.isEmpty)
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-reload" }))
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
}

final class ControllableRefreshClock: RefreshClock, @unchecked Sendable {
    private struct Waiter {
        var id: UUID
        var continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var elapsed: TimeInterval
    private var waiters: [Waiter] = []
    private var cancelledWaiters: Set<UUID> = []

    init(elapsed: TimeInterval = 0) {
        self.elapsed = elapsed
    }

    var monotonicElapsed: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return elapsed
    }

    var pendingSleepCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    func sleep(for interval: TimeInterval) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelledWaiters.remove(id) != nil || Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            self.cancelWaiter(id)
        }
        _ = interval
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        elapsed += interval
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending {
            waiter.continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        lock.lock()
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            lock.unlock()
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
        cancelledWaiters.insert(id)
        lock.unlock()
    }
}
