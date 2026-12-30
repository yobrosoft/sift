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

    /// ASCII-only host normalization: lowercase A–Z only and strip trailing
    /// dots on Unicode scalars so lookalike characters such as U+0130 and
    /// U+212A never fold onto ASCII letters and combining marks cannot fuse
    /// with `.`. Whitespace and control characters are rejected.
    public static func normalizedHost(_ host: String) -> String? {
        guard !host.isEmpty else { return nil }
        if host.unicodeScalars.contains(where: { scalar in
            scalar.value <= 32 || scalar.value == 127
        }) {
            return nil
        }

        var scalars = Array(host.unicodeScalars)
        for index in scalars.indices {
            let value = scalars[index].value
            if value >= 65 && value <= 90 {
                scalars[index] = Unicode.Scalar(value + 32)!
            }
        }
        while scalars.last?.value == 46 {
            scalars.removeLast()
        }
        guard !scalars.isEmpty else { return nil }

        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Percent-decode `%HH` sequences as UTF-8 bytes. Invalid escapes stay
    /// literal. Invalid UTF-8 returns `nil`.
    public static func percentDecodeUTF8(_ raw: String) -> String? {
        let scalars = Array(raw.unicodeScalars)
        if !scalars.contains("%") {
            return raw
        }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(scalars.count)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "%",
               index + 2 < scalars.count,
               let hi = hexValue(scalars[index + 1]),
               let lo = hexValue(scalars[index + 2]) {
                bytes.append((hi << 4) | lo)
                index += 3
                continue
            }
            bytes.append(contentsOf: String(scalars[index]).utf8)
            index += 1
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 48...57:
            return UInt8(scalar.value - 48)
        case 65...70:
            return UInt8(scalar.value - 55)
        case 97...102:
            return UInt8(scalar.value - 87)
        default:
            return nil
        }
    }
}
