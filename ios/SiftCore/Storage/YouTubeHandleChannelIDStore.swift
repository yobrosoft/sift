import Foundation

public enum YouTubeHandleChannelIDLimits {
    /// Hard cap so persisted `@handle -> UC…` mappings cannot grow without bound.
    public static let maxEntries = 128
}

/// Persistent cache of resolved YouTube `@handle` to `UC…` channel IDs.
public protocol YouTubeHandleChannelIDStoring: Sendable {
    func channelID(forHandle handle: String) -> String?
    func store(channelID: String, forHandle handle: String)
    func invalidate(handle: String)
}

enum YouTubeHandleChannelIDCache {
    static func normalizedHandleKey(_ raw: String) -> String? {
        guard let normalized = LeadExtractor.normalizedYouTubeChannel(raw),
              normalized.hasPrefix("@")
        else {
            return nil
        }
        return normalized
    }

    static func validatedChannelID(_ raw: String) -> String? {
        YouTubeSourceFetcher.validatedChannelID(raw)
    }

    static func bounded(_ entries: [(handle: String, channelID: String)]) -> [(handle: String, channelID: String)] {
        var seen = Set<String>()
        var unique: [(handle: String, channelID: String)] = []
        unique.reserveCapacity(entries.count)
        for entry in entries {
            guard let handle = normalizedHandleKey(entry.handle),
                  let channelID = validatedChannelID(entry.channelID),
                  seen.insert(handle).inserted
            else {
                continue
            }
            unique.append((handle, channelID))
        }
        if unique.count > YouTubeHandleChannelIDLimits.maxEntries {
            unique.removeFirst(unique.count - YouTubeHandleChannelIDLimits.maxEntries)
        }
        return unique
    }
}

public final class InMemoryYouTubeHandleChannelIDStore: YouTubeHandleChannelIDStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(handle: String, channelID: String)]

    public init(entries: [String: String] = [:]) {
        self.entries = YouTubeHandleChannelIDCache.bounded(
            entries.map { (handle: $0.key, channelID: $0.value) }
        )
    }

    public func channelID(forHandle handle: String) -> String? {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let index = entries.firstIndex(where: { $0.handle == key }) else { return nil }
        let channelID = entries[index].channelID
        guard YouTubeHandleChannelIDCache.validatedChannelID(channelID) != nil else {
            entries.remove(at: index)
            return nil
        }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return channelID
    }

    public func store(channelID: String, forHandle handle: String) {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle),
              let validated = YouTubeHandleChannelIDCache.validatedChannelID(channelID)
        else {
            return
        }
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.handle == key }
        entries.append((key, validated))
        entries = YouTubeHandleChannelIDCache.bounded(entries)
    }

    public func invalidate(handle: String) {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle) else { return }
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.handle == key }
    }
}

public final class UserDefaultsYouTubeHandleChannelIDStore: YouTubeHandleChannelIDStoring, @unchecked Sendable {
    public static let storageKey = "sift.youtubeHandleChannelIDs"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func channelID(forHandle handle: String) -> String? {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        guard let index = entries.firstIndex(where: { $0.handle == key }) else { return nil }
        let channelID = entries[index].channelID
        guard YouTubeHandleChannelIDCache.validatedChannelID(channelID) != nil else {
            entries.remove(at: index)
            saveLocked(entries)
            return nil
        }
        let entry = entries.remove(at: index)
        entries.append(entry)
        saveLocked(entries)
        return channelID
    }

    public func store(channelID: String, forHandle handle: String) {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle),
              let validated = YouTubeHandleChannelIDCache.validatedChannelID(channelID)
        else {
            return
        }
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        entries.removeAll { $0.handle == key }
        entries.append((key, validated))
        saveLocked(YouTubeHandleChannelIDCache.bounded(entries))
    }

    public func invalidate(handle: String) {
        guard let key = YouTubeHandleChannelIDCache.normalizedHandleKey(handle) else { return }
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        let before = entries.count
        entries.removeAll { $0.handle == key }
        if entries.count != before {
            saveLocked(entries)
        }
    }

    private func loadLocked() -> [(handle: String, channelID: String)] {
        guard let data = defaults.data(forKey: Self.storageKey) else { return [] }
        let decoded = (try? JSONDecoder().decode(PersistedYouTubeHandleChannelIDs.self, from: data))
            ?? PersistedYouTubeHandleChannelIDs(entries: [])
        return YouTubeHandleChannelIDCache.bounded(
            decoded.entries.map { (handle: $0.handle, channelID: $0.channelID) }
        )
    }

    private func saveLocked(_ entries: [(handle: String, channelID: String)]) {
        let bounded = YouTubeHandleChannelIDCache.bounded(entries)
        let payload = PersistedYouTubeHandleChannelIDs(
            entries: bounded.map { PersistedYouTubeHandleChannelID(handle: $0.handle, channelID: $0.channelID) }
        )
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

private struct PersistedYouTubeHandleChannelIDs: Codable {
    var entries: [PersistedYouTubeHandleChannelID]
}

private struct PersistedYouTubeHandleChannelID: Codable {
    var handle: String
    var channelID: String
}
