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

public enum RefreshCooldown {
    /// Matches the backend default `SIFT_REFRESH_COOLDOWN=5m` when the server omits duration fields.
    public static let fallbackSeconds = 300

    /// Convert a relative `retry_after_seconds` value into an absolute `retryAt`
    /// so later countdown ticks measure against a fixed target instead of `now`.
    public static func anchored(_ snapshot: CooldownSnapshot, now: Date = Date()) -> CooldownSnapshot {
        var next = snapshot
        guard next.retryAt == nil, let retryAfter = next.retryAfterSeconds, retryAfter > 0 else {
            return next
        }
        next.retryAt = now.addingTimeInterval(TimeInterval(retryAfter))
        return next
    }

    public static func retryDate(from snapshot: CooldownSnapshot, now: Date = Date()) -> Date? {
        if let retryAt = snapshot.retryAt {
            return retryAt
        }
        if let last = snapshot.lastRefreshRequestedAt {
            let seconds = snapshot.cooldownSeconds ?? fallbackSeconds
            return last.addingTimeInterval(TimeInterval(max(seconds, 0)))
        }
        if let retryAfter = snapshot.retryAfterSeconds, retryAfter > 0 {
            return now.addingTimeInterval(TimeInterval(retryAfter))
        }
        return nil
    }

    public static func remainingSeconds(from snapshot: CooldownSnapshot, now: Date = Date()) -> Int {
        guard let retryDate = retryDate(from: snapshot, now: now) else { return 0 }
        return max(0, Int(ceil(retryDate.timeIntervalSince(now))))
    }

    public static func isActive(_ snapshot: CooldownSnapshot, now: Date = Date()) -> Bool {
        remainingSeconds(from: snapshot, now: now) > 0
    }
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
