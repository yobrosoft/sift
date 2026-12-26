import Foundation

public enum Platform: String, Codable, CaseIterable, Sendable, Hashable {
    case x
    case youtube
    case rss
    case instagram
    case tiktok
    case web
    case hackernews

    public var badgeLabel: String {
        switch self {
        case .x: return "X"
        case .youtube: return "YouTube"
        case .rss: return "RSS"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .web: return "Web"
        case .hackernews: return "HN"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Platform(rawValue: raw) ?? .web
    }
}
