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

func makeTestSnapshotDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("sift-snapshot-tests", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
func makeModel(
    settingsStore: SettingsStore? = nil,
    secrets: InMemorySecretStore? = nil,
    refreshPollInterval: TimeInterval = 5,
    refreshSafetyTimeout: TimeInterval = 90,
    refreshClock: any RefreshClock = ControllableRefreshClock(),
    feedSourceFetcher: (any FeedSourceFetching)? = nil,
    youtubeHandleChannelIDStore: any YouTubeHandleChannelIDStoring = InMemoryYouTubeHandleChannelIDStore(),
    decisionEngine: (any PostDecisionEngine)? = nil
) -> AppModel {
    let secrets = secrets ?? InMemorySecretStore()
    let store = settingsStore ?? SettingsStore(
        secrets: secrets,
        persistence: InMemorySettingsPersistence(),
        storageDirectory: makeTestSnapshotDirectory(),
        debounceInterval: 0
    )
    if let decisionEngine {
        return AppModel(
            settingsStore: store,
            secrets: secrets,
            session: MockURLProtocol.makeSession(),
            refreshPollInterval: refreshPollInterval,
            refreshSafetyTimeout: refreshSafetyTimeout,
            refreshClock: refreshClock,
            feedSourceFetcher: feedSourceFetcher,
            youtubeHandleChannelIDStore: youtubeHandleChannelIDStore,
            decisionEngine: decisionEngine
        )
    }
    return AppModel(
        settingsStore: store,
        secrets: secrets,
        session: MockURLProtocol.makeSession(),
        refreshPollInterval: refreshPollInterval,
        refreshSafetyTimeout: refreshSafetyTimeout,
        refreshClock: refreshClock,
        feedSourceFetcher: feedSourceFetcher,
        youtubeHandleChannelIDStore: youtubeHandleChannelIDStore
    )
}

@MainActor
func makeModel(
    fetcher: any FeedSourceFetching,
    engine: any PostDecisionEngine,
    settingsStore: SettingsStore? = nil,
    secrets: InMemorySecretStore? = nil,
    refreshClock: any RefreshClock = SystemRefreshClock()
) -> AppModel {
    makeModel(
        settingsStore: settingsStore,
        secrets: secrets,
        refreshClock: refreshClock,
        feedSourceFetcher: fetcher,
        decisionEngine: engine
    )
}

@MainActor
func signIn(_ model: AppModel, baseURLString: String = "https://sift.test") async throws {
    try await model.saveSettings(baseURLString: baseURLString)
    try await model.applyAuthenticatedSessionForTesting(
        accessToken: "test-access-token",
        refreshToken: "test-refresh-token"
    )
}

@MainActor
func waitUntil(
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        await Task.yield()
    }
    XCTAssertTrue(condition(), file: file, line: line)
}

@MainActor
func waitForPendingSleep(
    _ clock: ControllableRefreshClock,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    await waitUntil(file: file, line: line) { clock.pendingSleepCount > 0 }
    XCTAssertGreaterThan(clock.pendingSleepCount, 0, file: file, line: line)
}

func feedJSON(
    id: String,
    summary: String = "Summary",
    nextCursor: String? = nil,
    publishedAt: String = "2026-12-25T12:00:00Z"
) -> String {
    feedJSON(ids: [id], summary: summary, nextCursor: nextCursor, publishedAt: publishedAt)
}

func feedJSON(
    ids: [String],
    summary: String = "Summary",
    platform: String = "web",
    nextCursor: String? = nil,
    publishedAt: String = "2026-12-25T12:00:00Z"
) -> String {
    feedJSON(
        posts: ids.map { id in
            (
                id: id,
                url: "https://example.com/\(id)",
                publishedAt: publishedAt
            )
        },
        summary: summary,
        platform: platform,
        nextCursor: nextCursor
    )
}

func feedJSON(id: String, url: String, nextCursor: String? = nil) -> String {
    feedJSON(posts: [(id: id, url: url, publishedAt: "2026-12-25T12:00:00Z")], nextCursor: nextCursor)
}

func feedJSON(
    posts: [(id: String, url: String, publishedAt: String)],
    summary: String = "Summary",
    platform: String = "web",
    nextCursor: String? = nil
) -> String {
    let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
    let encoded = posts.map { post in
        """
        {
          "id": "\(post.id)",
          "platform": "\(platform)",
          "url": "\(post.url)",
          "author_name": "Ada",
          "author_handle": "@ada",
          "summary": "\(summary)",
          "tags": [],
          "published_at": "\(post.publishedAt)",
          "curated_at": "2026-12-26T02:20:00Z"
        }
        """
    }.joined(separator: ",")
    return """
    {
      "posts": [
        \(encoded)
      ],
      "next_cursor": \(cursor)
    }
    """
}
