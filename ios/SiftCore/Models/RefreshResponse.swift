import Foundation

public struct RefreshAcceptedResponse: Codable, Equatable, Sendable, CooldownDecoding {
    public var status: String
    public var lastRefreshRequestedAt: Date?
    public var retryAt: Date?
    public var cooldownSeconds: Int?
    public var retryAfterSeconds: Int?

    public init(
        status: String,
        lastRefreshRequestedAt: Date? = nil,
        retryAt: Date? = nil,
        cooldownSeconds: Int? = nil,
        retryAfterSeconds: Int? = nil
    ) {
        self.status = status
        self.lastRefreshRequestedAt = lastRefreshRequestedAt
        self.retryAt = retryAt
        self.cooldownSeconds = cooldownSeconds
        self.retryAfterSeconds = retryAfterSeconds
    }

    enum CodingKeys: String, CodingKey {
        case status
        case lastRefreshRequestedAt = "last_refresh_requested_at"
        case retryAt = "retry_at"
        case cooldownSeconds = "cooldown_seconds"
        case retryAfterSeconds = "retry_after_seconds"
    }

    public var cooldown: CooldownSnapshot { cooldownSnapshot }
}

public struct APIErrorBody: Codable, Equatable, Sendable, CooldownDecoding {
    public var error: String
    public var retryAfterSeconds: Int?
    public var retryAt: Date?
    public var cooldownSeconds: Int?
    public var lastRefreshRequestedAt: Date?

    public init(
        error: String,
        retryAfterSeconds: Int? = nil,
        retryAt: Date? = nil,
        cooldownSeconds: Int? = nil,
        lastRefreshRequestedAt: Date? = nil
    ) {
        self.error = error
        self.retryAfterSeconds = retryAfterSeconds
        self.retryAt = retryAt
        self.cooldownSeconds = cooldownSeconds
        self.lastRefreshRequestedAt = lastRefreshRequestedAt
    }

    enum CodingKeys: String, CodingKey {
        case error
        case retryAfterSeconds = "retry_after_seconds"
        case retryAt = "retry_at"
        case cooldownSeconds = "cooldown_seconds"
        case lastRefreshRequestedAt = "last_refresh_requested_at"
    }
}
