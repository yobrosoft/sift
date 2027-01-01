#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

public struct AppSettings: Equatable, Sendable {
    public var baseURLString: String

    public init(baseURLString: String = SiftAPIConfiguration.defaultBaseURLString) {
        self.baseURLString = baseURLString
    }

    public var isConfigured: Bool {
        (try? SiftAPIConfiguration.parse(baseURLString: baseURLString)) != nil
    }
}

public protocol SettingsPersisting: AnyObject {
    var baseURLString: String { get set }
    var decisionModelModeRawValue: String? { get set }
    func feedSourcesData(forUserID userID: String) -> Data?
    func setFeedSourcesData(_ data: Data?, forUserID userID: String)
    func localPostsData(forUserID userID: String) -> Data?
    func setLocalPostsData(_ data: Data?, forUserID userID: String)
    func engagementData(forUserID userID: String) -> Data?
    func setEngagementData(_ data: Data?, forUserID userID: String)
    func xRefreshCadenceRawValue(forUserID userID: String) -> String?
    func setXRefreshCadenceRawValue(_ rawValue: String?, forUserID userID: String)
    func lastXRefreshAt(forUserID userID: String) -> Date?
    func setLastXRefreshAt(_ date: Date?, forUserID userID: String)
    func xSpendSettingsData(forUserID userID: String) -> Data?
    func setXSpendSettingsData(_ data: Data?, forUserID userID: String)
}

/// Per-user X fetch and spend controls. Missing keys decode to the current defaults.
public struct XSpendSettings: Codable, Equatable, Sendable {
    public static let allowedDailyPostReadCaps = [50, 100, 200, 500]
    public static let allowedPostsPerBatch = [10, 15, 25, 50]
    public static let allowedBatchesPerRefresh = [1, 2, 3, 4]
    public static let allowedMaxGeneratedXSources = [0, 3, 5, 10]
    public static let defaultPostsPerBatch = 15
    public static let defaultBatchesPerRefresh = 4
    public static let defaultMaxGeneratedXSources = 5

    public var paused: Bool
    /// `nil` means the daily cap is Off.
    public var dailyPostReadCap: Int?
    public var postsPerBatch: Int
    public var batchesPerRefresh: Int
    public var maxGeneratedXSources: Int
    public var includeReplyParents: Bool
    public var includeMedia: Bool

    public static let `default` = XSpendSettings()

    public init(
        paused: Bool = false,
        dailyPostReadCap: Int? = nil,
        postsPerBatch: Int = XSpendSettings.defaultPostsPerBatch,
        batchesPerRefresh: Int = XSpendSettings.defaultBatchesPerRefresh,
        maxGeneratedXSources: Int = XSpendSettings.defaultMaxGeneratedXSources,
        includeReplyParents: Bool = true,
        includeMedia: Bool = true
    ) {
        self.paused = paused
        self.dailyPostReadCap = Self.resolvedDailyPostReadCap(dailyPostReadCap)
        self.postsPerBatch = Self.clampedPostsPerBatch(postsPerBatch)
        self.batchesPerRefresh = Self.clampedBatchesPerRefresh(batchesPerRefresh)
        self.maxGeneratedXSources = Self.clampedMaxGeneratedXSources(maxGeneratedXSources)
        self.includeReplyParents = includeReplyParents
        self.includeMedia = includeMedia
    }

    enum CodingKeys: String, CodingKey {
        case paused
        case dailyPostReadCap
        case postsPerBatch
        case batchesPerRefresh
        case maxGeneratedXSources
        case includeReplyParents
        case includeMedia
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        dailyPostReadCap = Self.resolvedDailyPostReadCap(
            try container.decodeIfPresent(Int.self, forKey: .dailyPostReadCap)
        )
        postsPerBatch = Self.clampedPostsPerBatch(
            try container.decodeIfPresent(Int.self, forKey: .postsPerBatch) ?? Self.defaultPostsPerBatch
        )
        batchesPerRefresh = Self.clampedBatchesPerRefresh(
            try container.decodeIfPresent(Int.self, forKey: .batchesPerRefresh) ?? Self.defaultBatchesPerRefresh
        )
        maxGeneratedXSources = Self.clampedMaxGeneratedXSources(
            try container.decodeIfPresent(Int.self, forKey: .maxGeneratedXSources) ?? Self.defaultMaxGeneratedXSources
        )
        includeReplyParents = try container.decodeIfPresent(Bool.self, forKey: .includeReplyParents) ?? true
        includeMedia = try container.decodeIfPresent(Bool.self, forKey: .includeMedia) ?? true
    }

    public static func resolvedDailyPostReadCap(_ raw: Int?) -> Int? {
        guard let raw, allowedDailyPostReadCaps.contains(raw) else { return nil }
        return raw
    }

    public static func clampedPostsPerBatch(_ raw: Int) -> Int {
        XFetchLimits.clampedMaxResults(raw)
    }

    public static func clampedBatchesPerRefresh(_ raw: Int) -> Int {
        min(max(raw, 1), XFetchLimits.maxBatchesPerRefresh)
    }

    public static func clampedMaxGeneratedXSources(_ raw: Int) -> Int {
        min(max(raw, 0), 10)
    }
}

public final class UserDefaultsSettingsPersistence: SettingsPersisting {
    public static let baseURLKey = "sift.backendBaseURL"
    public static let decisionModelModeKey = "sift.decisionModelMode"
    public static let feedSourcesKeyPrefix = "sift.feedSources."
    public static let localPostsKeyPrefix = "sift.localPosts."
    public static let engagementKeyPrefix = "sift.engagement."
    public static let xRefreshCadenceKeyPrefix = "sift.xRefreshCadence."
    public static let lastXRefreshAtKeyPrefix = "sift.xLastRefreshAt."
    public static let xSpendSettingsKeyPrefix = "sift.xSpendSettings."

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var baseURLString: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.string(forKey: Self.baseURLKey) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.baseURLKey)
        }
    }

    public var decisionModelModeRawValue: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.string(forKey: Self.decisionModelModeKey)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let newValue {
                defaults.set(newValue, forKey: Self.decisionModelModeKey)
            } else {
                defaults.removeObject(forKey: Self.decisionModelModeKey)
            }
        }
    }

    public static func feedSourcesKey(forUserID userID: String) -> String {
        feedSourcesKeyPrefix + userID
    }

    public static func localPostsKey(forUserID userID: String) -> String {
        localPostsKeyPrefix + userID
    }

    public static func engagementKey(forUserID userID: String) -> String {
        engagementKeyPrefix + userID
    }

    public static func xRefreshCadenceKey(forUserID userID: String) -> String {
        xRefreshCadenceKeyPrefix + userID
    }

    public static func lastXRefreshAtKey(forUserID userID: String) -> String {
        lastXRefreshAtKeyPrefix + userID
    }

    public static func xSpendSettingsKey(forUserID userID: String) -> String {
        xSpendSettingsKeyPrefix + userID
    }

    public func feedSourcesData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.feedSourcesKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return defaults.data(forKey: key)
    }

    public func setFeedSourcesData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.feedSourcesKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func localPostsData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.localPostsKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return defaults.data(forKey: key)
    }

    public func setLocalPostsData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.localPostsKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func engagementData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.engagementKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return defaults.data(forKey: key)
    }

    public func setEngagementData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.engagementKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func xRefreshCadenceRawValue(forUserID userID: String) -> String? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xRefreshCadenceKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return defaults.string(forKey: key)
    }

    public func setXRefreshCadenceRawValue(_ rawValue: String?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xRefreshCadenceKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let rawValue {
            defaults.set(rawValue, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func lastXRefreshAt(forUserID userID: String) -> Date? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.lastXRefreshAtKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard defaults.object(forKey: key) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: key))
    }

    public func setLastXRefreshAt(_ date: Date?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.lastXRefreshAtKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func xSpendSettingsData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xSpendSettingsKeyPrefix) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return defaults.data(forKey: key)
    }

    public func setXSpendSettingsData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xSpendSettingsKeyPrefix) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func storageKey(forUserID userID: String, prefix: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return prefix + trimmed
    }
}

public final class InMemorySettingsPersistence: SettingsPersisting {
    private let lock = NSLock()
    private var storedBaseURLString: String
    private var storedDecisionModelModeRawValue: String?
    private var feedSourcesByUserID: [String: Data]
    private var localPostsByUserID: [String: Data]
    private var engagementByUserID: [String: Data]
    private var xRefreshCadenceByUserID: [String: String]
    private var lastXRefreshAtByUserID: [String: Date]
    private var xSpendSettingsByUserID: [String: Data]

    public var baseURLString: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedBaseURLString
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedBaseURLString = newValue
        }
    }

    public var decisionModelModeRawValue: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedDecisionModelModeRawValue
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedDecisionModelModeRawValue = newValue
        }
    }

    public init(
        baseURLString: String = "",
        decisionModelModeRawValue: String? = nil,
        feedSourcesByUserID: [String: Data] = [:],
        localPostsByUserID: [String: Data] = [:],
        engagementByUserID: [String: Data] = [:],
        xRefreshCadenceByUserID: [String: String] = [:],
        lastXRefreshAtByUserID: [String: Date] = [:],
        xSpendSettingsByUserID: [String: Data] = [:]
    ) {
        self.storedBaseURLString = baseURLString
        self.storedDecisionModelModeRawValue = decisionModelModeRawValue
        self.feedSourcesByUserID = feedSourcesByUserID
        self.localPostsByUserID = localPostsByUserID
        self.engagementByUserID = engagementByUserID
        self.xRefreshCadenceByUserID = xRefreshCadenceByUserID
        self.lastXRefreshAtByUserID = lastXRefreshAtByUserID
        self.xSpendSettingsByUserID = xSpendSettingsByUserID
    }

    public func feedSourcesData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return feedSourcesByUserID[trimmed]
    }

    public func setFeedSourcesData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            feedSourcesByUserID[trimmed] = data
        } else {
            feedSourcesByUserID.removeValue(forKey: trimmed)
        }
    }

    public func localPostsData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return localPostsByUserID[trimmed]
    }

    public func setLocalPostsData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            localPostsByUserID[trimmed] = data
        } else {
            localPostsByUserID.removeValue(forKey: trimmed)
        }
    }

    public func engagementData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return engagementByUserID[trimmed]
    }

    public func setEngagementData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            engagementByUserID[trimmed] = data
        } else {
            engagementByUserID.removeValue(forKey: trimmed)
        }
    }

    public func xRefreshCadenceRawValue(forUserID userID: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return xRefreshCadenceByUserID[trimmed]
    }

    public func setXRefreshCadenceRawValue(_ rawValue: String?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let rawValue {
            xRefreshCadenceByUserID[trimmed] = rawValue
        } else {
            xRefreshCadenceByUserID.removeValue(forKey: trimmed)
        }
    }

    public func lastXRefreshAt(forUserID userID: String) -> Date? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return lastXRefreshAtByUserID[trimmed]
    }

    public func setLastXRefreshAt(_ date: Date?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let date {
            lastXRefreshAtByUserID[trimmed] = date
        } else {
            lastXRefreshAtByUserID.removeValue(forKey: trimmed)
        }
    }

    public func xSpendSettingsData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return xSpendSettingsByUserID[trimmed]
    }

    public func setXSpendSettingsData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let data {
            xSpendSettingsByUserID[trimmed] = data
        } else {
            xSpendSettingsByUserID.removeValue(forKey: trimmed)
        }
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let legacyAPIKeyAccount = "sift.apiKey"
    public static let defaultSnapshotDebounceInterval: TimeInterval = 1.5

    public static var defaultSnapshotStorageDirectory: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("Sift", isDirectory: true)
    }

    private let persistence: SettingsPersisting
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let snapshots: DebouncedSnapshotFileStore

    public init(
        persistence: SettingsPersisting,
        storageDirectory: URL = SettingsStore.defaultSnapshotStorageDirectory,
        debounceInterval: TimeInterval = SettingsStore.defaultSnapshotDebounceInterval
    ) {
        self.persistence = persistence
        self.snapshots = DebouncedSnapshotFileStore(
            storageDirectory: storageDirectory,
            debounceInterval: debounceInterval,
            persistence: persistence
        )
    }

    public init(
        secrets: SecretStore,
        persistence: SettingsPersisting,
        storageDirectory: URL = SettingsStore.defaultSnapshotStorageDirectory,
        debounceInterval: TimeInterval = SettingsStore.defaultSnapshotDebounceInterval
    ) {
        self.persistence = persistence
        self.snapshots = DebouncedSnapshotFileStore(
            storageDirectory: storageDirectory,
            debounceInterval: debounceInterval,
            persistence: persistence
        )
        try? secrets.remove(account: Self.legacyAPIKeyAccount)
    }

    /// Writes any pending local-post and engagement snapshots immediately.
    public func flushPendingWrites() {
        snapshots.flushPendingWrites()
    }

    func deleteLocalPosts(forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        snapshots.delete(.localPosts, userID: trimmed)
    }

    func deleteEngagementSnapshot(forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        snapshots.delete(.engagement, userID: trimmed)
    }

    /// Deterministic on-disk filename for a user snapshot. The digest keeps
    /// arbitrary user IDs from affecting the path.
    public static func snapshotFileName(forUserID userID: String) -> String? {
        DebouncedSnapshotFileStore.fileName(forUserID: userID)
    }

    public var snapshotDiskWriteCountForTesting: Int {
        snapshots.diskWriteCountForTesting
    }

    public var engagementSnapshotSaveCountForTesting: Int {
        snapshots.engagementSaveCountForTesting
    }

    var snapshotWriteDelayForTesting: TimeInterval {
        get { snapshots.writeDelayForTesting }
        set { snapshots.writeDelayForTesting = newValue }
    }

    var hasPendingSnapshotWritesForTesting: Bool {
        snapshots.hasPendingWrites
    }

    public func load() throws -> AppSettings {
        AppSettings(baseURLString: SiftAPIConfiguration.resolvedBaseURLString(persistence.baseURLString))
    }

    public func save(_ settings: AppSettings) throws {
        let trimmed = settings.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || SiftAPIConfiguration.isDefaultBaseURL(trimmed) {
            persistence.baseURLString = ""
        } else {
            persistence.baseURLString = trimmed
        }
    }

    public func loadDecisionModelMode() -> DecisionModelMode {
        DecisionModelMode.resolved(from: persistence.decisionModelModeRawValue)
    }

    public func saveDecisionModelMode(_ mode: DecisionModelMode) {
        persistence.decisionModelModeRawValue = mode.rawValue
    }

    public func feedSources(forUserID userID: String) -> [FeedSource] {
        guard let data = persistence.feedSourcesData(forUserID: userID), !data.isEmpty else {
            return []
        }
        return decodeFeedSources(from: data)
    }

    public func saveFeedSources(_ sources: [FeedSource], forUserID userID: String) throws {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        persistence.setFeedSourcesData(try encoder.encode(sources), forUserID: trimmed)
    }

    public func localPosts(forUserID userID: String) -> [Post] {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return snapshots.localPosts(forUserID: trimmed)
    }

    public func saveLocalPosts(_ posts: [Post], forUserID userID: String) throws {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let bounded = Array(posts.prefix(DecisionEngineLimits.maxLocalPosts))
        snapshots.saveLocalPosts(bounded, forUserID: trimmed)
    }

    public func engagementSnapshot(forUserID userID: String) -> EngagementSnapshot {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        return snapshots.engagementSnapshot(forUserID: trimmed)
    }

    public func saveEngagementSnapshot(_ snapshot: EngagementSnapshot, forUserID userID: String) throws {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        snapshots.saveEngagementSnapshot(Self.bounded(snapshot), forUserID: trimmed)
    }

    public func xRefreshCadence(forUserID userID: String) -> XRefreshCadence {
        XRefreshCadence.resolved(from: persistence.xRefreshCadenceRawValue(forUserID: userID))
    }

    public func saveXRefreshCadence(_ cadence: XRefreshCadence, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        persistence.setXRefreshCadenceRawValue(cadence.rawValue, forUserID: trimmed)
    }

    public func lastXRefreshAt(forUserID userID: String) -> Date? {
        persistence.lastXRefreshAt(forUserID: userID)
    }

    public func saveLastXRefreshAt(_ date: Date?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        persistence.setLastXRefreshAt(date, forUserID: trimmed)
    }

    public func xSpendSettings(forUserID userID: String) -> XSpendSettings {
        guard let data = persistence.xSpendSettingsData(forUserID: userID), !data.isEmpty else {
            return .default
        }
        return (try? decoder.decode(XSpendSettings.self, from: data)) ?? .default
    }

    public func saveXSpendSettings(_ settings: XSpendSettings, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let resolved = XSpendSettings(
            paused: settings.paused,
            dailyPostReadCap: settings.dailyPostReadCap,
            postsPerBatch: settings.postsPerBatch,
            batchesPerRefresh: settings.batchesPerRefresh,
            maxGeneratedXSources: settings.maxGeneratedXSources,
            includeReplyParents: settings.includeReplyParents,
            includeMedia: settings.includeMedia
        )
        persistence.setXSpendSettingsData(try? encoder.encode(resolved), forUserID: trimmed)
    }

    public func maxGeneratedXSources(forUserID userID: String) -> Int {
        xSpendSettings(forUserID: userID).maxGeneratedXSources
    }

    public static func bounded(_ snapshot: EngagementSnapshot) -> EngagementSnapshot {
        let events = Array(snapshot.events.suffix(EngagementLimits.maxEvents))
        let persistedDismissedIDs = Set(
            snapshot.dismissedLeadIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let ledger = LeadLedger(
            leads: snapshot.leads,
            dismissedIDs: persistedDismissedIDs,
            youtubeChannelAliases: snapshot.youtubeChannelAliases
        )
        let dismissedPosts = Array(
            snapshot.dismissedPostIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .suffix(EngagementLimits.maxDismissedPosts)
        )
        var seenCanonicalURLs = Set<String>()
        var dismissedCanonicalURLs: [String] = []
        for raw in snapshot.dismissedCanonicalURLs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = recanonicalizedDismissedURL(trimmed)
            guard seenCanonicalURLs.insert(key).inserted else { continue }
            dismissedCanonicalURLs.append(key)
        }
        dismissedCanonicalURLs = Array(dismissedCanonicalURLs.suffix(EngagementLimits.maxDismissedCanonicalURLs))
        let dismissedLeadIDs = Array(ledger.dismissedIDs).sorted()
        return EngagementSnapshot(
            events: events,
            leads: ledger.leads,
            dismissedPostIDs: dismissedPosts,
            dismissedCanonicalURLs: dismissedCanonicalURLs,
            dismissedLeadIDs: Array(dismissedLeadIDs.prefix(EngagementLimits.maxDismissedLeads)),
            youtubeChannelAliases: ledger.youtubeChannelAliases,
            schedulerPreset: snapshot.schedulerPreset
        )
    }

    /// Re-run URL canonicalization on persisted dismissal keys so upgrades pick
    /// up new rules such as X status URLs collapsing onto `/i/status/<id>`.
    /// Non-canonicalizable values are kept as stored.
    private static func recanonicalizedDismissedURL(_ raw: String) -> String {
        CanonicalURL.key(parsing: raw) ?? raw
    }

    @discardableResult
    public func addSource(
        kind: SourceKind,
        identifier: String,
        forUserID userID: String,
        origin: SourceOrigin = .manual,
        youtubeAliases: [String: String] = [:]
    ) throws -> FeedSource {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else {
            throw FeedSourceError.notSignedIn
        }
        let display = try FeedSource.validateIdentifier(identifier)
        var sources = feedSources(forUserID: trimmedUserID)
        guard sources.count < FeedSource.maxSavedCount else {
            throw FeedSourceError.limitReached
        }
        let key = FeedSource.normalizedIdentifier(for: display)
        if let existingIndex = sources.firstIndex(where: { existing in
            guard existing.kind == kind else { return false }
            if FeedSource.normalizedIdentifier(for: existing.identifier) == key {
                return true
            }
            guard kind == .youtube else { return false }
            return !LeadSourcePromotion.youtubeAliasKeys(for: existing.identifier, aliases: youtubeAliases)
                .isDisjoint(with: LeadSourcePromotion.youtubeAliasKeys(for: display, aliases: youtubeAliases))
        }) {
            guard sources[existingIndex].isArchived else {
                throw FeedSourceError.duplicate
            }
            return try reviveArchivedSource(
                at: existingIndex,
                sources: sources,
                origin: origin,
                forUserID: trimmedUserID
            )
        }
        if origin == .generated {
            let activeCount = sources.filter { !$0.isArchived }.count
            let generatedActive = sources.filter { $0.origin == .generated && !$0.isArchived }.count
            guard LeadSourcePromotion.canPromote(
                currentSourceCount: activeCount,
                generatedSourceCount: generatedActive,
                kind: kind,
                generatedXSourceCount: LeadSourcePromotion.generatedXSourceCount(in: sources),
                maxGeneratedXSources: maxGeneratedXSources(forUserID: trimmedUserID)
            ) else {
                throw FeedSourceError.limitReached
            }
        } else {
            sources = SourceArchiver.makeRoomForActive(sources)
            if sources.filter({ !$0.isArchived }).count >= FeedSource.maxActiveCount {
                throw FeedSourceError.limitReached
            }
        }
        let now = Date()
        let source = FeedSource(
            kind: kind,
            identifier: display,
            isEnabled: true,
            origin: origin,
            lastEngagedAt: now,
            lastDecayedAt: now
        )
        sources.append(source)
        try saveFeedSources(sources, forUserID: trimmedUserID)
        return source
    }

    @discardableResult
    public func maintainFeedSources(forUserID userID: String, now: Date = Date()) throws -> [FeedSource] {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else { return [] }
        let current = feedSources(forUserID: trimmedUserID)
        let maintained = SourceArchiver.maintain(current, now: now)
        if maintained != current {
            try saveFeedSources(maintained, forUserID: trimmedUserID)
        }
        return maintained
    }

    public func markSourcesFetched(
        ids: Set<UUID>,
        at date: Date,
        forUserID userID: String
    ) throws {
        try applySuccessfulFetches(
            ids: ids,
            validatorsBySourceID: [:],
            at: date,
            forUserID: userID
        )
    }

    public func applySuccessfulFetches(
        ids: Set<UUID>,
        validatorsBySourceID: [UUID: SourceHTTPValidators],
        at date: Date,
        forUserID userID: String
    ) throws {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty, !ids.isEmpty || !validatorsBySourceID.isEmpty else { return }
        var sources = feedSources(forUserID: trimmedUserID)
        var changed = false
        for index in sources.indices {
            let id = sources[index].id
            if ids.contains(id) {
                sources[index].lastFetchedAt = date
                sources[index].fetchCount += 1
                changed = true
            }
            if let validators = validatorsBySourceID[id] {
                sources[index].applyHTTPValidators(validators)
                changed = true
            }
        }
        if changed {
            try saveFeedSources(sources, forUserID: trimmedUserID)
        }
    }

    public func clearSourceHTTPValidators(forUserID userID: String) throws {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else { return }
        var sources = feedSources(forUserID: trimmedUserID)
        var changed = false
        for index in sources.indices where sources[index].etag != nil || sources[index].lastModified != nil {
            sources[index].clearHTTPValidators()
            changed = true
        }
        if changed {
            try saveFeedSources(sources, forUserID: trimmedUserID)
        }
    }

    public func applySourceEngagement(
        matching post: Post,
        positive: Bool,
        at date: Date,
        forUserID userID: String,
        youtubeAliases: [String: String] = [:]
    ) throws {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else { return }
        var sources = feedSources(forUserID: trimmedUserID)
        var changed = false
        for index in sources.indices where SourceAffinity.matches(
            sources[index],
            post: post,
            youtubeAliases: youtubeAliases
        ) {
            if positive {
                sources[index].affinityScore = SourceMaintenance.boostAffinity(sources[index].affinityScore)
                sources[index].lastEngagedAt = date
                sources[index].lastDecayedAt = date
                if sources[index].isArchived, sources[index].origin == .generated {
                    let activeCount = sources.filter { !$0.isArchived }.count
                    let generatedActive = sources.filter { $0.origin == .generated && !$0.isArchived }.count
                    if LeadSourcePromotion.canPromote(
                        currentSourceCount: activeCount,
                        generatedSourceCount: generatedActive,
                        kind: sources[index].kind,
                        generatedXSourceCount: LeadSourcePromotion.generatedXSourceCount(in: sources),
                        maxGeneratedXSources: maxGeneratedXSources(forUserID: trimmedUserID)
                    ) {
                        sources[index].isArchived = false
                        sources[index].isEnabled = true
                    }
                }
            } else {
                sources[index].affinityScore = SourceMaintenance.penalizeAffinity(sources[index].affinityScore)
            }
            changed = true
        }
        if changed {
            let maintained = SourceArchiver.enforceActiveCap(sources)
            try saveFeedSources(maintained, forUserID: trimmedUserID)
        }
    }

    private func reviveArchivedSource(
        at index: Int,
        sources: [FeedSource],
        origin: SourceOrigin,
        forUserID userID: String
    ) throws -> FeedSource {
        var next = sources
        if origin == .manual {
            next = SourceArchiver.makeRoomForActive(next)
            if next.filter({ !$0.isArchived }).count >= FeedSource.maxActiveCount {
                throw FeedSourceError.limitReached
            }
        } else if origin == .generated || next[index].origin == .generated {
            let activeCount = next.filter { !$0.isArchived }.count
            let generatedActive = next.filter { $0.origin == .generated && !$0.isArchived }.count
            guard LeadSourcePromotion.canPromote(
                currentSourceCount: activeCount,
                generatedSourceCount: generatedActive,
                kind: next[index].kind,
                generatedXSourceCount: LeadSourcePromotion.generatedXSourceCount(in: next),
                maxGeneratedXSources: maxGeneratedXSources(forUserID: userID)
            ) else {
                throw FeedSourceError.limitReached
            }
        } else {
            next = SourceArchiver.makeRoomForActive(next)
            if next.filter({ !$0.isArchived }).count >= FeedSource.maxActiveCount {
                throw FeedSourceError.limitReached
            }
        }
        let now = Date()
        next[index].isArchived = false
        next[index].isEnabled = true
        next[index].origin = origin == .manual ? .manual : next[index].origin
        next[index].affinityScore = FeedSource.defaultAffinity(for: next[index].origin)
        next[index].lastEngagedAt = now
        next[index].lastDecayedAt = now
        try saveFeedSources(next, forUserID: userID)
        return next[index]
    }

    public func toggleSource(id: UUID, forUserID userID: String) throws {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else {
            throw FeedSourceError.notSignedIn
        }
        var sources = feedSources(forUserID: trimmedUserID)
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        sources[index].isEnabled.toggle()
        if sources[index].isEnabled, sources[index].isArchived {
            let generatedXCount = LeadSourcePromotion.generatedXSourceCount(in: sources)
            let generatedXBlocked = sources[index].origin == .generated
                && sources[index].kind == .x
                && generatedXCount >= maxGeneratedXSources(forUserID: trimmedUserID)
            if generatedXBlocked {
                sources[index].isEnabled = false
                try saveFeedSources(sources, forUserID: trimmedUserID)
                throw FeedSourceError.limitReached
            }
            sources = SourceArchiver.makeRoomForActive(sources)
            guard let refreshed = sources.firstIndex(where: { $0.id == id }) else {
                throw FeedSourceError.notFound
            }
            if sources.filter({ !$0.isArchived }).count >= FeedSource.maxActiveCount,
               sources[refreshed].origin == .generated {
                sources[refreshed].isEnabled = false
                try saveFeedSources(sources, forUserID: trimmedUserID)
                throw FeedSourceError.limitReached
            } else {
                sources[refreshed].isArchived = false
                sources[refreshed].lastEngagedAt = Date()
                sources[refreshed].lastDecayedAt = sources[refreshed].lastEngagedAt
            }
        }
        try saveFeedSources(sources, forUserID: trimmedUserID)
    }

    public func deleteSource(id: UUID, forUserID userID: String) throws {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else {
            throw FeedSourceError.notSignedIn
        }
        var sources = feedSources(forUserID: trimmedUserID)
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        sources.remove(at: index)
        try saveFeedSources(sources, forUserID: trimmedUserID)
    }

    @discardableResult
    public func updateSource(id: UUID, identifier: String, forUserID userID: String) throws -> FeedSource {
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserID.isEmpty else {
            throw FeedSourceError.notSignedIn
        }
        let display = try FeedSource.validateIdentifier(identifier)
        var sources = feedSources(forUserID: trimmedUserID)
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        let key = FeedSource.normalizedIdentifier(for: display)
        if sources.contains(where: {
            $0.id != id && $0.kind == sources[index].kind && FeedSource.normalizedIdentifier(for: $0.identifier) == key
        }) {
            throw FeedSourceError.duplicate
        }
        if FeedSource.normalizedIdentifier(for: sources[index].identifier)
            != FeedSource.normalizedIdentifier(for: display) {
            sources[index].clearHTTPValidators()
        }
        sources[index].identifier = display
        try saveFeedSources(sources, forUserID: trimmedUserID)
        return sources[index]
    }

    private func decodeFeedSources(from data: Data) -> [FeedSource] {
        if let decoded = try? decoder.decode([LossyFeedSource].self, from: data) {
            return decoded.compactMap(\.value)
        }
        return []
    }
}

private struct LossyFeedSource: Decodable {
    let value: FeedSource?

    init(from decoder: Decoder) throws {
        value = try? FeedSource(from: decoder)
    }
}

private struct LossyPost: Decodable {
    let value: Post?

    init(from decoder: Decoder) throws {
        value = try? Post(from: decoder)
    }
}

/// File-backed local-post and engagement snapshots with a read-through cache
/// and coalesced, generation-checked disk writes.
private final class DebouncedSnapshotFileStore: @unchecked Sendable {
    enum Kind: String {
        case localPosts
        case engagement

        var directoryName: String {
            switch self {
            case .localPosts: return "local-posts"
            case .engagement: return "engagement"
            }
        }
    }

    private struct Key: Hashable {
        var kind: Kind
        var userID: String
    }

    private struct Slot {
        var loaded = false
        var localPosts: [Post] = []
        var engagement: EngagementSnapshot = .empty
        var pending: Pending?
        var generation: UInt64 = 0
        var dirty = false
        var legacyCleanupNeeded = true
    }

    private enum Pending {
        case localPosts([Post])
        case engagement(EngagementSnapshot)
        case deleted
    }

    private let storageDirectory: URL
    private let debounceInterval: TimeInterval
    private let persistence: SettingsPersisting
    private let lock = NSLock()
    private let ioQueueKey = DispatchSpecificKey<UInt8>()
    private let ioQueue: DispatchQueue
    private var slots: [Key: Slot] = [:]
    private var debounceTasks: [Key: Task<Void, Never>] = [:]
    private var diskWriteCount = 0
    private var engagementSaveCount = 0
    var writeDelayForTesting: TimeInterval = 0

    var diskWriteCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return diskWriteCount
    }

    var engagementSaveCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return engagementSaveCount
    }

    var hasPendingWrites: Bool {
        lock.lock()
        defer { lock.unlock() }
        return slots.contains { $0.value.dirty }
    }

    init(storageDirectory: URL, debounceInterval: TimeInterval, persistence: SettingsPersisting) {
        self.storageDirectory = storageDirectory
        self.debounceInterval = debounceInterval
        self.persistence = persistence
        let queue = DispatchQueue(label: "sift.settings.snapshots")
        queue.setSpecific(key: ioQueueKey, value: 1)
        self.ioQueue = queue
    }

    deinit {
        cancelDebounceTasks()
        flushPendingWrites()
    }

    static func fileName(forUserID userID: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(trimmed.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".json"
        #else
        // Linux package tests do not ship CryptoKit; keep a portable fallback there.
        return LocalPostID.sha256Hex(trimmed) + ".json"
        #endif
    }

    func localPosts(forUserID userID: String) -> [Post] {
        let key = Key(kind: .localPosts, userID: userID)
        ensureLoaded(key)
        lock.lock()
        defer { lock.unlock() }
        return slots[key]?.localPosts ?? []
    }

    func engagementSnapshot(forUserID userID: String) -> EngagementSnapshot {
        let key = Key(kind: .engagement, userID: userID)
        ensureLoaded(key)
        lock.lock()
        defer { lock.unlock() }
        return slots[key]?.engagement ?? .empty
    }

    func saveLocalPosts(_ posts: [Post], forUserID userID: String) {
        enqueue(key: Key(kind: .localPosts, userID: userID), pending: .localPosts(posts), countEngagementSave: false)
    }

    func saveEngagementSnapshot(_ snapshot: EngagementSnapshot, forUserID userID: String) {
        enqueue(key: Key(kind: .engagement, userID: userID), pending: .engagement(snapshot), countEngagementSave: true)
    }

    func delete(_ kind: Kind, userID: String) {
        let key = Key(kind: kind, userID: userID)
        lock.lock()
        debounceTasks[key]?.cancel()
        debounceTasks[key] = nil
        var slot = slots[key] ?? Slot()
        slot.generation += 1
        slot.loaded = true
        slot.localPosts = []
        slot.engagement = .empty
        slot.pending = .deleted
        slot.dirty = true
        let generation = slot.generation
        slots[key] = slot
        lock.unlock()

        performOnIOQueue {
            self.writeIfCurrent(key: key, generation: generation)
        }
    }

    func flushPendingWrites() {
        cancelDebounceTasks()
        lock.lock()
        let dirtyKeys = slots.compactMap { key, slot in slot.dirty ? key : nil }
        lock.unlock()
        guard !dirtyKeys.isEmpty else { return }
        performOnIOQueue {
            for key in dirtyKeys {
                self.lock.lock()
                let generation = self.slots[key]?.generation ?? 0
                let dirty = self.slots[key]?.dirty ?? false
                self.lock.unlock()
                guard dirty else { continue }
                self.writeIfCurrent(key: key, generation: generation)
            }
        }
    }

    private func cancelDebounceTasks() {
        lock.lock()
        let tasks = Array(debounceTasks.values)
        debounceTasks.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    private func performOnIOQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil {
            work()
        } else {
            ioQueue.sync(execute: work)
        }
    }

    private func enqueue(key: Key, pending: Pending, countEngagementSave: Bool) {
        lock.lock()
        debounceTasks[key]?.cancel()
        debounceTasks[key] = nil
        var slot = slots[key] ?? Slot()
        slot.generation += 1
        slot.loaded = true
        slot.pending = pending
        slot.dirty = true
        switch pending {
        case .localPosts(let posts):
            slot.localPosts = posts
        case .engagement(let snapshot):
            slot.engagement = snapshot
        case .deleted:
            slot.localPosts = []
            slot.engagement = .empty
        }
        if countEngagementSave {
            engagementSaveCount += 1
        }
        let generation = slot.generation
        slots[key] = slot
        lock.unlock()

        if debounceInterval <= 0 {
            performOnIOQueue {
                self.writeIfCurrent(key: key, generation: generation)
            }
            return
        }

        let interval = debounceInterval
        let task = Task.detached { [weak self] in
            let nanoseconds = UInt64(max(interval, 0) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.ioQueue.async { [weak self] in
                self?.writeIfCurrent(key: key, generation: generation)
            }
        }
        lock.lock()
        if slots[key]?.generation == generation {
            debounceTasks[key] = task
        } else {
            task.cancel()
        }
        lock.unlock()
    }

    private func writeIfCurrent(key: Key, generation: UInt64) {
        lock.lock()
        guard let slot = slots[key], slot.generation == generation, slot.dirty else {
            lock.unlock()
            return
        }
        let pending = slot.pending
        let delay = writeDelayForTesting
        lock.unlock()

        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }

        lock.lock()
        guard let latest = slots[key], latest.generation == generation, latest.dirty else {
            lock.unlock()
            return
        }
        lock.unlock()

        let url = fileURL(kind: key.kind, userID: key.userID)
        do {
            switch pending {
            case .deleted:
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            case .localPosts(let posts):
                try writeAtomically(try JSONEncoder.sift.encode(posts), to: url)
            case .engagement(let snapshot):
                try writeAtomically(try JSONEncoder.sift.encode(snapshot), to: url)
            case .none:
                return
            }
        } catch {
            return
        }

        lock.lock()
        var shouldClearLegacy = false
        if var current = slots[key], current.generation == generation {
            current.dirty = false
            current.pending = nil
            if current.legacyCleanupNeeded {
                current.legacyCleanupNeeded = false
                shouldClearLegacy = true
            }
            slots[key] = current
            debounceTasks[key] = nil
            diskWriteCount += 1
        }
        lock.unlock()
        if shouldClearLegacy {
            clearLegacy(kind: key.kind, userID: key.userID)
        }
    }

    private func ensureLoaded(_ key: Key) {
        lock.lock()
        if slots[key]?.loaded == true {
            lock.unlock()
            return
        }
        lock.unlock()

        let loaded = loadFromDiskOrMigrate(key)

        lock.lock()
        if slots[key]?.loaded == true {
            lock.unlock()
            return
        }
        var slot = slots[key] ?? Slot()
        slot.loaded = true
        slot.legacyCleanupNeeded = loaded.legacyCleanupNeeded
        switch key.kind {
        case .localPosts:
            slot.localPosts = loaded.posts
        case .engagement:
            slot.engagement = loaded.engagement
        }
        slots[key] = slot
        lock.unlock()
    }

    private func loadFromDiskOrMigrate(_ key: Key) -> (posts: [Post], engagement: EngagementSnapshot, legacyCleanupNeeded: Bool) {
        let url = fileURL(kind: key.kind, userID: key.userID)
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url) {
            clearLegacyIfNeeded(key)
            if data.isEmpty {
                return ([], .empty, false)
            }
            let decoded = decode(kind: key.kind, data: data)
            return (decoded.posts, decoded.engagement, false)
        }

        guard let legacy = legacyData(kind: key.kind, userID: key.userID), !legacy.isEmpty else {
            return ([], .empty, false)
        }
        do {
            try writeAtomically(legacy, to: url)
            clearLegacyIfNeeded(key)
            let decoded = decode(kind: key.kind, data: legacy)
            return (decoded.posts, decoded.engagement, false)
        } catch {
            // Keep serving the legacy payload; the UserDefaults key stays until a later write succeeds.
            let decoded = decode(kind: key.kind, data: legacy)
            return (decoded.posts, decoded.engagement, true)
        }
    }

    private func decode(kind: Kind, data: Data) -> (posts: [Post], engagement: EngagementSnapshot) {
        let decoder = JSONDecoder.sift
        switch kind {
        case .localPosts:
            if let decoded = try? decoder.decode([LossyPost].self, from: data) {
                let posts = Array(decoded.compactMap(\.value).prefix(DecisionEngineLimits.maxLocalPosts))
                return (posts, .empty)
            }
            return ([], .empty)
        case .engagement:
            guard let decoded = try? decoder.decode(EngagementSnapshot.self, from: data) else {
                return ([], .empty)
            }
            return ([], SettingsStore.bounded(decoded))
        }
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: url, options: options)
    }

    private func fileURL(kind: Kind, userID: String) -> URL {
        let name = Self.fileName(forUserID: userID) ?? "invalid.json"
        return storageDirectory
            .appendingPathComponent(kind.directoryName, isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    private func legacyData(kind: Kind, userID: String) -> Data? {
        switch kind {
        case .localPosts:
            return persistence.localPostsData(forUserID: userID)
        case .engagement:
            return persistence.engagementData(forUserID: userID)
        }
    }

    private func clearLegacyIfNeeded(_ key: Key) {
        lock.lock()
        var slot = slots[key] ?? Slot()
        let needed = slot.legacyCleanupNeeded
        if needed {
            slot.legacyCleanupNeeded = false
            slots[key] = slot
        }
        lock.unlock()
        if needed {
            clearLegacy(kind: key.kind, userID: key.userID)
        }
    }

    private func clearLegacy(kind: Kind, userID: String) {
        switch kind {
        case .localPosts:
            persistence.setLocalPostsData(nil, forUserID: userID)
        case .engagement:
            persistence.setEngagementData(nil, forUserID: userID)
        }
    }
}
