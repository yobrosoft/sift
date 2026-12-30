import Foundation
import XCTest
@testable import SiftCore

final class KeychainStoreTests: XCTestCase {
    func testInMemorySecretStoreRoundTrip() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.string(for: AuthSessionManager.refreshTokenAccount))
        try store.set("refresh-token", for: AuthSessionManager.refreshTokenAccount)
        XCTAssertEqual(try store.string(for: AuthSessionManager.refreshTokenAccount), "refresh-token")
        try store.set("rotated-token", for: AuthSessionManager.refreshTokenAccount)
        XCTAssertEqual(try store.string(for: AuthSessionManager.refreshTokenAccount), "rotated-token")
        try store.remove(account: AuthSessionManager.refreshTokenAccount)
        XCTAssertNil(try store.string(for: AuthSessionManager.refreshTokenAccount))
    }

    func testSettingsStoreKeepsSecretsOutOfUserDefaults() throws {
        let suite = "sift.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let secrets = InMemorySecretStore()
        let store = SettingsStore(
            secrets: secrets,
            persistence: UserDefaultsSettingsPersistence(defaults: defaults),
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )

        try store.save(AppSettings(baseURLString: "https://sift.example.com"))
        try secrets.set("super-secret-refresh", for: AuthSessionManager.refreshTokenAccount)
        try secrets.set("access-must-not-land-here", for: "sift.accessToken.memoryOnly")
        let loaded = try store.load()
        XCTAssertEqual(loaded.baseURLString, "https://sift.example.com")
        XCTAssertEqual(defaults.string(forKey: UserDefaultsSettingsPersistence.baseURLKey), "https://sift.example.com")
        XCTAssertNil(defaults.string(forKey: AuthSessionManager.refreshTokenAccount))
        XCTAssertNil(defaults.string(forKey: SettingsStore.legacyAPIKeyAccount))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("super-secret-refresh") })
        XCTAssertEqual(try secrets.string(for: AuthSessionManager.refreshTokenAccount), "super-secret-refresh")
        try secrets.remove(account: "sift.accessToken.memoryOnly")
    }

    func testSavingBaseURLDoesNotWriteTokens() throws {
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: InMemorySettingsPersistence(), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        try store.save(AppSettings(baseURLString: "https://sift.example.com"))
        XCTAssertNil(try secrets.string(for: SettingsStore.legacyAPIKeyAccount))
        XCTAssertEqual(try store.load().baseURLString, "https://sift.example.com")
    }

    func testKeychainStoreAbstractionOnApplePlatforms() throws {
        #if canImport(Security)
        let store = KeychainStore(service: "com.yobrosoft.sift.tests.\(UUID().uuidString)")
        let account = AuthSessionManager.refreshTokenAccount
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
        XCTAssertThrowsError(try store.string(for: AuthSessionManager.refreshTokenAccount)) { error in
            XCTAssertEqual(error as? SecretStoreError, .unavailable)
        }
        #endif
    }
}
