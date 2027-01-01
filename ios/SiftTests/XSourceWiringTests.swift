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
final class XSourceWiringTests: XCTestCase {
    private let secretToken = "super-secret-x-bearer-token-value"

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.url?.path == "/v1/refresh" {
                XCTFail("Apple Intelligence refresh must not call POST /v1/refresh")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testCadencePresetsDefaultToEightHoursAndManualOnlySkipsBackground() {
        XCTAssertEqual(XRefreshCadence.default, .eightHours)
        XCTAssertEqual(XRefreshCadence.fourHours.backgroundInterval, 4 * 60 * 60)
        XCTAssertEqual(XRefreshCadence.eightHours.backgroundInterval, 8 * 60 * 60)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(XRefreshCadence.fourHours.allowsFetch(manual: true, lastRefreshAt: now, now: now))
        XCTAssertFalse(
            XRefreshCadence.fourHours.allowsFetch(
                manual: false,
                lastRefreshAt: now.addingTimeInterval(-60 * 60),
                now: now
            )
        )
        XCTAssertTrue(
            XRefreshCadence.fourHours.allowsFetch(
                manual: false,
                lastRefreshAt: now.addingTimeInterval(-4 * 60 * 60),
                now: now
            )
        )
        XCTAssertTrue(
            XRefreshCadence.fourHours.allowsFetch(
                manual: true,
                lastRefreshAt: now.addingTimeInterval(-4 * 60 * 60),
                now: now
            )
        )
        XCTAssertFalse(XRefreshCadence.manualOnly.allowsFetch(manual: false, lastRefreshAt: nil, now: now))
        XCTAssertTrue(XRefreshCadence.manualOnly.allowsFetch(manual: true, lastRefreshAt: nil, now: now))
        XCTAssertTrue(
            XRefreshCadence.manualOnly.allowsFetch(
                manual: true,
                lastRefreshAt: now,
                now: now
            )
        )
        XCTAssertTrue(
            XRefreshCadence.fourHours.allowsFetch(
                manual: false,
                lastRefreshAt: now.addingTimeInterval(60 * 60),
                now: now
            )
        )
    }

    func testBackgroundPollSkipsXBeforeFourHourCadenceElapses() async throws {
        let clock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = XWiringFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertEqual(Set(kinds), Set([.hackernews, .x]))

        clock.now = clock.now.addingTimeInterval(7 * 60)
        await model.checkForNewPostsInBackground()
        kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
        XCTAssertFalse(kinds.contains(.x))
    }

    func testManualRefreshIncludesXSources() async throws {
        let fetcher = XWiringFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher)
        try saveToken(on: model)

        await model.requestRefresh()

        let kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
        XCTAssertTrue(kinds.contains(.hackernews))
        let fetchCount = await fetcher.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testBackgroundPollIncludesXAfterCadenceElapses() async throws {
        let clock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = XWiringFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)

        await model.requestRefresh()
        clock.now = clock.now.addingTimeInterval(8 * 60 * 60)
        await model.checkForNewPostsInBackground()

        let kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
        XCTAssertTrue(kinds.contains(.hackernews))
    }

    func testManualOnlyCadenceSkipsBackgroundXFetch() async throws {
        let clock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let fetcher = XWiringFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher, clock: clock)
        try saveToken(on: model)
        model.setXRefreshCadence(.manualOnly)

        await model.requestRefresh()
        var kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))

        clock.now = clock.now.addingTimeInterval(12 * 60 * 60)
        await model.checkForNewPostsInBackground()
        kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
    }

    func testMissingTokenPromptSurfacesWhenXEnabledAndOtherSourcesSucceed() async throws {
        let hn = Self.candidate(title: "HN story", url: "https://example.com/hn", platform: .hackernews)
        let fetcher = XWiringFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [hn], errors: [])
        )
        let engine = XWiringDecisionEngine(
            decisions: [CandidateDecision(candidate: hn, keep: true, summary: "Kept.")]
        )
        let model = try await makeReadyModel(fetcher: fetcher, engine: engine)

        await model.requestRefresh()

        let kinds = await fetcher.lastKinds
        XCTAssertEqual(kinds, [.hackernews])
        XCTAssertEqual(model.xSourceNotice, XSourceNotice.missingToken)
        XCTAssertEqual(model.bannerError, XSourceNotice.missingToken)
        XCTAssertEqual(model.feedTopWarningBanner, XSourceNotice.missingToken)
        XCTAssertNil(model.bottomBarText)
        XCTAssertEqual(model.posts.map(\.title), ["HN story"])
        XCTAssertFalse((model.xSourceNotice ?? "").contains(secretToken))
        XCTAssertFalse((model.bannerError ?? "").contains(secretToken))
    }

    func testXUnauthorizedSurfacesEvenWhenHackerNewsSucceeds() async throws {
        try await assertXErrorSurfaces(
            .xUnauthorized,
            expected: XSourceNotice.unauthorized
        )
    }

    func testXForbiddenSurfacesEvenWhenHackerNewsSucceeds() async throws {
        try await assertXErrorSurfaces(
            .xForbidden,
            expected: XSourceNotice.forbidden
        )
    }

    func testXRateLimitedSurfacesEvenWhenHackerNewsSucceeds() async throws {
        try await assertXErrorSurfaces(
            .xRateLimited,
            expected: XSourceNotice.rateLimited
        )
    }

    func testXNetworkFailureSurfacesSanitizedMessage() async throws {
        try await assertXErrorSurfaces(
            .transport("Authorization: Bearer \(secretToken) failed"),
            expected: XSourceNotice.networkFailure
        )
    }

    func testSuccessfulXRefreshClearsNotice() async throws {
        let clock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let hn = Self.candidate(title: "HN story", url: "https://example.com/hn", platform: .hackernews)
        let fetcher = XWiringFeedSourceFetcher(
            result: FeedSourceFetchResult(
                candidates: [hn],
                errors: [Self.xFailure(.xUnauthorized)]
            )
        )
        let engine = XWiringDecisionEngine(
            decisions: [CandidateDecision(candidate: hn, keep: true, summary: "Kept.")]
        )
        let model = try await makeReadyModel(fetcher: fetcher, engine: engine, clock: clock)
        try saveToken(on: model)

        await model.requestRefresh()
        XCTAssertEqual(model.xSourceNotice, XSourceNotice.unauthorized)

        await fetcher.setResult(FeedSourceFetchResult(candidates: [hn], errors: []))
        clock.now = clock.now.addingTimeInterval(8 * 60 * 60)
        await model.requestRefresh()
        XCTAssertNil(model.xSourceNotice)
    }

    func testDisablingXSourcesClearsNotice() async throws {
        let fetcher = XWiringFeedSourceFetcher()
        let model = try await makeReadyModel(fetcher: fetcher)
        XCTAssertEqual(model.xSourceNotice, XSourceNotice.missingToken)

        let xID = try XCTUnwrap(model.feedSources.first(where: { $0.kind == .x })?.id)
        model.toggleSource(id: xID)
        XCTAssertNil(model.xSourceNotice)
    }

    func testSignOutClearsTokenFetchStateAndNoticeAndDropsInFlightXResults() async throws {
        let secrets = InMemorySecretStore()
        let stateStore = InMemoryXFetchStateStore()
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let stale = Self.candidate(
            title: "Stale X post",
            url: "https://x.com/openai/status/1",
            platform: .x
        )
        let fetcher = XWiringFeedSourceFetcher(
            result: FeedSourceFetchResult(candidates: [stale], errors: [])
        )
        await fetcher.setHoldUntilReleased(true)
        let engine = XWiringDecisionEngine(
            decisions: [CandidateDecision(candidate: stale, keep: true, summary: "Should drop.")]
        )
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            xFetchStateStore: stateStore,
            decisionEngine: engine
        )
        try await signIn(model)
        try model.addSource(kind: .x, identifier: "@openai")
        try saveToken(on: model)
        model.setDecisionModelMode(.appleIntelligence)
        stateStore.save(
            XFetchPersistedState(sinceIDs: ["from:openai": "99"]),
            userID: "joel"
        )
        model.xSourceNotice = XSourceNotice.unauthorized

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            let count = await fetcher.fetchCount
            return count == 1 && model.isRefreshing
        }

        await model.signOut()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.xSourceNotice)
        XCTAssertFalse(model.xBearerTokenConfigured)
        XCTAssertNil(try secrets.xBearerToken(forUserID: "joel"))
        XCTAssertEqual(stateStore.load(userID: "joel"), .empty)
        XCTAssertNil(store.lastXRefreshAt(forUserID: "joel"))
        XCTAssertTrue(model.posts.isEmpty)

        await fetcher.release()
        await refresh.value

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertNil(model.xSourceNotice)
        let decideCount = await engine.decideCount
        XCTAssertEqual(decideCount, 0)
        XCTAssertFalse((model.bannerError ?? "").contains(secretToken))
        XCTAssertFalse((model.refreshStatus ?? "").contains(secretToken))
    }

    func testAccountSwitchDoesNotReuseAnotherUsersTokenOrNotice() async throws {
        let secrets = InMemorySecretStore()
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let fetcher = XWiringFeedSourceFetcher()
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            xFetchStateStore: InMemoryXFetchStateStore(),
            decisionEngine: XWiringDecisionEngine(decisions: [])
        )
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: "user-a"
        )
        try model.addSource(kind: .x, identifier: "@alice")
        XCTAssertTrue(model.saveXBearerToken("token-for-user-a"))
        XCTAssertTrue(model.xBearerTokenConfigured)

        await model.signOut()
        XCTAssertNil(try secrets.xBearerToken(forUserID: "user-a"))

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-b",
            refreshToken: "refresh-b",
            userID: "user-b"
        )
        XCTAssertFalse(model.xBearerTokenConfigured)
        XCTAssertNil(model.xSourceNotice)
        try secrets.setXBearerToken("token-for-user-b", forUserID: "user-b")
        model.reloadXCredentialState()
        XCTAssertTrue(model.xBearerTokenConfigured)
        XCTAssertEqual(try secrets.xBearerToken(forUserID: "user-b"), "token-for-user-b")
        XCTAssertNil(try secrets.xBearerToken(forUserID: "user-a"))
    }

    func testConcurrentManualAndBackgroundRefreshReuseFetcher() async throws {
        let hold = DispatchSemaphore(value: 0)
        MockURLProtocol.setHandler { request in
            if request.url?.host == "api.x.com" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Self.tenTweetPayload,
                    hold: hold
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let stateStore = InMemoryXFetchStateStore()
        let persistence = InMemorySettingsPersistence()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            xFetchStateStore: stateStore,
            sourceSession: MockURLProtocol.makeSession(),
            wallClockNow: { Date(timeIntervalSince1970: 1_798_200_000) },
            decisionEngine: XWiringDecisionEngine(decisions: [])
        )
        try await signIn(model)
        try model.addSource(kind: .x, identifier: "@openai")
        try saveToken(on: model)
        model.setDecisionModelMode(.appleIntelligence)

        let manual = Task { await model.requestRefresh() }
        await waitUntilAsync {
            MockURLProtocol.recordedRequests.contains { $0.request.url?.host == "api.x.com" }
        }
        let background = Task { await model.checkForNewPostsInBackground() }
        await waitUntilAsync { model.backgroundCheckInFlight }
        hold.signal()
        hold.signal()
        await manual.value
        _ = await background.value

        let xRequests = MockURLProtocol.recordedRequests.filter { $0.request.url?.host == "api.x.com" }
        XCTAssertGreaterThanOrEqual(xRequests.count, 1)
        XCTAssertNotNil(model.cachedOnDeviceFetcher)
        XCTAssertEqual(model.cachedOnDeviceFetcherUserID, "joel")
        for request in xRequests {
            let items = URLComponents(url: request.request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let maxResults = items.first(where: { $0.name == "max_results" })?.value
            XCTAssertEqual(maxResults, "15")
        }
    }

    func testTotalXFailureDoesNotAdvanceLastRefreshTimestamp() async throws {
        let clock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let hn = Self.candidate(title: "HN story", url: "https://example.com/hn-fail", platform: .hackernews)
        let fetcher = XWiringFeedSourceFetcher(
            result: FeedSourceFetchResult(
                candidates: [hn],
                errors: [Self.xFailure(.xUnauthorized)]
            )
        )
        let engine = XWiringDecisionEngine(
            decisions: [CandidateDecision(candidate: hn, keep: true, summary: "Kept.")]
        )
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            xFetchStateStore: InMemoryXFetchStateStore(),
            wallClockNow: { clock.now },
            decisionEngine: engine
        )
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .x, identifier: "@openai")
        try saveToken(on: model)
        model.setDecisionModelMode(.appleIntelligence)

        await model.requestRefresh()

        XCTAssertNil(store.lastXRefreshAt(forUserID: "joel"))
        XCTAssertEqual(model.xSourceNotice, XSourceNotice.unauthorized)

        clock.now = clock.now.addingTimeInterval(7 * 60)
        await model.checkForNewPostsInBackground()
        let kinds = await fetcher.lastKinds
        XCTAssertTrue(kinds.contains(.x))
    }

    func testLaunchExpiredSessionClearsXTokenWhenFeedSourcesUserIDIsNil() async throws {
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
        try secrets.set("joel", for: AuthSessionManager.userIDAccount)
        try secrets.setXBearerToken(secretToken, forUserID: "joel")
        let stateStore = InMemoryXFetchStateStore()
        stateStore.save(
            XFetchPersistedState(sinceIDs: ["from:openai": "42"]),
            userID: "joel"
        )
        let persistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        store.saveLastXRefreshAt(Date(timeIntervalSince1970: 1_800_000_000), forUserID: "joel")
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            xFetchStateStore: stateStore
        )
        XCTAssertNil(model.feedSourcesUserID)

        await model.bootstrap()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.feedSourcesUserID)
        XCTAssertNil(try secrets.xBearerToken(forUserID: "joel"))
        XCTAssertEqual(stateStore.load(userID: "joel"), .empty)
        XCTAssertNil(store.lastXRefreshAt(forUserID: "joel"))
    }

    func testLatePersistAfterSignOutDoesNotResurrectClearedSinceIDs() async throws {
        let hold = DispatchSemaphore(value: 0)
        MockURLProtocol.setHandler { request in
            if request.url?.host == "api.x.com" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Self.sampleXPayload,
                    hold: hold
                )
            }
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let secrets = InMemorySecretStore()
        let stateStore = InMemoryXFetchStateStore()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            xFetchStateStore: stateStore,
            sourceSession: MockURLProtocol.makeSession(),
            decisionEngine: XWiringDecisionEngine(decisions: [])
        )
        try await signIn(model)
        try model.addSource(kind: .x, identifier: "@openai")
        try saveToken(on: model)
        model.setDecisionModelMode(.appleIntelligence)

        let refresh = Task { await model.requestRefresh() }
        await waitUntilAsync {
            MockURLProtocol.recordedRequests.contains { $0.request.url?.host == "api.x.com" }
        }
        await model.signOut()
        XCTAssertTrue(stateStore.load(userID: "joel").sinceIDs.isEmpty)
        XCTAssertNil(try secrets.xBearerToken(forUserID: "joel"))

        hold.signal()
        await refresh.value

        XCTAssertTrue(stateStore.load(userID: "joel").sinceIDs.isEmpty)
        XCTAssertNil(try secrets.xBearerToken(forUserID: "joel"))
        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testSaveXBearerTokenReturnsFalseOnFailureAndTrueOnSuccess() async throws {
        let secrets = InMemorySecretStore()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: XWiringFeedSourceFetcher(),
            xFetchStateStore: InMemoryXFetchStateStore(),
            decisionEngine: XWiringDecisionEngine(decisions: [])
        )

        XCTAssertFalse(model.saveXBearerToken(secretToken))
        XCTAssertFalse(model.xBearerTokenConfigured)

        try await signIn(model)
        XCTAssertFalse(model.saveXBearerToken("   "))
        XCTAssertFalse(model.saveXBearerToken("Bearer   "))
        XCTAssertEqual(
            model.saveXBearerTokenFailureMessage("Bearer   "),
            XBearerTokenSaveError.empty.localizedDescription
        )
        XCTAssertEqual(
            model.saveXBearerTokenFailureMessage("tok\u{0007}en"),
            XBearerTokenSaveError.invalidCharacters.localizedDescription
        )
        XCTAssertFalse(model.xBearerTokenConfigured)
        XCTAssertNil(try secrets.xBearerToken(forUserID: "joel"))

        XCTAssertTrue(model.saveXBearerToken("  Bearer   \(secretToken)  "))
        XCTAssertTrue(model.xBearerTokenConfigured)
        XCTAssertEqual(try secrets.xBearerToken(forUserID: "joel"), secretToken)

        let failing = FailingXTokenSecretStore()
        let failingModel = AppModel(
            settingsStore: SettingsStore(secrets: failing, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: failing,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: XWiringFeedSourceFetcher(),
            xFetchStateStore: InMemoryXFetchStateStore(),
            decisionEngine: XWiringDecisionEngine(decisions: [])
        )
        try await signIn(failingModel)
        XCTAssertFalse(failingModel.saveXBearerToken(secretToken))
        XCTAssertEqual(
            failingModel.saveXBearerTokenFailureMessage(secretToken),
            XBearerTokenSaveError.storageFailed.localizedDescription
        )
        XCTAssertFalse(failingModel.xBearerTokenConfigured)
        XCTAssertNil(try failing.xBearerToken(forUserID: "joel"))
    }

    func testCadencePersistsPerUser() async throws {
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        store.saveXRefreshCadence(.eightHours, forUserID: "user-a")
        store.saveXRefreshCadence(.manualOnly, forUserID: "user-b")
        XCTAssertEqual(store.xRefreshCadence(forUserID: "user-a"), .eightHours)
        XCTAssertEqual(store.xRefreshCadence(forUserID: "user-b"), .manualOnly)
        XCTAssertEqual(store.xRefreshCadence(forUserID: "user-c"), .eightHours)
        store.saveXRefreshCadence(.fourHours, forUserID: "user-d")
        XCTAssertEqual(store.xRefreshCadence(forUserID: "user-d"), .fourHours)
    }

    private func assertXErrorSurfaces(_ error: SourceFetchError, expected: String) async throws {
        let hn = Self.candidate(title: "HN story", url: "https://example.com/hn-\(expected.count)", platform: .hackernews)
        let fetcher = XWiringFeedSourceFetcher(
            result: FeedSourceFetchResult(
                candidates: [hn],
                errors: [Self.xFailure(error)]
            )
        )
        let engine = XWiringDecisionEngine(
            decisions: [CandidateDecision(candidate: hn, keep: true, summary: "Kept.")]
        )
        let model = try await makeReadyModel(fetcher: fetcher, engine: engine)
        try saveToken(on: model)

        await model.requestRefresh()

        XCTAssertEqual(model.posts.map(\.title), ["HN story"])
        XCTAssertEqual(model.xSourceNotice, expected)
        XCTAssertEqual(model.bannerError, expected)
        XCTAssertFalse((model.xSourceNotice ?? "").contains(secretToken))
        XCTAssertFalse((model.bannerError ?? "").contains(secretToken))
        XCTAssertFalse((model.refreshStatus ?? "").contains(secretToken))
        XCTAssertFalse(expected.contains(secretToken))
        XCTAssertEqual(model.feedTopWarningBanner, expected)
        XCTAssertNil(model.bottomBarText)
    }

    func testFeedWarningBannerHidesFooterWhenItRepeatsTheTopNotice() {
        XCTAssertEqual(
            FeedWarningBanner.topMessage(xSourceNotice: XSourceNotice.unauthorized),
            XSourceNotice.unauthorized
        )
        XCTAssertNil(
            FeedWarningBanner.footerMessage(
                bannerError: XSourceNotice.unauthorized,
                refreshStatus: XSourceNotice.unauthorized,
                topBanner: XSourceNotice.unauthorized
            )
        )
        XCTAssertEqual(
            FeedWarningBanner.footerMessage(
                bannerError: "feed page failed",
                refreshStatus: "Refreshing…",
                topBanner: XSourceNotice.unauthorized
            ),
            "feed page failed"
        )
        XCTAssertEqual(
            FeedWarningBanner.footerMessage(
                bannerError: nil,
                refreshStatus: "Refreshing…",
                topBanner: nil
            ),
            "Refreshing…"
        )
        XCTAssertNil(FeedWarningBanner.topMessage(xSourceNotice: "   "))
    }

    private func makeReadyModel(
        fetcher: XWiringFeedSourceFetcher,
        engine: XWiringDecisionEngine = XWiringDecisionEngine(decisions: []),
        clock: XWiringWallClock = XWiringWallClock(now: Date(timeIntervalSince1970: 1_800_000_000)),
        secrets: InMemorySecretStore = InMemorySecretStore()
    ) async throws -> AppModel {
        let persistence = InMemorySettingsPersistence()
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            feedSourceFetcher: fetcher,
            xFetchStateStore: InMemoryXFetchStateStore(),
            wallClockNow: { clock.now },
            decisionEngine: engine
        )
        try await signIn(model)
        try model.addSource(kind: .hackernews, identifier: "Top")
        try model.addSource(kind: .x, identifier: "@openai")
        model.setDecisionModelMode(.appleIntelligence)
        return model
    }

    private func saveToken(on model: AppModel) throws {
        XCTAssertTrue(model.saveXBearerToken(secretToken))
        XCTAssertTrue(model.xBearerTokenConfigured)
        XCTAssertFalse(model.xSourceNotice?.contains(secretToken) ?? false)
    }

    private func signIn(_ model: AppModel) async throws {
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token"
        )
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        _ condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            await Task.yield()
        }
        let matched = await condition()
        XCTAssertTrue(matched)
    }

    private static func candidate(
        title: String,
        url: String,
        platform: Platform
    ) -> CandidatePost {
        CandidatePost(
            platform: platform,
            title: title,
            url: URL(string: url)!,
            author: "ada",
            body: "Excerpt",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000)
        )
    }

    private static func xFailure(_ error: SourceFetchError) -> SourceFetchFailure {
        SourceFetchFailure(
            sourceID: UUID(),
            kind: .x,
            identifier: "@openai",
            error: error
        )
    }

    private static let sampleXPayload = Data(
        """
        {
          "data": [
            {
              "id": "200",
              "text": "Hello from OpenAI",
              "created_at": "2026-12-25T12:00:00.000Z",
              "author_id": "42"
            }
          ],
          "includes": {
            "users": [
              {"id": "42", "username": "OpenAI", "name": "OpenAI"}
            ]
          },
          "meta": {"newest_id": "200", "oldest_id": "200", "result_count": 1}
        }
        """.utf8
    )

    private static var tenTweetPayload: Data {
        let tweets = (1...10).map { index in
            """
            {"id":"\(1000 + index)","text":"Post \(index)","created_at":"2026-12-25T12:00:00.000Z","author_id":"42"}
            """
        }.joined(separator: ",")
        return Data(
            """
            {
              "data": [\(tweets)],
              "includes": {"users":[{"id":"42","username":"OpenAI","name":"OpenAI"}]},
              "meta": {"newest_id":"1010","result_count":10}
            }
            """.utf8
        )
    }
}

final class XWiringWallClock: @unchecked Sendable {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}

actor XWiringFeedSourceFetcher: FeedSourceFetching {
    private var storedResult: FeedSourceFetchResult
    private(set) var fetchCount = 0
    private(set) var lastSources: [FeedSource] = []
    private var holdUntilReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    var lastKinds: [SourceKind] {
        lastSources.map(\.kind)
    }

    init(result: FeedSourceFetchResult = FeedSourceFetchResult(candidates: [], errors: [])) {
        self.storedResult = result
    }

    func setResult(_ result: FeedSourceFetchResult) {
        storedResult = result
    }

    func setHoldUntilReleased(_ hold: Bool) {
        holdUntilReleased = hold
    }

    func fetchCandidates(from sources: [FeedSource], limit: Int) async throws -> FeedSourceFetchResult {
        fetchCount += 1
        lastSources = sources
        if holdUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if !holdUntilReleased || Task.isCancelled {
                        continuation.resume()
                        return
                    }
                    self.continuation = continuation
                }
            } onCancel: {
                Task { await self.release() }
            }
        }
        try Task.checkCancellation()
        _ = limit
        return storedResult
    }

    func release() {
        holdUntilReleased = false
        continuation?.resume()
        continuation = nil
    }
}

private final class FailingXTokenSecretStore: SecretStore, @unchecked Sendable {
    private let inner = InMemorySecretStore()

    func string(for account: String) throws -> String? {
        try inner.string(for: account)
    }

    func set(_ value: String, for account: String) throws {
        if account.hasPrefix(XBearerToken.keychainAccountPrefix) {
            throw SecretStoreError.unavailable
        }
        try inner.set(value, for: account)
    }

    func remove(account: String) throws {
        try inner.remove(account: account)
    }
}

actor XWiringDecisionEngine: PostDecisionEngine {
    private var storedDecisions: [CandidateDecision]
    private(set) var decideCount = 0

    init(decisions: [CandidateDecision]) {
        self.storedDecisions = decisions
    }

    func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        decideCount += 1
        _ = candidates
        _ = instructions
        if storedDecisions.isEmpty {
            return candidates.map { CandidateDecision(candidate: $0, keep: false, summary: "") }
        }
        let keys = Set(candidates.map { LocalPostID.canonicalKey(for: $0.url) })
        return storedDecisions.filter { keys.contains(LocalPostID.canonicalKey(for: $0.candidate.url)) }
    }
}
