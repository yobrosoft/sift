import Foundation

public struct InstructionsDocument: Codable, Equatable, Sendable, CooldownDecoding {
    public var instructions: String
    public var updatedAt: Date?
    public var lastRefreshRequestedAt: Date?
    public var retryAt: Date?
    public var cooldownSeconds: Int?
    public var retryAfterSeconds: Int?
    public var refresh: RefreshOutcome?

    public init(
        instructions: String,
        updatedAt: Date? = nil,
        lastRefreshRequestedAt: Date? = nil,
        retryAt: Date? = nil,
        cooldownSeconds: Int? = nil,
        retryAfterSeconds: Int? = nil,
        refresh: RefreshOutcome? = nil
    ) {
        self.instructions = instructions
        self.updatedAt = updatedAt
        self.lastRefreshRequestedAt = lastRefreshRequestedAt
        self.retryAt = retryAt
        self.cooldownSeconds = cooldownSeconds
        self.retryAfterSeconds = retryAfterSeconds
        self.refresh = refresh
    }

    enum CodingKeys: String, CodingKey {
        case instructions
        case updatedAt = "updated_at"
        case lastRefreshRequestedAt = "last_refresh_requested_at"
        case retryAt = "retry_at"
        case cooldownSeconds = "cooldown_seconds"
        case retryAfterSeconds = "retry_after_seconds"
        case refresh
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        lastRefreshRequestedAt = try container.decodeIfPresent(Date.self, forKey: .lastRefreshRequestedAt)
        retryAt = try container.decodeIfPresent(Date.self, forKey: .retryAt)
        cooldownSeconds = try container.decodeIfPresent(Int.self, forKey: .cooldownSeconds)
        retryAfterSeconds = try container.decodeIfPresent(Int.self, forKey: .retryAfterSeconds)
        refresh = try container.decodeIfPresent(RefreshOutcome.self, forKey: .refresh)
    }

    public var cooldown: CooldownSnapshot {
        var snapshot = cooldownSnapshot
        if snapshot.retryAfterSeconds == nil {
            snapshot.retryAfterSeconds = refresh?.retryAfterSeconds
        }
        if snapshot.retryAt == nil {
            snapshot.retryAt = refresh?.retryAt
        }
        if snapshot.cooldownSeconds == nil {
            snapshot.cooldownSeconds = refresh?.cooldownSeconds
        }
        return snapshot
    }
}

public struct PutInstructionsRequest: Codable, Equatable, Sendable {
    public var instructions: String
    public var triggerRefresh: Bool

    public init(instructions: String, triggerRefresh: Bool) {
        self.instructions = instructions
        self.triggerRefresh = triggerRefresh
    }

    enum CodingKeys: String, CodingKey {
        case instructions
        case triggerRefresh = "trigger_refresh"
    }
}

public struct RefreshOutcome: Codable, Equatable, Sendable {
    public var status: String
    public var retryAfterSeconds: Int?
    public var retryAt: Date?
    public var cooldownSeconds: Int?
    public var error: String?

    public init(
        status: String,
        retryAfterSeconds: Int? = nil,
        retryAt: Date? = nil,
        cooldownSeconds: Int? = nil,
        error: String? = nil
    ) {
        self.status = status
        self.retryAfterSeconds = retryAfterSeconds
        self.retryAt = retryAt
        self.cooldownSeconds = cooldownSeconds
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case status
        case retryAfterSeconds = "retry_after_seconds"
        case retryAt = "retry_at"
        case cooldownSeconds = "cooldown_seconds"
        case error
    }

    public var cooldown: CooldownSnapshot {
        CooldownSnapshot(
            retryAt: retryAt,
            cooldownSeconds: cooldownSeconds,
            retryAfterSeconds: retryAfterSeconds
        )
    }

    public var userFacingMessage: String {
        switch status {
        case "requested":
            return "Refresh requested."
        case "cooldown":
            if let retryAfterSeconds, retryAfterSeconds > 0 {
                return "Instructions saved. Refresh is cooling down for \(retryAfterSeconds)s."
            }
            return "Instructions saved. Refresh is cooling down."
        case "unconfigured":
            return "Instructions saved. Refresh is not configured on the server."
        case "failed":
            if let error, !error.isEmpty {
                return "Instructions saved. Refresh failed: \(error)"
            }
            return "Instructions saved. Refresh failed."
        default:
            return "Instructions saved. Refresh status: \(status)."
        }
    }
}
