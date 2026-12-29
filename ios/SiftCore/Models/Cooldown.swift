import Foundation

/// Optional cooldown fields the backend may return on instructions and refresh responses.
/// A parallel API hardening change adds `retry_at` and `cooldown_seconds`; older servers
/// only send `retry_after_seconds` and `last_refresh_requested_at`.
public struct CooldownSnapshot: Equatable, Sendable {
    public var retryAt: Date?
    public var cooldownSeconds: Int?
    public var retryAfterSeconds: Int?
    public var lastRefreshRequestedAt: Date?

    public init(
        retryAt: Date? = nil,
        cooldownSeconds: Int? = nil,
        retryAfterSeconds: Int? = nil,
        lastRefreshRequestedAt: Date? = nil
    ) {
        self.retryAt = retryAt
        self.cooldownSeconds = cooldownSeconds
        self.retryAfterSeconds = retryAfterSeconds
        self.lastRefreshRequestedAt = lastRefreshRequestedAt
    }

    public static let `default` = CooldownSnapshot()
}

protocol CooldownDecoding {
    var retryAt: Date? { get }
    var cooldownSeconds: Int? { get }
    var retryAfterSeconds: Int? { get }
    var lastRefreshRequestedAt: Date? { get }
}

extension CooldownDecoding {
    var cooldownSnapshot: CooldownSnapshot {
        CooldownSnapshot(
            retryAt: retryAt,
            cooldownSeconds: cooldownSeconds,
            retryAfterSeconds: retryAfterSeconds,
            lastRefreshRequestedAt: lastRefreshRequestedAt
        )
    }
}
