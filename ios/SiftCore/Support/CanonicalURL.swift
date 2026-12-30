import Foundation

public enum CanonicalURL {
    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "mc_cid", "mc_eid",
        "igshid", "igsh", "si", "feature", "ref", "ref_src", "ref_url",
        "_hsenc", "_hsmi", "mkt_tok", "oly_anon_id", "oly_enc_id",
        "vero_conv", "vero_id", "wickedid", "yclid", "_openstat", "spm", "scm",
    ]

    /// Deterministic key for cross-source candidate deduplication.
    /// Mirrors backend `urlcanon.Canonicalize` host, path, and tracking-param rules.
    /// Routes through the raw-string parser so host spelling is taken from the
    /// URL's percent-encoded form rather than Foundation IDNA mapping.
    public static func key(for url: URL) -> String? {
        key(parsing: url.absoluteString)
    }

    /// Canonicalize a raw URL string without Foundation IDNA/UTS46 host mapping.
    public static func key(parsing raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed) else {
            return nil
        }
        let encodedHost = rawHost(from: trimmed) ?? components.percentEncodedHost ?? components.host
        return canonicalize(raw: trimmed, components: components, encodedHost: encodedHost)
    }

    private static func canonicalize(raw: String, components: URLComponents, encodedHost: String?) -> String? {
        var components = components
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let encodedHost,
              !hasAsciiPercentEscape(encodedHost),
              let decodedHost = WebURL.percentDecodeUTF8(encodedHost),
              var host = WebURL.normalizedHost(decodedHost)
        else {
            return nil
        }

        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.fragment = nil

        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }

        guard let pathBytes = percentDecodeBytes(rawPath(from: raw) ?? components.percentEncodedPath) else {
            return nil
        }
        let queryRaw = rawQuery(from: raw) ?? components.percentEncodedQuery ?? ""
        guard var items = parseQueryBytes(queryRaw) else {
            return nil
        }
        var path = String(bytes: pathBytes, encoding: .utf8)
        if var decodedPath = path {
            (host, decodedPath, items) = rewritePlatform(host: host, path: decodedPath, queryItems: items)
            (components.scheme, decodedPath) = rewriteXStatus(
                scheme: scheme,
                host: host,
                port: components.port,
                path: decodedPath
            )
            path = decodedPath
        } else {
            (host, items) = foldPlatformHost(host: host, queryItems: items)
        }

        let filtered = items.filter { item in
            let name = item.name.lowercased()
            if name.hasPrefix("utm_") { return false }
            return !trackingParams.contains(name)
        }
        .sorted { lhs, rhs in
            if lhs.name == rhs.name {
                return (lhs.value ?? "") < (rhs.value ?? "")
            }
            return lhs.name < rhs.name
        }

        return render(
            scheme: components.scheme ?? scheme,
            host: host,
            port: components.port,
            pathBytes: encodePathBytes(fromDecodedPath: path, originalBytes: pathBytes),
            queryItems: filtered
        )
    }

    /// Re-encode a rewritten UTF-8 path, or the original decoded bytes when the
    /// path was left unchanged and may contain invalid UTF-8.
    private static func encodePathBytes(fromDecodedPath path: String?, originalBytes: [UInt8]) -> String {
        var bytes = originalBytes
        if let path {
            bytes = Array(path.utf8)
            if String(bytes: originalBytes, encoding: .utf8) == path {
                bytes = originalBytes
            }
        }
        if bytes.isEmpty {
            bytes = [0x2F]
        }
        if bytes.count > 1, bytes.last == 0x2F {
            bytes.removeLast()
        }
        return percentEncode(bytes, safe: isPathSafe)
    }

    private static func render(
        scheme: String,
        host: String,
        port: Int?,
        pathBytes: String,
        queryItems: [URLQueryItem]
    ) -> String {
        var rendered = "\(scheme)://\(host)"
        if let port {
            rendered += ":\(port)"
        }
        rendered += pathBytes
        if !queryItems.isEmpty {
            let encoded = queryItems.map { item in
                let name = percentEncode(queryBytes(item.name), safe: isQuerySafe)
                if let value = item.value {
                    return "\(name)=\(percentEncode(queryBytes(value), safe: isQuerySafe))"
                }
                return name
            }
            rendered += "?\(encoded.joined(separator: "&"))"
        }
        return rendered
    }

    private static func hasAsciiPercentEscape(_ raw: String) -> Bool {
        let scalars = Array(raw.unicodeScalars)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "%",
               index + 2 < scalars.count,
               let hi = hexValue(scalars[index + 1]),
               let lo = hexValue(scalars[index + 2]),
               ((hi << 4) | lo) < 128 {
                return true
            }
            index += 1
        }
        return false
    }

    private static func rawPath(from raw: String) -> String? {
        let scalars = Array(raw.unicodeScalars)
        guard let separator = schemeSeparatorIndex(scalars) else { return nil }
        var index = separator
        while index < scalars.count && scalars[index] != "/" && scalars[index] != "?" && scalars[index] != "#" {
            index += 1
        }
        guard index < scalars.count, scalars[index] == "/" else { return "" }
        var end = index
        while end < scalars.count && scalars[end] != "?" && scalars[end] != "#" {
            end += 1
        }
        var view = String.UnicodeScalarView()
        for offset in index..<end {
            view.append(scalars[offset])
        }
        return String(view)
    }

    private static func rawQuery(from raw: String) -> String? {
        let withoutFragment: String
        if let hash = raw.unicodeScalars.firstIndex(of: "#") {
            withoutFragment = String(raw.unicodeScalars[..<hash])
        } else {
            withoutFragment = raw
        }
        guard let queryStart = withoutFragment.unicodeScalars.firstIndex(of: "?") else { return nil }
        let after = withoutFragment.unicodeScalars[withoutFragment.unicodeScalars.index(after: queryStart)...]
        var view = String.UnicodeScalarView()
        view.append(contentsOf: after)
        return String(view)
    }

    private static func percentDecodeBytes(_ raw: String) -> [UInt8]? {
        let scalars = Array(raw.unicodeScalars)
        var bytes: [UInt8] = []
        var index = 0
        while index < scalars.count {
            if scalars[index] == "%" {
                guard index + 2 < scalars.count,
                      let hi = hexValue(scalars[index + 1]),
                      let lo = hexValue(scalars[index + 2])
                else {
                    return nil
                }
                bytes.append((hi << 4) | lo)
                index += 3
                continue
            }
            bytes.append(contentsOf: String(scalars[index]).utf8)
            index += 1
        }
        return bytes
    }

    private static func parseQueryBytes(_ raw: String) -> [URLQueryItem]? {
        if raw.isEmpty { return [] }
        var items: [URLQueryItem] = []
        for part in raw.split(separator: "&", omittingEmptySubsequences: true) {
            let piece = String(part)
            let nameRaw: String
            let valueRaw: String?
            if let eq = piece.firstIndex(of: "=") {
                nameRaw = String(piece[..<eq])
                valueRaw = String(piece[piece.index(after: eq)...])
            } else {
                nameRaw = piece
                valueRaw = nil
            }
            guard let nameBytes = percentDecodeBytes(nameRaw) else { return nil }
            let name = String(bytes: nameBytes, encoding: .utf8) ?? latin1String(nameBytes)
            if let valueRaw {
                guard let valueBytes = percentDecodeBytes(valueRaw) else { return nil }
                let value = String(bytes: valueBytes, encoding: .utf8) ?? latin1String(valueBytes)
                items.append(URLQueryItem(name: name, value: value))
            } else {
                items.append(URLQueryItem(name: name, value: nil))
            }
        }
        return items
    }

    private static func latin1String(_ bytes: [UInt8]) -> String {
        var view = String.UnicodeScalarView()
        for byte in bytes {
            view.append(Unicode.Scalar(byte))
        }
        return String(view)
    }

    private static func queryBytes(_ value: String) -> [UInt8] {
        Array(value.utf8)
    }

    private static func percentEncode(_ bytes: [UInt8], safe: (UInt8) -> Bool) -> String {
        var encoded = ""
        for byte in bytes {
            if safe(byte) {
                encoded.append(Character(Unicode.Scalar(byte)))
            } else {
                encoded += String(format: "%%%02X", byte)
            }
        }
        return encoded
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) ||
            (byte >= 97 && byte <= 122) ||
            (byte >= 48 && byte <= 57) ||
            byte == 45 || byte == 46 || byte == 95 || byte == 126
    }

    private static func isPathSafe(_ byte: UInt8) -> Bool {
        isUnreserved(byte) || byte == 47 || byte == 58 || byte == 64 ||
            byte == 33 || byte == 36 || byte == 38 || byte == 39 ||
            byte == 40 || byte == 41 || byte == 42 || byte == 43 ||
            byte == 44 || byte == 59 || byte == 61
    }

    private static func isQuerySafe(_ byte: UInt8) -> Bool {
        isUnreserved(byte) || byte == 47 || byte == 63 || byte == 58 || byte == 64 ||
            byte == 33 || byte == 36 || byte == 39 ||
            byte == 40 || byte == 41 || byte == 42 || byte == 43 ||
            byte == 44 || byte == 59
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

    /// Extract the host spelling from a raw URL so literal Unicode hosts are
    /// preserved instead of Foundation's IDNA/UTS46 mapping.
    private static func rawHost(from raw: String) -> String? {
        let scalars = Array(raw.unicodeScalars)
        guard let separator = schemeSeparatorIndex(scalars) else { return nil }
        var index = separator
        var authorityEnd = index
        var atIndex: Int?
        while authorityEnd < scalars.count {
            let scalar = scalars[authorityEnd]
            if scalar == "/" || scalar == "?" || scalar == "#" {
                break
            }
            if scalar == "@" {
                atIndex = authorityEnd
            }
            authorityEnd += 1
        }
        if let atIndex {
            index = atIndex + 1
        }
        guard index < authorityEnd else { return nil }

        var hostEnd = index
        if scalars[index] == "[" {
            hostEnd = index + 1
            while hostEnd < authorityEnd && scalars[hostEnd] != "]" {
                hostEnd += 1
            }
            if hostEnd < authorityEnd {
                hostEnd += 1
            }
        } else {
            while hostEnd < authorityEnd && scalars[hostEnd] != ":" {
                hostEnd += 1
            }
        }
        guard hostEnd > index else { return nil }
        var view = String.UnicodeScalarView()
        for offset in index..<hostEnd {
            view.append(scalars[offset])
        }
        return String(view)
    }

    private static func schemeSeparatorIndex(_ scalars: [Unicode.Scalar]) -> Int? {
        guard scalars.count >= 3 else { return nil }
        for index in 0..<(scalars.count - 2) {
            if scalars[index] == ":" && scalars[index + 1] == "/" && scalars[index + 2] == "/" {
                return index + 3
            }
        }
        return nil
    }

    static func richness(of candidate: CandidatePost) -> Int {
        var score = 0
        if candidate.author != nil { score += 1 }
        if candidate.body != nil { score += 1 }
        if candidate.thumbnailURL != nil { score += 1 }
        if candidate.publishedAt != nil { score += 1 }
        return score
    }

    private static func foldPlatformHost(
        host: String,
        queryItems: [URLQueryItem]
    ) -> (String, [URLQueryItem]) {
        var items = queryItems
        switch host {
        case "x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "www.x.com", "mobile.x.com":
            items.removeAll { item in
                let name = item.name.lowercased()
                return name == "s" || name == "t"
            }
            return ("x.com", items)
        case "www.youtube.com", "m.youtube.com", "youtube.com":
            return ("youtube.com", items)
        default:
            return (host, items)
        }
    }

    private static func rewritePlatform(
        host: String,
        path: String,
        queryItems: [URLQueryItem]
    ) -> (String, String, [URLQueryItem]) {
        var host = host
        var path = path
        var items = queryItems

        switch host {
        case "x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "www.x.com", "mobile.x.com":
            host = "x.com"
            items.removeAll { item in
                let name = item.name.lowercased()
                return name == "s" || name == "t"
            }
        case "youtu.be":
            let id = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !id.isEmpty, !id.contains("/") {
                host = "youtube.com"
                path = "/watch"
                items.removeAll { $0.name == "v" }
                items.append(URLQueryItem(name: "v", value: id))
            }
        case "www.youtube.com", "m.youtube.com", "youtube.com":
            host = "youtube.com"
            if path.hasPrefix("/shorts/") {
                let id = String(path.dropFirst("/shorts/".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !id.isEmpty, !id.contains("/") {
                    path = "/watch"
                    items.removeAll { $0.name == "v" }
                    items.append(URLQueryItem(name: "v", value: id))
                }
            }
        default:
            break
        }

        return (host, path, items)
    }

    /// Collapse X/Twitter status URLs onto `https://x.com/i/status/<id>` so
    /// `/<handle>/status/<id>`, `/i/status/<id>`, and `/i/web/status/<id>` share a key.
    /// A remaining non-default port leaves the URL unchanged.
    private static func rewriteXStatus(
        scheme: String,
        host: String,
        port: Int?,
        path: String
    ) -> (String, String) {
        guard host == "x.com", port == nil, let id = xStatusID(path) else {
            return (scheme, path)
        }
        return ("https", "/i/status/\(id)")
    }

    private static func xStatusID(_ path: String) -> String? {
        // Operate on Unicode scalars so a combining mark after "/" cannot fuse
        // with the slash into one Character and diverge from Go and Lean.
        var scalars = Array((path.isEmpty ? "/" : path).unicodeScalars)
        while scalars.count > 1, scalars.last == "/" {
            scalars.removeLast()
        }
        guard scalars.first == "/" else { return nil }
        let parts = splitPathSegments(scalars.dropFirst())
        switch parts.count {
        case 3:
            if !parts[0].isEmpty, asciiEqualFold(parts[1], "status"), isTweetID(parts[2]) {
                return parts[2]
            }
        case 4:
            if asciiEqualFold(parts[0], "i"),
               asciiEqualFold(parts[1], "web"),
               asciiEqualFold(parts[2], "status"),
               isTweetID(parts[3]) {
                return parts[3]
            }
        default:
            break
        }
        return nil
    }

    private static func splitPathSegments(_ scalars: ArraySlice<Unicode.Scalar>) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in scalars {
            if scalar == "/" {
                parts.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        parts.append(String(current))
        return parts
    }

    /// ASCII-only case fold so Unicode letters such as U+017F never match
    /// `status` / `i` / `web`.
    private static func asciiEqualFold(_ value: String, _ asciiLower: String) -> Bool {
        let left = Array(value.unicodeScalars)
        let right = Array(asciiLower.unicodeScalars)
        guard left.count == right.count else { return false }
        for index in left.indices {
            var scalar = left[index].value
            if scalar >= 65 && scalar <= 90 {
                scalar += 32
            }
            if scalar != right[index].value {
                return false
            }
        }
        return true
    }

    /// Non-empty ASCII digit string whose length fits a uint64 snowflake id.
    private static func isTweetID(_ id: String) -> Bool {
        let scalars = Array(id.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 20 else { return false }
        return scalars.allSatisfy { scalar in
            scalar.value >= 48 && scalar.value <= 57
        }
    }
}
