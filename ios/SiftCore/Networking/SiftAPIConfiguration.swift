import Foundation

public struct SiftAPIConfiguration: Equatable, Sendable {
    public var baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    public static func parse(baseURLString: String) throws -> SiftAPIConfiguration {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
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
