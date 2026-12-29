import Foundation

/// Supplies the user-provided X API Bearer Token. Tests inject an in-memory provider
/// so they never touch the real Keychain.
public protocol XBearerTokenProviding: Sendable {
    /// Returns a trimmed token, or `nil` when the stored value is missing or blank.
    func bearerToken() throws -> String?
}

public enum XBearerToken {
    public static let keychainAccount = "sift.xBearerToken"

    /// Trims whitespace and treats empty or whitespace-only values as missing.
    public static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Reads the X API Bearer Token from a `SecretStore`. Production defaults to Keychain.
public struct SecretStoreXBearerTokenProvider: XBearerTokenProviding {
    private let store: any SecretStore
    private let account: String

    public init(
        store: any SecretStore = KeychainSecretStore(),
        account: String = XBearerToken.keychainAccount
    ) {
        self.store = store
        self.account = account
    }

    public func bearerToken() throws -> String? {
        XBearerToken.normalized(try store.string(for: account))
    }
}

extension SecretStore {
    /// Reads the X API Bearer Token, trimming whitespace and treating blanks as missing.
    public func xBearerToken(account: String = XBearerToken.keychainAccount) throws -> String? {
        XBearerToken.normalized(try string(for: account))
    }

    /// Stores a trimmed X API Bearer Token. Empty or whitespace-only values delete the item.
    /// `KeychainSecretStore` writes with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
    public func setXBearerToken(_ raw: String, account: String = XBearerToken.keychainAccount) throws {
        guard let token = XBearerToken.normalized(raw) else {
            try removeXBearerToken(account: account)
            return
        }
        try set(token, for: account)
    }

    public func removeXBearerToken(account: String = XBearerToken.keychainAccount) throws {
        try remove(account: account)
    }
}

extension KeychainSecretStore {
    public func storeXBearerToken(_ raw: String) throws {
        try setXBearerToken(raw)
    }

    public func readXBearerToken() throws -> String? {
        try xBearerToken()
    }

    public func deleteXBearerToken() throws {
        try removeXBearerToken()
    }
}
