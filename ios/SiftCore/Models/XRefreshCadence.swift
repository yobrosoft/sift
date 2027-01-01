import Foundation

/// Conservative on-device X refresh cadence, separate from the 7-minute feed poll.
public enum XRefreshCadence: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case twoHours = "2h"
    case fourHours = "4h"
    case eightHours = "8h"
    case twelveHours = "12h"
    case manualOnly = "manual"

    public static let `default`: XRefreshCadence = .eightHours

    public var title: String {
        switch self {
        case .twoHours:
            return "Every 2 hours"
        case .fourHours:
            return "Every 4 hours"
        case .eightHours:
            return "Every 8 hours"
        case .twelveHours:
            return "Every 12 hours"
        case .manualOnly:
            return "Manual only"
        }
    }

    /// Background interval. `nil` means X is fetched only on explicit user refresh.
    public var backgroundInterval: TimeInterval? {
        switch self {
        case .twoHours:
            return 2 * 60 * 60
        case .fourHours:
            return 4 * 60 * 60
        case .eightHours:
            return 8 * 60 * 60
        case .twelveHours:
            return 12 * 60 * 60
        case .manualOnly:
            return nil
        }
    }

    public static func resolved(from rawValue: String?) -> XRefreshCadence {
        guard let rawValue else { return .default }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return XRefreshCadence(rawValue: trimmed) ?? .default
    }

    /// Timed cadences wait for `lastRefreshAt` on background polls and manual refresh.
    /// `.manualOnly` fetches X only on an explicit user refresh.
    public func allowsFetch(manual: Bool, lastRefreshAt: Date?, now: Date) -> Bool {
        if self == .manualOnly {
            return manual
        }
        guard let interval = backgroundInterval else {
            return false
        }
        guard let lastRefreshAt else {
            return true
        }
        // Clock skew can leave a future timestamp; treat that as elapsed so
        // X fetches are not stalled until the clock catches up.
        if lastRefreshAt > now {
            return true
        }
        return now.timeIntervalSince(lastRefreshAt) >= interval
    }
}

public enum XSourceNotice {
    public static let missingToken = "Add an X API Bearer Token in Settings → Sources"
    public static let unauthorized = "The X API rejected the Bearer Token. Update it in Settings → Sources."
    public static let forbidden = "The X API denied access for this Bearer Token. Check Settings → Sources."
    public static let rateLimited = "The X API rate limit was reached. Try again later."
    public static let networkFailure = "Could not reach the X API. Check your connection and try again."
    public static let genericFailure = "Could not fetch X posts. Check Settings → Sources and try again."
    public static let maxBearerTokenLength = 1_024

    /// Maps a fetch error to a fixed, token-free user message.
    public static func message(for error: SourceFetchError) -> String {
        switch error {
        case .missingXBearerToken:
            return missingToken
        case .xUnauthorized:
            return unauthorized
        case .xForbidden:
            return forbidden
        case .xRateLimited:
            return rateLimited
        case .transport, .nonHTTPResponse:
            return networkFailure
        default:
            return genericFailure
        }
    }

    public static func message(from errors: [SourceFetchFailure]) -> String? {
        let xErrors = errors.filter { $0.kind == .x }
        guard let first = xErrors.first else { return nil }
        return message(for: first.error)
    }
}
