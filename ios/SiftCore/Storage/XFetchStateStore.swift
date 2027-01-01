import Foundation

/// UTC calendar day helpers for the X daily post-read cap.
public enum XDailyPostReads: Sendable {
    public static func utcDayKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 1970
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// Non-secret X fetch cursor state. Bearer tokens are never stored here.
/// Decoding ignores leftover keys from older persisted payloads.
public struct XFetchPersistedState: Codable, Equatable, Sendable {
    public var sinceIDs: [String: String]
    /// Per-source RFC3339 UTC timestamps recorded after a completed fetch.
    public var lastCheckedAt: [String: String]
    /// Posts returned by X recent-search on `dailyPostReadDay`.
    public var dailyPostReadCount: Int
    /// UTC `yyyy-MM-dd` day that `dailyPostReadCount` belongs to.
    public var dailyPostReadDay: String?

    public init(
        sinceIDs: [String: String] = [:],
        lastCheckedAt: [String: String] = [:],
        dailyPostReadCount: Int = 0,
        dailyPostReadDay: String? = nil
    ) {
        self.sinceIDs = sinceIDs
        self.lastCheckedAt = lastCheckedAt
        self.dailyPostReadCount = max(dailyPostReadCount, 0)
        self.dailyPostReadDay = dailyPostReadDay
    }

    enum CodingKeys: String, CodingKey {
        case sinceIDs
        case lastCheckedAt
        case dailyPostReadCount
        case dailyPostReadDay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sinceIDs = try container.decodeIfPresent([String: String].self, forKey: .sinceIDs) ?? [:]
        lastCheckedAt = try container.decodeIfPresent([String: String].self, forKey: .lastCheckedAt) ?? [:]
        dailyPostReadCount = max(try container.decodeIfPresent(Int.self, forKey: .dailyPostReadCount) ?? 0, 0)
        dailyPostReadDay = try container.decodeIfPresent(String.self, forKey: .dailyPostReadDay)
    }

    public static let empty = XFetchPersistedState()

    /// Count for `now`'s UTC day. A stored day that does not match is treated as zero.
    public func resolvedDailyPostReadCount(now: Date) -> Int {
        let today = XDailyPostReads.utcDayKey(for: now)
        guard dailyPostReadDay == today else { return 0 }
        return max(dailyPostReadCount, 0)
    }

    public mutating func resetDailyPostReadsIfNeeded(now: Date) {
        let today = XDailyPostReads.utcDayKey(for: now)
        if dailyPostReadDay != today {
            dailyPostReadCount = 0
            dailyPostReadDay = today
        }
    }

    public mutating func addDailyPostReads(_ count: Int, now: Date) {
        resetDailyPostReadsIfNeeded(now: now)
        guard count > 0 else { return }
        dailyPostReadCount += count
    }

    /// Drops alphabetically first overflow keys so persisted maps cannot grow without bound.
    public func bounded(maxSinceIDs: Int = XFetchLimits.maxPersistedSinceIDs) -> XFetchPersistedState {
        var copy = self
        copy.sinceIDs = Self.trimmed(sinceIDs, maxCount: maxSinceIDs)
        copy.lastCheckedAt = Self.trimmed(lastCheckedAt, maxCount: maxSinceIDs)
        copy.dailyPostReadCount = max(dailyPostReadCount, 0)
        return copy
    }

    private static func trimmed(_ values: [String: String], maxCount: Int) -> [String: String] {
        guard values.count > maxCount else { return values }
        let overflow = values.count - maxCount
        var trimmed = values
        for key in values.keys.sorted().prefix(overflow) {
            trimmed.removeValue(forKey: key)
        }
        return trimmed
    }
}

public protocol XFetchStateStoring: Sendable {
    func load(userID: String) -> XFetchPersistedState
    func save(_ state: XFetchPersistedState, userID: String)
    func clear(userID: String)
}

public final class InMemoryXFetchStateStore: XFetchStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: XFetchPersistedState]

    public init(values: [String: XFetchPersistedState] = [:]) {
        self.values = values
    }

    public func load(userID: String) -> XFetchPersistedState {
        guard let key = Self.normalizedUserID(userID) else { return .empty }
        lock.lock()
        defer { lock.unlock() }
        return (values[key] ?? .empty).bounded()
    }

    public func save(_ state: XFetchPersistedState, userID: String) {
        guard let key = Self.normalizedUserID(userID) else { return }
        lock.lock()
        defer { lock.unlock() }
        values[key] = state.bounded()
    }

    public func clear(userID: String) {
        guard let key = Self.normalizedUserID(userID) else { return }
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: key)
    }

    static func normalizedUserID(_ userID: String) -> String? {
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public final class UserDefaultsXFetchStateStore: XFetchStateStoring, @unchecked Sendable {
    public static let keyPrefix = "sift.xFetchState."

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func storageKey(forUserID userID: String) -> String? {
        guard let trimmed = InMemoryXFetchStateStore.normalizedUserID(userID) else { return nil }
        return keyPrefix + trimmed
    }

    public func load(userID: String) -> XFetchPersistedState {
        guard let key = Self.storageKey(forUserID: userID) else { return .empty }
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key) else { return .empty }
        let decoded = (try? JSONDecoder().decode(XFetchPersistedState.self, from: data)) ?? .empty
        return decoded.bounded()
    }

    public func save(_ state: XFetchPersistedState, userID: String) {
        guard let key = Self.storageKey(forUserID: userID) else { return }
        lock.lock()
        defer { lock.unlock() }
        let bounded = state.bounded()
        if let data = try? JSONEncoder().encode(bounded) {
            defaults.set(data, forKey: key)
        }
    }

    public func clear(userID: String) {
        guard let key = Self.storageKey(forUserID: userID) else { return }
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}
