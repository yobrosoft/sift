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
}

public final class UserDefaultsSettingsPersistence: SettingsPersisting {
    public static let baseURLKey = "sift.backendBaseURL"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var baseURLString: String {
        get { defaults.string(forKey: Self.baseURLKey) ?? "" }
        set { defaults.set(newValue, forKey: Self.baseURLKey) }
    }
}

public final class InMemorySettingsPersistence: SettingsPersisting {
    public var baseURLString: String

    public init(baseURLString: String = "") {
        self.baseURLString = baseURLString
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let legacyAPIKeyAccount = "sift.apiKey"

    private let persistence: SettingsPersisting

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
}
