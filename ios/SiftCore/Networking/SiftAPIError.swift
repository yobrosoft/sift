import Foundation

public enum SiftAPIError: Error, Equatable, LocalizedError, Sendable {
    case notConfigured
    case invalidBaseURL
    case unauthorized
    case sessionExpired
    case cooldown(CooldownSnapshot, message: String)
    case refreshUnconfigured(String)
    case http(status: Int, message: String)
    case decoding(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Add the backend URL in Settings."
        case .invalidBaseURL:
            return "The backend URL is invalid."
        case .unauthorized:
            return "Sign in with Apple to continue."
        case .sessionExpired:
            return "Your session expired. Sign in with Apple to continue."
        case .cooldown(_, let message):
            return message
        case .refreshUnconfigured(let message):
            return message
        case .http(_, let message):
            return message
        case .decoding(let message):
            return message
        case .transport(let message):
            return message
        }
    }
}
