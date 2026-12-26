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
    var feedSourcesData: Data? { get set }
}

public final class UserDefaultsSettingsPersistence: SettingsPersisting {
    public static let baseURLKey = "sift.backendBaseURL"
    public static let decisionModelModeKey = "sift.decisionModelMode"
    public static let feedSourcesKey = "sift.feedSources"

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

    public var feedSourcesData: Data? {
        get { defaults.data(forKey: Self.feedSourcesKey) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.feedSourcesKey)
            } else {
                defaults.removeObject(forKey: Self.feedSourcesKey)
            }
        }
    }
}

public final class InMemorySettingsPersistence: SettingsPersisting {
    public var baseURLString: String
    public var decisionModelModeRawValue: String?
    public var feedSourcesData: Data?

    public init(
        baseURLString: String = "",
        decisionModelModeRawValue: String? = nil,
        feedSourcesData: Data? = nil
    ) {
        self.baseURLString = baseURLString
        self.decisionModelModeRawValue = decisionModelModeRawValue
        self.feedSourcesData = feedSourcesData
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let legacyAPIKeyAccount = "sift.apiKey"

    private let persistence: SettingsPersisting
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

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

    public func loadSources() -> [FeedSource] {
        guard let data = persistence.feedSourcesData, !data.isEmpty else {
            return []
        }
        do {
            return try decoder.decode([FeedSource].self, from: data)
        } catch {
            return []
        }
    }

    public func saveSources(_ sources: [FeedSource]) throws {
        persistence.feedSourcesData = try encoder.encode(sources)
    }

    @discardableResult
    public func addSource(kind: SourceKind, identifier: String) throws -> FeedSource {
        let display = try FeedSource.validateIdentifier(identifier)
        var sources = loadSources()
        guard sources.count < FeedSource.maxSavedCount else {
            throw FeedSourceError.limitReached
        }
        let key = FeedSource.dedupeKey(for: display)
        if sources.contains(where: { $0.kind == kind && FeedSource.dedupeKey(for: $0.identifier) == key }) {
            throw FeedSourceError.duplicate
        }
        let source = FeedSource(kind: kind, identifier: display, isEnabled: true)
        sources.append(source)
        try saveSources(sources)
        return source
    }

    public func toggleSource(id: UUID) throws {
        var sources = loadSources()
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        sources[index].isEnabled.toggle()
        try saveSources(sources)
    }

    public func deleteSource(id: UUID) throws {
        var sources = loadSources()
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw FeedSourceError.notFound
        }
        sources.remove(at: index)
        try saveSources(sources)
    }

    public func removeSources(at offsets: IndexSet) throws {
        var sources = loadSources()
        for index in offsets.sorted(by: >) {
            guard sources.indices.contains(index) else { continue }
            sources.remove(at: index)
        }
        try saveSources(sources)
    }
}
