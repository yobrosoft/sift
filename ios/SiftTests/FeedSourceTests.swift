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

final class FeedSourceTests: XCTestCase {
    private let userA = "user-a"
    private let userB = "user-b"

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testSourceKindMapsToPlatformBadgeAndPlaceholder() {
        XCTAssertEqual(SourceKind.x.platform, .x)
        XCTAssertEqual(SourceKind.hackernews.platform, .hackernews)
        XCTAssertEqual(SourceKind.youtube.platform, .youtube)
        XCTAssertEqual(SourceKind.x.displayName, "X")
        XCTAssertEqual(SourceKind.hackernews.displayName, "Hacker News")
        XCTAssertEqual(SourceKind.youtube.displayName, "YouTube")
        XCTAssertEqual(SourceKind.x.inputPlaceholder, "@handle or topic")
        XCTAssertEqual(SourceKind.hackernews.inputPlaceholder, "Top, Show HN, or topic")
        XCTAssertEqual(SourceKind.youtube.inputPlaceholder, "@channel or UC... ID")
        XCTAssertEqual(SourceKind.x.platform.badgeLabel, "X")
        XCTAssertEqual(SourceKind.hackernews.platform.badgeLabel, "HN")
        XCTAssertEqual(SourceKind.youtube.platform.badgeLabel, "YouTube")
    }

    func testEmptyAndWhitespaceIdentifiersAreRejected() {
        XCTAssertThrowsError(try FeedSource.validateIdentifier("")) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
        XCTAssertThrowsError(try FeedSource.validateIdentifier("   \n\t  ")) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
        XCTAssertThrowsError(try FeedSource.validateIdentifier("@")) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
        XCTAssertThrowsError(try FeedSource.validateIdentifier("  @   ")) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
    }

    func testOverlongIdentifiersAreRejected() {
        let tooLong = String(repeating: "a", count: FeedSource.maxIdentifierLength + 1)
        XCTAssertThrowsError(try FeedSource.validateIdentifier(tooLong)) { error in
            XCTAssertEqual(error as? FeedSourceError, .identifierTooLong)
        }
        let allowed = String(repeating: "b", count: FeedSource.maxIdentifierLength)
        XCTAssertEqual(try FeedSource.validateIdentifier(allowed), allowed)
    }

    func testFullURLsAreRejected() {
        XCTAssertThrowsError(try FeedSource.validateIdentifier("https://user:token@example.com/feed")) { error in
            XCTAssertEqual(error as? FeedSourceError, .urlNotAllowed)
        }
        XCTAssertThrowsError(try FeedSource.validateIdentifier("https://x.com/karpathy")) { error in
            XCTAssertEqual(error as? FeedSourceError, .urlNotAllowed)
        }
        let store = SettingsStore(persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "https://user:token@example.com/feed", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .urlNotAllowed)
        }
        XCTAssertTrue(store.feedSources(forUserID: userA).isEmpty)
    }

    func testHandleNormalizationAndDedupeKeys() throws {
        XCTAssertEqual(try FeedSource.validateIdentifier("  @karpathy  "), "@karpathy")
        XCTAssertEqual(try FeedSource.validateIdentifier("@  karpathy"), "@karpathy")
        XCTAssertEqual(try FeedSource.validateIdentifier("karpathy"), "karpathy")
        XCTAssertEqual(FeedSource.normalizedIdentifier(for: "@openai"), "@openai")
        XCTAssertEqual(FeedSource.normalizedIdentifier(for: "@OpenAI"), "@openai")
        XCTAssertEqual(FeedSource.normalizedIdentifier(for: "openai"), "openai")
        XCTAssertEqual(FeedSource.normalizedIdentifier(for: "OpenAI"), "openai")
        XCTAssertNotEqual(FeedSource.normalizedIdentifier(for: "@openai"), FeedSource.normalizedIdentifier(for: "openai"))
        XCTAssertEqual(FeedSource.dedupeKey(for: "Top"), FeedSource.dedupeKey(for: "top"))
        XCTAssertEqual(try FeedSource.validateIdentifier("  Show   HN  "), "Show HN")
    }

    func testFeedSourceCRUDAndPersistenceRoundTrip() throws {
        let suite = "sift.sources.crud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertTrue(store.feedSources(forUserID: userA).isEmpty)

        let x = try store.addSource(kind: .x, identifier: "  @karpathy ", forUserID: userA)
        let hn = try store.addSource(kind: .hackernews, identifier: "Top", forUserID: userA)
        let yt = try store.addSource(kind: .youtube, identifier: "@mkbhd", forUserID: userA)
        XCTAssertEqual(x.identifier, "@karpathy")
        XCTAssertTrue(x.isEnabled)
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@karpathy", "Top", "@mkbhd"])
        XCTAssertNil(defaults.data(forKey: "sift.feedSources"))
        XCTAssertNotNil(defaults.data(forKey: UserDefaultsSettingsPersistence.feedSourcesKey(forUserID: userA)))

        try store.toggleSource(id: hn.id, forUserID: userA)
        XCTAssertEqual(store.feedSources(forUserID: userA).first(where: { $0.id == hn.id })?.isEnabled, false)

        try store.deleteSource(id: yt.id, forUserID: userA)
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.id), [x.id, hn.id])

        let reloaded = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let sources = reloaded.feedSources(forUserID: userA)
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(sources[0].identifier, "@karpathy")
        XCTAssertEqual(sources[1].kind, .hackernews)
        XCTAssertEqual(sources[1].isEnabled, false)
        XCTAssertTrue(reloaded.feedSources(forUserID: userB).isEmpty)
    }

    func testUnsetAndCorruptedSourcesDefaultToEmptyArray() {
        let suite = "sift.sources.corrupt.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertEqual(store.feedSources(forUserID: userA), [])

        let key = UserDefaultsSettingsPersistence.feedSourcesKey(forUserID: userA)
        defaults.set(Data("not-json".utf8), forKey: key)
        XCTAssertEqual(store.feedSources(forUserID: userA), [])

        defaults.set("still-not-data", forKey: key)
        XCTAssertEqual(store.feedSources(forUserID: userA), [])

        defaults.set(Data(#"{"kind":"x"}"#.utf8), forKey: key)
        XCTAssertEqual(store.feedSources(forUserID: userA), [])
    }

    func testLossyDecodeKeepsValidSourcesWhenOneEntryIsCorrupt() throws {
        let suite = "sift.sources.lossy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let validA = FeedSource(kind: .x, identifier: "@openai", isEnabled: true)
        let validB = FeedSource(kind: .youtube, identifier: "@mkbhd", isEnabled: false)
        let encoder = JSONEncoder()
        let validAJSON = String(data: try encoder.encode(validA), encoding: .utf8)!
        let validBJSON = String(data: try encoder.encode(validB), encoding: .utf8)!
        let mixed = """
        [
          \(validAJSON),
          {"id":"not-a-uuid","kind":"mastodon","identifier":"nope","isEnabled":true},
          \(validBJSON)
        ]
        """
        defaults.set(Data(mixed.utf8), forKey: UserDefaultsSettingsPersistence.feedSourcesKey(forUserID: userA))

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let loaded = store.feedSources(forUserID: userA)
        XCTAssertEqual(loaded.map(\.id), [validA.id, validB.id])
        XCTAssertEqual(loaded.map(\.identifier), ["@openai", "@mkbhd"])
        XCTAssertEqual(loaded.map(\.isEnabled), [true, false])
    }

    func testDuplicatePreventionIsPerKindAndCaseInsensitive() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)

        _ = try store.addSource(kind: .x, identifier: "@openai", forUserID: userA)
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "  @OpenAI ", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }
        let topic = try store.addSource(kind: .x, identifier: "openai", forUserID: userA)
        XCTAssertEqual(topic.identifier, "openai")
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "OpenAI", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        _ = try store.addSource(kind: .hackernews, identifier: "Top", forUserID: userA)
        XCTAssertThrowsError(try store.addSource(kind: .hackernews, identifier: "top", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        _ = try store.addSource(kind: .youtube, identifier: "@mkbhd", forUserID: userA)
        XCTAssertThrowsError(try store.addSource(kind: .youtube, identifier: "@MKBHD", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        let shared = try store.addSource(kind: .hackernews, identifier: "openai", forUserID: userA)
        XCTAssertEqual(shared.kind, .hackernews)
        let youtubeShared = try store.addSource(kind: .youtube, identifier: "openai", forUserID: userA)
        XCTAssertEqual(youtubeShared.kind, .youtube)
        XCTAssertEqual(store.feedSources(forUserID: userA).count, 6)
        XCTAssertTrue(store.feedSources(forUserID: userB).isEmpty)
    }

    func testAddSourceRejectsEmptyWhitespaceAndOverlongInput() {
        let store = SettingsStore(persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "   ", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
        let tooLong = String(repeating: "z", count: FeedSource.maxIdentifierLength + 1)
        XCTAssertThrowsError(try store.addSource(kind: .youtube, identifier: tooLong, forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .identifierTooLong)
        }
        XCTAssertTrue(store.feedSources(forUserID: userA).isEmpty)
    }

    func testSavedSourceCountIsCapped() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        for index in 0..<FeedSource.maxActiveCount {
            _ = try store.addSource(kind: .x, identifier: "topic-\(index)", forUserID: userA)
        }
        XCTAssertEqual(store.feedSources(forUserID: userA).count, FeedSource.maxActiveCount)
        XCTAssertThrowsError(try store.addSource(kind: .hackernews, identifier: "overflow", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }
    }

    func testSourcesAreIsolatedPerUserID() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        _ = try store.addSource(kind: .x, identifier: "@alice", forUserID: userA)
        _ = try store.addSource(kind: .hackernews, identifier: "Top", forUserID: userB)

        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@alice"])
        XCTAssertEqual(store.feedSources(forUserID: userB).map(\.identifier), ["Top"])
        XCTAssertEqual(store.feedSources(forUserID: ""), [])
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "@nobody", forUserID: "  ")) { error in
            XCTAssertEqual(error as? FeedSourceError, .notSignedIn)
        }
    }

    @MainActor
    func testAppModelSourceMutationsPersistThroughSettingsStore() async throws {
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )

        XCTAssertTrue(model.feedSources.isEmpty)
        XCTAssertEqual(model.sourceCountLabel, "0/0")
        XCTAssertThrowsError(try model.addSource(kind: .x, identifier: "@sama")) { error in
            XCTAssertEqual(error as? FeedSourceError, .notSignedIn)
        }

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: userA
        )

        let added = try model.addSource(kind: .x, identifier: "@sama")
        XCTAssertEqual(model.feedSources.map(\.identifier), ["@sama"])
        XCTAssertEqual(model.enabledSourceCount, 1)
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.id), [added.id])

        model.toggleSource(id: added.id)
        XCTAssertEqual(model.feedSources.first?.isEnabled, false)
        XCTAssertEqual(model.sourceCountLabel, "0/1")
        XCTAssertEqual(store.feedSources(forUserID: userA).first?.isEnabled, false)

        model.deleteSource(id: added.id)
        XCTAssertTrue(model.feedSources.isEmpty)
        XCTAssertTrue(store.feedSources(forUserID: userA).isEmpty)

        _ = try model.addSource(kind: .hackernews, identifier: "Show HN")
        _ = try model.addSource(kind: .youtube, identifier: "@channel")
        model.deleteSource(id: model.feedSources[0].id)
        XCTAssertEqual(model.feedSources.map(\.kind), [.youtube])
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@channel"])
    }

    func testUpdateSourceReplacesIdentifierAndRejectsDuplicates() throws {
        let persistence = InMemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let youtube = try store.addSource(kind: .youtube, identifier: "@mkbhd", forUserID: userA)
        _ = try store.addSource(kind: .youtube, identifier: "@veritasium", forUserID: userA)

        let updated = try store.updateSource(id: youtube.id, identifier: "  @MKBHD  ", forUserID: userA)
        XCTAssertEqual(updated.identifier, "@MKBHD")
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@MKBHD", "@veritasium"])

        XCTAssertThrowsError(try store.updateSource(id: youtube.id, identifier: "@veritasium", forUserID: userA)) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }
    }

    @MainActor
    func testDeletingOrEditingYouTubeSourceInvalidatesHandleCache() async throws {
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let handleStore = InMemoryYouTubeHandleChannelIDStore()
        handleStore.store(channelID: "UCBJycsmduvYEL83R_U4JriQ", forHandle: "@mkbhd")
        handleStore.store(channelID: "UCXuqSBlHAE6Xw-yeJA0Tunw", forHandle: "@veritasium")

        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            youtubeHandleChannelIDStore: handleStore
        )
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: userA
        )

        let mkbhd = try model.addSource(kind: .youtube, identifier: "@mkbhd")
        let veritasium = try model.addSource(kind: .youtube, identifier: "@veritasium")
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), "UCBJycsmduvYEL83R_U4JriQ")

        _ = try model.updateSource(id: mkbhd.id, identifier: "@mkbhd2")
        XCTAssertNil(handleStore.channelID(forHandle: "@mkbhd"))
        XCTAssertEqual(handleStore.channelID(forHandle: "@veritasium"), "UCXuqSBlHAE6Xw-yeJA0Tunw")

        model.deleteSource(id: veritasium.id)
        XCTAssertNil(handleStore.channelID(forHandle: "@veritasium"))
        XCTAssertEqual(model.feedSources.map(\.identifier), ["@mkbhd2"])
    }

    @MainActor
    func testSignOutClearsInMemorySourcesAndSwitchingUsersIsolatesStorage() async throws {
        MockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/logout" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let model = AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession()
        )
        try await model.saveSettings(baseURLString: "https://sift.test")

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a",
            refreshToken: "refresh-a",
            userID: userA
        )
        _ = try model.addSource(kind: .x, identifier: "@alice")
        XCTAssertEqual(model.feedSources.map(\.identifier), ["@alice"])

        await model.signOut()
        XCTAssertTrue(model.feedSources.isEmpty)
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@alice"])

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-b",
            refreshToken: "refresh-b",
            userID: userB
        )
        XCTAssertTrue(model.feedSources.isEmpty)
        _ = try model.addSource(kind: .youtube, identifier: "@bob")
        XCTAssertEqual(model.feedSources.map(\.identifier), ["@bob"])
        XCTAssertEqual(store.feedSources(forUserID: userA).map(\.identifier), ["@alice"])
        XCTAssertEqual(store.feedSources(forUserID: userB).map(\.identifier), ["@bob"])

        await model.signOut()
        XCTAssertTrue(model.feedSources.isEmpty)

        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "token-a2",
            refreshToken: "refresh-a2",
            userID: userA
        )
        XCTAssertEqual(model.feedSources.map(\.identifier), ["@alice"])
    }
}
