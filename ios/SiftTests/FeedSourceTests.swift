import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class FeedSourceTests: XCTestCase {
    func testSourceKindMapsToPlatformBadgeAndPlaceholder() {
        XCTAssertEqual(SourceKind.x.platform, .x)
        XCTAssertEqual(SourceKind.hackernews.platform, .hackernews)
        XCTAssertEqual(SourceKind.youtube.platform, .youtube)
        XCTAssertEqual(SourceKind.x.displayName, "X")
        XCTAssertEqual(SourceKind.hackernews.displayName, "Hacker News")
        XCTAssertEqual(SourceKind.youtube.displayName, "YouTube")
        XCTAssertEqual(SourceKind.x.inputPlaceholder, "@handle or topic")
        XCTAssertEqual(SourceKind.hackernews.inputPlaceholder, "Top, Show HN, or topic")
        XCTAssertEqual(SourceKind.youtube.inputPlaceholder, "@channel or topic")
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

    func testHandleNormalizationAndDedupeKeys() throws {
        XCTAssertEqual(try FeedSource.validateIdentifier("  @karpathy  "), "@karpathy")
        XCTAssertEqual(try FeedSource.validateIdentifier("@  karpathy"), "@karpathy")
        XCTAssertEqual(try FeedSource.validateIdentifier("karpathy"), "karpathy")
        XCTAssertEqual(FeedSource.dedupeKey(for: "@karpathy"), FeedSource.dedupeKey(for: "karpathy"))
        XCTAssertEqual(FeedSource.dedupeKey(for: "Top"), FeedSource.dedupeKey(for: "top"))
        XCTAssertEqual(try FeedSource.validateIdentifier("  Show   HN  "), "Show HN")
    }

    func testFeedSourceCRUDAndPersistenceRoundTrip() throws {
        let suite = "sift.sources.crud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults))
        XCTAssertTrue(store.loadSources().isEmpty)

        let x = try store.addSource(kind: .x, identifier: "  @karpathy ")
        let hn = try store.addSource(kind: .hackernews, identifier: "Top")
        let yt = try store.addSource(kind: .youtube, identifier: "@mkbhd")
        XCTAssertEqual(x.identifier, "@karpathy")
        XCTAssertTrue(x.isEnabled)
        XCTAssertEqual(store.loadSources().map(\.identifier), ["@karpathy", "Top", "@mkbhd"])

        try store.toggleSource(id: hn.id)
        XCTAssertEqual(store.loadSources().first(where: { $0.id == hn.id })?.isEnabled, false)

        try store.deleteSource(id: yt.id)
        XCTAssertEqual(store.loadSources().map(\.id), [x.id, hn.id])

        let reloaded = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults))
        let sources = reloaded.loadSources()
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(sources[0].identifier, "@karpathy")
        XCTAssertEqual(sources[1].kind, .hackernews)
        XCTAssertEqual(sources[1].isEnabled, false)
    }

    func testUnsetAndCorruptedSourcesDefaultToEmptyArray() {
        let suite = "sift.sources.corrupt.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults))
        XCTAssertEqual(store.loadSources(), [])

        defaults.set(Data("not-json".utf8), forKey: UserDefaultsSettingsPersistence.feedSourcesKey)
        XCTAssertEqual(store.loadSources(), [])

        defaults.set("still-not-data", forKey: UserDefaultsSettingsPersistence.feedSourcesKey)
        XCTAssertEqual(store.loadSources(), [])

        defaults.set(Data(#"{"kind":"x"}"#.utf8), forKey: UserDefaultsSettingsPersistence.feedSourcesKey)
        XCTAssertEqual(store.loadSources(), [])
    }

    func testDuplicatePreventionIsPerKindAndCaseInsensitive() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence())

        _ = try store.addSource(kind: .x, identifier: "@karpathy")
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "karpathy")) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "  @Karpathy ")) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        _ = try store.addSource(kind: .hackernews, identifier: "Top")
        XCTAssertThrowsError(try store.addSource(kind: .hackernews, identifier: "top")) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        _ = try store.addSource(kind: .youtube, identifier: "@mkbhd")
        XCTAssertThrowsError(try store.addSource(kind: .youtube, identifier: "MKBHD")) { error in
            XCTAssertEqual(error as? FeedSourceError, .duplicate)
        }

        let shared = try store.addSource(kind: .hackernews, identifier: "karpathy")
        XCTAssertEqual(shared.kind, .hackernews)
        let youtubeShared = try store.addSource(kind: .youtube, identifier: "karpathy")
        XCTAssertEqual(youtubeShared.kind, .youtube)
        XCTAssertEqual(store.loadSources().count, 5)
    }

    func testAddSourceRejectsEmptyWhitespaceAndOverlongInput() {
        let store = SettingsStore(persistence: InMemorySettingsPersistence())
        XCTAssertThrowsError(try store.addSource(kind: .x, identifier: "   ")) { error in
            XCTAssertEqual(error as? FeedSourceError, .emptyIdentifier)
        }
        let tooLong = String(repeating: "z", count: FeedSource.maxIdentifierLength + 1)
        XCTAssertThrowsError(try store.addSource(kind: .youtube, identifier: tooLong)) { error in
            XCTAssertEqual(error as? FeedSourceError, .identifierTooLong)
        }
        XCTAssertTrue(store.loadSources().isEmpty)
    }

    func testSavedSourceCountIsCapped() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence())
        for index in 0..<FeedSource.maxSavedCount {
            _ = try store.addSource(kind: .x, identifier: "topic-\(index)")
        }
        XCTAssertEqual(store.loadSources().count, FeedSource.maxSavedCount)
        XCTAssertThrowsError(try store.addSource(kind: .hackernews, identifier: "overflow")) { error in
            XCTAssertEqual(error as? FeedSourceError, .limitReached)
        }
    }

    func testRemoveSourcesDeletesByOffsets() throws {
        let store = SettingsStore(persistence: InMemorySettingsPersistence())
        _ = try store.addSource(kind: .x, identifier: "one")
        _ = try store.addSource(kind: .hackernews, identifier: "two")
        _ = try store.addSource(kind: .youtube, identifier: "three")
        try store.removeSources(at: IndexSet([0, 2]))
        XCTAssertEqual(store.loadSources().map(\.identifier), ["two"])
    }

    @MainActor
    func testAppModelSourceMutationsPersistThroughSettingsStore() throws {
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence)
        let model = AppModel(settingsStore: store, secrets: secrets)

        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertEqual(model.sourceCountLabel, "0/0")

        let added = try model.addSource(kind: .x, identifier: "@sama")
        XCTAssertEqual(model.sources.map(\.identifier), ["@sama"])
        XCTAssertEqual(model.enabledSourceCount, 1)
        XCTAssertEqual(store.loadSources().map(\.id), [added.id])

        model.toggleSource(id: added.id)
        XCTAssertEqual(model.sources.first?.isEnabled, false)
        XCTAssertEqual(model.sourceCountLabel, "0/1")
        XCTAssertEqual(store.loadSources().first?.isEnabled, false)

        model.deleteSource(id: added.id)
        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertTrue(store.loadSources().isEmpty)

        _ = try model.addSource(kind: .hackernews, identifier: "Show HN")
        _ = try model.addSource(kind: .youtube, identifier: "@channel")
        model.removeSources(at: IndexSet(integer: 0))
        XCTAssertEqual(model.sources.map(\.kind), [.youtube])
        XCTAssertEqual(store.loadSources().map(\.identifier), ["@channel"])

        let reloaded = AppModel(settingsStore: store, secrets: secrets)
        XCTAssertEqual(reloaded.sources.map(\.identifier), ["@channel"])
    }
}
