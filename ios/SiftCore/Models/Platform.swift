import Foundation

public enum Platform: String, Codable, CaseIterable, Sendable, Hashable {
    case x
    case youtube
    case rss
    case instagram
    case tiktok
    case web
    case hackernews
    case jack

    public var displayName: String {
        switch self {
        case .x: return "X"
        case .youtube: return "YouTube"
        case .rss: return "RSS"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .web: return "Web"
        case .hackernews: return "Hacker News"
        case .jack: return "Jack"
        }
    }

    public var badgeLabel: String {
        switch self {
        case .x: return "X"
        case .youtube: return "YouTube"
        case .rss: return "RSS"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .web: return "Web"
        case .hackernews: return "HN"
        case .jack: return "Jack"
        }
    }

    /// SF Symbol used for source chips and badges. Kept as a string so SiftCore stays UIKit-free.
    public var symbolName: String {
        switch self {
        case .x: return "at"
        case .youtube: return "play.rectangle.fill"
        case .rss: return "dot.radiowaves.up.forward"
        case .instagram: return "camera.fill"
        case .tiktok: return "music.note"
        case .web: return "globe"
        case .hackernews: return "n.square.fill"
        case .jack: return "newspaper.fill"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Platform(rawValue: raw) ?? .web
    }
}
