import Foundation

public struct SiftAPIConfiguration: Equatable, Sendable {
    public static let defaultBaseURLString = "https://sift-api-151782966477.asia-southeast1.run.app"

    public var baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    /// Trims whitespace and trailing slashes so equivalent backend URLs compare equal.
    public static func normalizedBaseURLString(_ baseURLString: String) -> String {
        var trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    public static func resolvedBaseURLString(_ stored: String) -> String {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultBaseURLString : trimmed
    }

    public static func isDefaultBaseURL(_ baseURLString: String) -> Bool {
        normalizedBaseURLString(baseURLString) == normalizedBaseURLString(defaultBaseURLString)
    }

    public static func parse(baseURLString: String) throws -> SiftAPIConfiguration {
        let trimmedURL = normalizedBaseURLString(baseURLString)
        guard !trimmedURL.isEmpty else {
            throw SiftAPIError.notConfigured
        }
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            throw SiftAPIError.invalidBaseURL
        }
        return SiftAPIConfiguration(baseURL: url)
    }
}
