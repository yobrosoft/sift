import Foundation

public struct AppSettings: Equatable, Sendable {
    public var baseURLString: String
    public var apiKey: String

    public init(baseURLString: String = "", apiKey: String = "") {
        self.baseURLString = baseURLString
        self.apiKey = apiKey
    }

    public var isConfigured: Bool {
        (try? SiftAPIConfiguration.parse(baseURLString: baseURLString, apiKey: apiKey)) != nil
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
    public static let apiKeyAccount = "sift.apiKey"

    private let secrets: SecretStore
    private let persistence: SettingsPersisting

    public init(secrets: SecretStore, persistence: SettingsPersisting) {
        self.secrets = secrets
        self.persistence = persistence
    }

    public func load() throws -> AppSettings {
        AppSettings(
            baseURLString: persistence.baseURLString,
            apiKey: try secrets.string(for: Self.apiKeyAccount) ?? ""
        )
    }

    public func save(_ settings: AppSettings) throws {
        persistence.baseURLString = settings.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            try secrets.remove(account: Self.apiKeyAccount)
        } else {
            try secrets.set(key, for: Self.apiKeyAccount)
        }
    }

    public func clearAPIKey() throws {
        try secrets.remove(account: Self.apiKeyAccount)
    }
}
