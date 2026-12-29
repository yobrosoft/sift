import Foundation

/// Supplies the user-provided X API Bearer Token. Tests inject an in-memory provider
/// so they never touch the real Keychain.
public protocol XBearerTokenProviding: Sendable {
    /// Returns a trimmed token, or `nil` when the stored value is missing or blank.
    func bearerToken() throws -> String?
}

public enum XBearerTokenError: Error, Equatable, LocalizedError, Sendable {
    case blankUserID

    public var errorDescription: String? {
        switch self {
        case .blankUserID:
            return "A signed-in user is required to store the X API Bearer Token."
        }
    }
}

public enum XBearerToken {
    public static let keychainAccountPrefix = "sift.xBearerToken."

    /// Trims whitespace, strips a leading `Bearer` auth prefix, and treats empty values as missing.
    public static func normalized(_ raw: String?) -> String? {
        guard let stripped = stripped(raw) else { return nil }
        if containsControlCharacters(stripped) {
            return nil
        }
        return stripped
    }

    /// Trimmed token after dropping a leading `Bearer` prefix. Control characters are preserved for callers that distinguish them from blanks.
    public static func stripped(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        trimmed = strippingBearerPrefix(trimmed)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func containsControlCharacters(_ token: String) -> Bool {
        token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// Drops a leading case-insensitive `Bearer` prefix when it is the whole value or is followed by whitespace.
    /// Tokens that merely start with the letters `Bearer` (for example `BearerFoo`) are left unchanged.
    private static func strippingBearerPrefix(_ value: String) -> String {
        let prefix = "bearer"
        guard value.count >= prefix.count else { return value }
        let head = value.prefix(prefix.count)
        guard head.lowercased() == prefix else { return value }
        let remainder = value.dropFirst(prefix.count)
        if remainder.isEmpty {
            return ""
        }
        guard let first = remainder.first, first.isWhitespace else {
            return value
        }
        return String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizedUserID(_ userID: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Per-user Keychain account. Blank user IDs are rejected.
    public static func keychainAccount(forUserID userID: String) throws -> String {
        guard let trimmed = normalizedUserID(userID) else {
            throw XBearerTokenError.blankUserID
        }
        return keychainAccountPrefix + trimmed
    }
}

/// Reads the X API Bearer Token from a `SecretStore`. Production defaults to Keychain.
public struct SecretStoreXBearerTokenProvider: XBearerTokenProviding {
    private let store: any SecretStore
    private let userID: String

    public init(
        store: any SecretStore = KeychainSecretStore(),
        userID: String
    ) {
        self.store = store
        self.userID = userID
    }

    public func bearerToken() throws -> String? {
        try store.xBearerToken(forUserID: userID)
    }
}

extension SecretStore {
    /// Reads the X API Bearer Token for `userID`, trimming whitespace and treating blanks as missing.
    public func xBearerToken(forUserID userID: String) throws -> String? {
        let account = try XBearerToken.keychainAccount(forUserID: userID)
        return XBearerToken.normalized(try string(for: account))
    }

    /// Stores a trimmed X API Bearer Token for `userID`. Empty values delete the item.
    /// `KeychainSecretStore` writes with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
    public func setXBearerToken(_ raw: String, forUserID userID: String) throws {
        let account = try XBearerToken.keychainAccount(forUserID: userID)
        guard let token = XBearerToken.normalized(raw) else {
            try removeXBearerToken(forUserID: userID)
            return
        }
        try set(token, for: account)
    }

    public func removeXBearerToken(forUserID userID: String) throws {
        let account = try XBearerToken.keychainAccount(forUserID: userID)
        try remove(account: account)
    }
}

extension KeychainSecretStore {
    public func storeXBearerToken(_ raw: String, forUserID userID: String) throws {
        try setXBearerToken(raw, forUserID: userID)
    }

    public func readXBearerToken(forUserID userID: String) throws -> String? {
        try xBearerToken(forUserID: userID)
    }

    public func deleteXBearerToken(forUserID userID: String) throws {
        try removeXBearerToken(forUserID: userID)
    }
}
