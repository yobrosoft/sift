import Foundation

public enum SecretStoreError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedStatus(Int32)
    case invalidData
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "Keychain error (\(status))."
        case .invalidData:
            return "The stored secret could not be read."
        case .unavailable:
            return "Secure storage is unavailable on this platform."
        }
    }
}

public protocol SecretStore: Sendable {
    func string(for account: String) throws -> String?
    func set(_ value: String, for account: String) throws
    func remove(account: String) throws
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(values: [String: String] = [:]) {
        self.values = values
    }

    public func string(for account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[account]
    }

    public func set(_ value: String, for account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[account] = value
    }

    public func remove(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: account)
    }
}
