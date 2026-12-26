import Foundation

public enum DecisionModelMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case appleIntelligence
    case external

    public static let `default`: DecisionModelMode = .external

    public var title: String {
        switch self {
        case .appleIntelligence:
            return "Apple Intelligence"
        case .external:
            return "External Model"
        }
    }

    public var subtitle: String {
        switch self {
        case .appleIntelligence:
            return "On-device"
        case .external:
            return "Uses the configured Sift backend"
        }
    }

    /// Missing or unknown stored values fall back to the default external model.
    public static func resolved(from rawValue: String?) -> DecisionModelMode {
        guard let rawValue else { return .default }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return DecisionModelMode(rawValue: trimmed) ?? .default
    }
}
