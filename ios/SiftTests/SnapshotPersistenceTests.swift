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

final class SnapshotPersistenceTests: XCTestCase {
    func testMigratesLegacyUserDefaultsSnapshotsOnceAndRemovesKeysAfterSuccessfulWrite() throws {
        let suite = "sift.snapshot.migrate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let directory = makeTestSnapshotDirectory()
        let persistence = UserDefaultsSettingsPersistence(defaults: defaults)
        let posts = [Self.makePost(id: "local-1", summary: "Kept locally")]
        let snapshot = EngagementSnapshot(
            events: [
                EngagementEvent(postID: "p1", canonicalURL: "https://example.com/p1", kind: .openedLink)
            ],
            dismissedPostIDs: ["p1"]
        )
        persistence.setLocalPostsData(try JSONEncoder.sift.encode(posts), forUserID: "joel")
        persistence.setEngagementData(try JSONEncoder.sift.encode(snapshot), forUserID: "joel")

        let store = SettingsStore(
            persistence: persistence,
            storageDirectory: directory,
            debounceInterval: 0
        )

        XCTAssertEqual(store.localPosts(forUserID: "joel").map(\.id), ["local-1"])
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["p1"])
        XCTAssertNil(defaults.data(forKey: UserDefaultsSettingsPersistence.localPostsKey(forUserID: "joel")))
        XCTAssertNil(defaults.data(forKey: UserDefaultsSettingsPersistence.engagementKey(forUserID: "joel")))

        let postsFile = directory
            .appendingPathComponent("local-posts", isDirectory: true)
            .appendingPathComponent(try XCTUnwrap(SettingsStore.snapshotFileName(forUserID: "joel")))
        let engagementFile = directory
            .appendingPathComponent("engagement", isDirectory: true)
            .appendingPathComponent(try XCTUnwrap(SettingsStore.snapshotFileName(forUserID: "joel")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: postsFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: engagementFile.path))

        persistence.setLocalPostsData(Data("should-not-reload".utf8), forUserID: "joel")
        let reloaded = SettingsStore(
            persistence: persistence,
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(reloaded.localPosts(forUserID: "joel").map(\.id), ["local-1"])
        XCTAssertEqual(reloaded.engagementSnapshot(forUserID: "joel").events.count, 1)
    }

    func testFailedMigrationLeavesLegacyUserDefaultsKeysInPlace() throws {
        let suite = "sift.snapshot.migrate.fail.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sift-snapshot-blocked-\(UUID().uuidString)")
        try Data("not-a-directory".utf8).write(to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let persistence = UserDefaultsSettingsPersistence(defaults: defaults)
        let posts = [Self.makePost(id: "legacy-local")]
        persistence.setLocalPostsData(try JSONEncoder.sift.encode(posts), forUserID: "joel")

        let store = SettingsStore(
            persistence: persistence,
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(store.localPosts(forUserID: "joel").map(\.id), ["legacy-local"])
        XCTAssertNotNil(defaults.data(forKey: UserDefaultsSettingsPersistence.localPostsKey(forUserID: "joel")))
    }

    func testSnapshotFileNamesAreHashedAndCannotEscapeStorageDirectory() throws {
        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        let hostileID = "../.. /tmp/escape:user"
        try store.saveLocalPosts([Self.makePost(id: "safe")], forUserID: hostileID)

        let fileName = try XCTUnwrap(SettingsStore.snapshotFileName(forUserID: hostileID))
        XCTAssertFalse(fileName.contains("/"))
        XCTAssertFalse(fileName.contains(".."))
        XCTAssertFalse(fileName.contains(":"))
        XCTAssertEqual(fileName.count, 64 + ".json".count)

        let written = directory
            .appendingPathComponent("local-posts", isDirectory: true)
            .appendingPathComponent(fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
        XCTAssertTrue(written.path.hasPrefix(directory.path))
        XCTAssertEqual(store.localPosts(forUserID: hostileID).map(\.id), ["safe"])
        XCTAssertTrue(store.localPosts(forUserID: "other").isEmpty)
    }

    func testDebouncedWritesCoalesceAndReadThroughReturnsLatestSnapshot() async throws {
        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0.2
        )

        try store.saveLocalPosts([Self.makePost(id: "v1")], forUserID: "joel")
        try store.saveLocalPosts([Self.makePost(id: "v2")], forUserID: "joel")
        try store.saveEngagementSnapshot(
            EngagementSnapshot(dismissedPostIDs: ["first"]),
            forUserID: "joel"
        )
        try store.saveEngagementSnapshot(
            EngagementSnapshot(dismissedPostIDs: ["second"]),
            forUserID: "joel"
        )

        XCTAssertEqual(store.localPosts(forUserID: "joel").map(\.id), ["v2"])
        XCTAssertEqual(store.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["second"])
        XCTAssertEqual(store.snapshotDiskWriteCountForTesting, 0)

        let postsFile = directory
            .appendingPathComponent("local-posts", isDirectory: true)
            .appendingPathComponent(try XCTUnwrap(SettingsStore.snapshotFileName(forUserID: "joel")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: postsFile.path))

        try await waitUntil(timeout: 5) {
            store.snapshotDiskWriteCountForTesting >= 2
        }

        XCTAssertEqual(store.snapshotDiskWriteCountForTesting, 2)
        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(reloaded.localPosts(forUserID: "joel").map(\.id), ["v2"])
        XCTAssertEqual(reloaded.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["second"])
    }

    func testFlushPendingWritesPersistsWithoutWaitingForDebounce() throws {
        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 30
        )
        try store.saveLocalPosts([Self.makePost(id: "flush-me")], forUserID: "joel")
        try store.saveEngagementSnapshot(
            EngagementSnapshot(dismissedPostIDs: ["flush-dismiss"]),
            forUserID: "joel"
        )
        XCTAssertEqual(store.snapshotDiskWriteCountForTesting, 0)

        store.flushPendingWrites()

        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(reloaded.localPosts(forUserID: "joel").map(\.id), ["flush-me"])
        XCTAssertEqual(reloaded.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["flush-dismiss"])
    }

    func testDeleteCancelsPendingDebouncedWriteSoClearedDataIsNotResurrected() async throws {
        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0.25
        )
        try store.saveLocalPosts([Self.makePost(id: "doomed")], forUserID: "joel")
        try store.saveEngagementSnapshot(
            EngagementSnapshot(dismissedPostIDs: ["doomed"]),
            forUserID: "joel"
        )
        store.deleteLocalPosts(forUserID: "joel")
        store.deleteEngagementSnapshot(forUserID: "joel")

        XCTAssertTrue(store.localPosts(forUserID: "joel").isEmpty)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "joel").dismissedPostIDs.isEmpty)

        try await waitUntil(timeout: 5) {
            !store.hasPendingSnapshotWritesForTesting
        }

        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertTrue(reloaded.localPosts(forUserID: "joel").isEmpty)
        XCTAssertTrue(reloaded.engagementSnapshot(forUserID: "joel").events.isEmpty)
        XCTAssertTrue(reloaded.engagementSnapshot(forUserID: "joel").dismissedPostIDs.isEmpty)
    }

    @MainActor
    func testSignOutFlushesPendingEngagementBeforeClearingMemory() async throws {
        MockURLProtocol.reset()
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

        let directory = makeTestSnapshotDirectory()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test"),
            storageDirectory: directory,
            debounceInterval: 30
        )
        let model = makeModel(settingsStore: store, secrets: secrets)
        try await signIn(model)
        let post = Self.makePost(id: "signout-dismiss", url: "https://example.com/signout-dismiss")
        model.posts = [post]
        model.dismissPost(post)

        XCTAssertEqual(store.snapshotDiskWriteCountForTesting, 0)
        await model.signOut()
        XCTAssertTrue(model.dismissedPostIDs.isEmpty)

        let reloaded = SettingsStore(
            secrets: InMemorySecretStore(),
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertTrue(reloaded.engagementSnapshot(forUserID: "joel").dismissedPostIDs.contains("signout-dismiss"))
    }

    @MainActor
    func testDismissPersistsEngagementOnce() async throws {
        MockURLProtocol.reset()
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test"),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        let model = makeModel(settingsStore: store, secrets: InMemorySecretStore())
        try await signIn(model)
        let before = store.engagementSnapshotSaveCountForTesting
        let post = Self.makePost(id: "once", url: "https://example.com/once")
        model.posts = [post]
        model.dismissPost(post)
        XCTAssertEqual(store.engagementSnapshotSaveCountForTesting, before + 1)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "joel").dismissedPostIDs.contains("once"))
    }

    func testNewerSaveWinsWhenOlderDiskWriteIsInFlight() async throws {
        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0.05
        )
        store.snapshotWriteDelayForTesting = 0.25

        try store.saveLocalPosts([Self.makePost(id: "older")], forUserID: "joel")
        try await waitUntil(timeout: 5) {
            store.snapshotDiskWriteCountForTesting == 0 && store.hasPendingSnapshotWritesForTesting
        }
        try await Task.sleep(for: .milliseconds(80))

        try store.saveLocalPosts([Self.makePost(id: "newer")], forUserID: "joel")
        store.flushPendingWrites()

        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(reloaded.localPosts(forUserID: "joel").map(\.id), ["newer"])
        XCTAssertEqual(store.localPosts(forUserID: "joel").map(\.id), ["newer"])
    }

    @MainActor
    func testPendingWritesForUserAStayIsolatedWhenUserBSignsIn() async throws {
        MockURLProtocol.reset()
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

        let directory = makeTestSnapshotDirectory()
        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(baseURLString: "https://sift.test"),
            storageDirectory: directory,
            debounceInterval: 30
        )
        let secrets = InMemorySecretStore()
        let model = makeModel(settingsStore: store, secrets: secrets)
        try await signInUser(model, userID: "user-a")
        let post = Self.makePost(id: "a-dismiss", url: "https://example.com/a-dismiss")
        model.posts = [post]
        model.dismissPost(post)
        XCTAssertTrue(store.hasPendingSnapshotWritesForTesting)

        await model.signOut()
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token-b",
            refreshToken: "test-refresh-token-b",
            userID: "user-b"
        )

        XCTAssertTrue(model.dismissedPostIDs.isEmpty)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "user-b").dismissedPostIDs.isEmpty)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "user-a").dismissedPostIDs.contains("a-dismiss"))

        store.flushPendingWrites()
        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertTrue(reloaded.engagementSnapshot(forUserID: "user-a").dismissedPostIDs.contains("a-dismiss"))
        XCTAssertTrue(reloaded.engagementSnapshot(forUserID: "user-b").dismissedPostIDs.isEmpty)
    }

    func testCorruptSnapshotJSONRecoversToEmptyAndOverwritesOnNextSave() throws {
        let directory = makeTestSnapshotDirectory()
        let fileName = try XCTUnwrap(SettingsStore.snapshotFileName(forUserID: "joel"))
        let postsDir = directory.appendingPathComponent("local-posts", isDirectory: true)
        let engagementDir = directory.appendingPathComponent("engagement", isDirectory: true)
        try FileManager.default.createDirectory(at: postsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: engagementDir, withIntermediateDirectories: true)
        try Data("{truncated".utf8).write(to: postsDir.appendingPathComponent(fileName))
        try Data(#"{"events":["#.utf8).write(to: engagementDir.appendingPathComponent(fileName))

        let store = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertTrue(store.localPosts(forUserID: "joel").isEmpty)
        XCTAssertTrue(store.engagementSnapshot(forUserID: "joel").events.isEmpty)

        try store.saveLocalPosts([Self.makePost(id: "recovered")], forUserID: "joel")
        try store.saveEngagementSnapshot(
            EngagementSnapshot(dismissedPostIDs: ["recovered"]),
            forUserID: "joel"
        )

        let reloaded = SettingsStore(
            persistence: InMemorySettingsPersistence(),
            storageDirectory: directory,
            debounceInterval: 0
        )
        XCTAssertEqual(reloaded.localPosts(forUserID: "joel").map(\.id), ["recovered"])
        XCTAssertEqual(reloaded.engagementSnapshot(forUserID: "joel").dismissedPostIDs, ["recovered"])
    }

    @MainActor
    private func signInUser(_ model: AppModel, userID: String) async throws {
        try await model.saveSettings(baseURLString: "https://sift.test")
        try await model.applyAuthenticatedSessionForTesting(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token",
            userID: userID
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "Condition not met before timeout", file: file, line: line)
    }

    private static func makePost(
        id: String,
        url: String = "https://example.com/local",
        summary: String = "Summary"
    ) -> Post {
        Post(
            id: id,
            platform: .web,
            url: URL(string: url)!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: summary,
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
    }
}
