import Foundation

public struct SiftAPIConfiguration: Equatable, Sendable {
    public var baseURL: URL
    public var apiKey: String

    public init(baseURL: URL, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }

    public static func parse(baseURLString: String, apiKey: String) throws -> SiftAPIConfiguration {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, !trimmedKey.isEmpty else {
            throw SiftAPIError.notConfigured
        }
        guard let url = URL(string: trimmedURL), let scheme = url.scheme, !scheme.isEmpty, url.host != nil else {
            throw SiftAPIError.invalidBaseURL
        }
        return SiftAPIConfiguration(baseURL: url, apiKey: trimmedKey)
    }
}
