import Foundation

public enum WebURL {
    /// Upper bound for HTTP(S) URLs accepted from untrusted sources.
    public static let maxHTTPURLLength = 2_048

    public static func safariURL(from url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func safariURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        return safariURL(from: url)
    }

    /// HTTP(S) URL with a host, no embedded credentials, and a bounded length. Invalid values return `nil`.
    public static func httpURL(from url: URL) -> URL? {
        guard safariURL(from: url) != nil else { return nil }
        if url.user != nil || url.password != nil {
            return nil
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           components.user != nil || components.password != nil {
            return nil
        }
        guard url.absoluteString.count <= maxHTTPURLLength else { return nil }
        return url
    }

    public static func httpURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxHTTPURLLength, let url = URL(string: trimmed) else {
            return nil
        }
        return httpURL(from: url)
    }
}
