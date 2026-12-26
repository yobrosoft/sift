import Foundation
import XCTest
@testable import SiftCore

final class KeychainStoreTests: XCTestCase {
    func testInMemorySecretStoreRoundTrip() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.string(for: SettingsStore.apiKeyAccount))
        try store.set("secret-key", for: SettingsStore.apiKeyAccount)
        XCTAssertEqual(try store.string(for: SettingsStore.apiKeyAccount), "secret-key")
        try store.set("rotated-key", for: SettingsStore.apiKeyAccount)
        XCTAssertEqual(try store.string(for: SettingsStore.apiKeyAccount), "rotated-key")
        try store.remove(account: SettingsStore.apiKeyAccount)
        XCTAssertNil(try store.string(for: SettingsStore.apiKeyAccount))
    }

    func testSettingsStoreKeepsAPIKeyOutOfUserDefaults() throws {
        let suite = "sift.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: UserDefaultsSettingsPersistence(defaults: defaults)
        )

        try store.save(AppSettings(baseURLString: "https://sift.example.com", apiKey: "super-secret-key"))
        let loaded = try store.load()
        XCTAssertEqual(loaded.baseURLString, "https://sift.example.com")
        XCTAssertEqual(loaded.apiKey, "super-secret-key")
        XCTAssertEqual(defaults.string(forKey: UserDefaultsSettingsPersistence.baseURLKey), "https://sift.example.com")
        XCTAssertNil(defaults.string(forKey: SettingsStore.apiKeyAccount))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("super-secret-key") })
        XCTAssertEqual(try secrets.string(for: SettingsStore.apiKeyAccount), "super-secret-key")
    }

    func testClearingAPIKeyRemovesSecret() throws {
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence())
        try store.save(AppSettings(baseURLString: "https://sift.example.com", apiKey: "abc"))
        try store.save(AppSettings(baseURLString: "https://sift.example.com", apiKey: ""))
        XCTAssertNil(try secrets.string(for: SettingsStore.apiKeyAccount))
        XCTAssertEqual(try store.load().apiKey, "")
    }

    func testKeychainStoreAbstractionOnApplePlatforms() throws {
        #if canImport(Security)
        let store = KeychainSecretStore(service: "com.yobrosoft.sift.tests.\(UUID().uuidString)")
        let account = SettingsStore.apiKeyAccount
        try store.remove(account: account)
        XCTAssertNil(try store.string(for: account))
        try store.set("keychain-secret", for: account)
        XCTAssertEqual(try store.string(for: account), "keychain-secret")
        try store.set("rotated", for: account)
        XCTAssertEqual(try store.string(for: account), "rotated")
        try store.remove(account: account)
        XCTAssertNil(try store.string(for: account))
        #else
        let store = KeychainSecretStore()
        XCTAssertThrowsError(try store.string(for: "sift.apiKey")) { error in
            XCTAssertEqual(error as? SecretStoreError, .unavailable)
        }
        #endif
    }
}
