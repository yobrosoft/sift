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
}

public final class UserDefaultsSettingsPersistence: SettingsPersisting {
    public static let baseURLKey = "sift.backendBaseURL"
    public static let decisionModelModeKey = "sift.decisionModelMode"
    public static let feedSourcesKeyPrefix = "sift.feedSources."
    public static let localPostsKeyPrefix = "sift.localPosts."
    public static let engagementKeyPrefix = "sift.engagement."
    public static let xRefreshCadenceKeyPrefix = "sift.xRefreshCadence."
    public static let lastXRefreshAtKeyPrefix = "sift.xLastRefreshAt."

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var baseURLString: String {
        get { defaults.string(forKey: Self.baseURLKey) ?? "" }
        set { defaults.set(newValue, forKey: Self.baseURLKey) }
    }

    public var decisionModelModeRawValue: String? {
        get { defaults.string(forKey: Self.decisionModelModeKey) }
        set {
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

    public func feedSourcesData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.feedSourcesKeyPrefix) else { return nil }
        return defaults.data(forKey: key)
    }

    public func setFeedSourcesData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.feedSourcesKeyPrefix) else { return }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func localPostsData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.localPostsKeyPrefix) else { return nil }
        return defaults.data(forKey: key)
    }

    public func setLocalPostsData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.localPostsKeyPrefix) else { return }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func engagementData(forUserID userID: String) -> Data? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.engagementKeyPrefix) else { return nil }
        return defaults.data(forKey: key)
    }

    public func setEngagementData(_ data: Data?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.engagementKeyPrefix) else { return }
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func xRefreshCadenceRawValue(forUserID userID: String) -> String? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xRefreshCadenceKeyPrefix) else { return nil }
        return defaults.string(forKey: key)
    }

    public func setXRefreshCadenceRawValue(_ rawValue: String?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.xRefreshCadenceKeyPrefix) else { return }
        if let rawValue {
            defaults.set(rawValue, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func lastXRefreshAt(forUserID userID: String) -> Date? {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.lastXRefreshAtKeyPrefix) else { return nil }
        guard defaults.object(forKey: key) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: key))
    }

    public func setLastXRefreshAt(_ date: Date?, forUserID userID: String) {
        guard let key = Self.storageKey(forUserID: userID, prefix: Self.lastXRefreshAtKeyPrefix) else { return }
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: key)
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
    public var baseURLString: String
    public var decisionModelModeRawValue: String?
    public var feedSourcesByUserID: [String: Data]
    public var localPostsByUserID: [String: Data]
    public var engagementByUserID: [String: Data]
    public var xRefreshCadenceByUserID: [String: String]
    public var lastXRefreshAtByUserID: [String: Date]

    public init(
        baseURLString: String = "",
        decisionModelModeRawValue: String? = nil,
        feedSourcesByUserID: [String: Data] = [:],
        localPostsByUserID: [String: Data] = [:],
        engagementByUserID: [String: Data] = [:],
        xRefreshCadenceByUserID: [String: String] = [:],
        lastXRefreshAtByUserID: [String: Date] = [:]
    ) {
        self.baseURLString = baseURLString
        self.decisionModelModeRawValue = decisionModelModeRawValue
        self.feedSourcesByUserID = feedSourcesByUserID
        self.localPostsByUserID = localPostsByUserID
        self.engagementByUserID = engagementByUserID
        self.xRefreshCadenceByUserID = xRefreshCadenceByUserID
        self.lastXRefreshAtByUserID = lastXRefreshAtByUserID
    }

    public func feedSourcesData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return feedSourcesByUserID[trimmed]
    }

    public func setFeedSourcesData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let data {
            feedSourcesByUserID[trimmed] = data
        } else {
            feedSourcesByUserID.removeValue(forKey: trimmed)
        }
    }

    public func localPostsData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return localPostsByUserID[trimmed]
    }

    public func setLocalPostsData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let data {
            localPostsByUserID[trimmed] = data
        } else {
            localPostsByUserID.removeValue(forKey: trimmed)
        }
    }

    public func engagementData(forUserID userID: String) -> Data? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return engagementByUserID[trimmed]
    }

    public func setEngagementData(_ data: Data?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let data {
            engagementByUserID[trimmed] = data
        } else {
            engagementByUserID.removeValue(forKey: trimmed)
        }
    }

    public func xRefreshCadenceRawValue(forUserID userID: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return xRefreshCadenceByUserID[trimmed]
    }

    public func setXRefreshCadenceRawValue(_ rawValue: String?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let rawValue {
            xRefreshCadenceByUserID[trimmed] = rawValue
        } else {
            xRefreshCadenceByUserID.removeValue(forKey: trimmed)
        }
    }

    public func lastXRefreshAt(forUserID userID: String) -> Date? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return lastXRefreshAtByUserID[trimmed]
    }

    public func setLastXRefreshAt(_ date: Date?, forUserID userID: String) {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let date {
            lastXRefreshAtByUserID[trimmed] = date
        } else {
            lastXRefreshAtByUserID.removeValue(forKey: trimmed)
        }
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let legacyAPIKeyAccount = "sift.apiKey"

    private let persistence: SettingsPersisting
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let postEncoder = JSONEncoder.sift
    private let postDecoder = JSONDecoder.sift

    public init(persistence: SettingsPersisting) {
        self.persistence = persistence
    }

    public init(secrets: SecretStore, persistence: SettingsPersisting) {
        self.persistence = persistence
        try? secrets.remove(account: Self.legacyAPIKeyAccount)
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
        guard let data = persistence.localPostsData(forUserID: userID), !data.isEmpty else {
            return []
        }
        return decodeLocalPosts(from: data)
    }

    public func saveLocalPosts(_ posts: [Post], forUserID userID: String) throws {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let bounded = Array(posts.prefix(DecisionEngineLimits.maxLocalPosts))
        persistence.setLocalPostsData(try postEncoder.encode(bounded), forUserID: trimmed)
    }

    public func engagementSnapshot(forUserID userID: String) -> EngagementSnapshot {
        guard let data = persistence.engagementData(forUserID: userID), !data.isEmpty else {
            return .empty
        }
        guard let decoded = try? postDecoder.decode(EngagementSnapshot.self, from: data) else {
            return .empty
        }
        return Self.bounded(decoded)
    }

    public func saveEngagementSnapshot(_ snapshot: EngagementSnapshot, forUserID userID: String) throws {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        persistence.setEngagementData(try postEncoder.encode(Self.bounded(snapshot)), forUserID: trimmed)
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
        guard let url = URL(string: raw), let canonical = CanonicalURL.key(for: url) else {
            return raw
        }
        return canonical
    }

    @discardableResult
    public func addSource(kind: SourceKind, identifier: String, forUserID userID: String) throws -> FeedSource {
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
        if sources.contains(where: { $0.kind == kind && FeedSource.normalizedIdentifier(for: $0.identifier) == key }) {
            throw FeedSourceError.duplicate
        }
        let source = FeedSource(kind: kind, identifier: display, isEnabled: true)
        sources.append(source)
        try saveFeedSources(sources, forUserID: trimmedUserID)
        return source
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

    private func decodeLocalPosts(from data: Data) -> [Post] {
        if let decoded = try? postDecoder.decode([LossyPost].self, from: data) {
            return Array(decoded.compactMap(\.value).prefix(DecisionEngineLimits.maxLocalPosts))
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
