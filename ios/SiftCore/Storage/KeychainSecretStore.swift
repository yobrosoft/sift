import Foundation

#if canImport(Security)
import Security

public typealias KeychainStore = KeychainSecretStore

public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public static let defaultService = "com.yobrosoft.sift"

    private let service: String
    private let accessGroup: String?

    public init(service: String = KeychainSecretStore.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func string(for account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.unexpectedStatus(status)
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidData
        }
        return value
    }

    public func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        var query = baseQuery(account: account)
        let existing = SecItemCopyMatching(query as CFDictionary, nil)

        if existing == errSecSuccess {
            let update: [String: Any] = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            guard status == errSecSuccess else {
                throw SecretStoreError.unexpectedStatus(status)
            }
            return
        }

        if existing != errSecItemNotFound {
            throw SecretStoreError.unexpectedStatus(existing)
        }

        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecretStoreError.unexpectedStatus(status)
        }
    }

    public func remove(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw SecretStoreError.unexpectedStatus(status)
    }

    func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}
#else
public typealias KeychainStore = KeychainSecretStore

public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public static let defaultService = "com.yobrosoft.sift"

    public init(service: String = KeychainSecretStore.defaultService, accessGroup: String? = nil) {}

    public func string(for account: String) throws -> String? {
        throw SecretStoreError.unavailable
    }

    public func set(_ value: String, for account: String) throws {
        throw SecretStoreError.unavailable
    }

    public func remove(account: String) throws {
        throw SecretStoreError.unavailable
    }
}
#endif
