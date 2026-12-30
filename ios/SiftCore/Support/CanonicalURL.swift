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
    public static func key(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let encodedHost = components.percentEncodedHost ?? components.host
        return canonicalize(components: components, encodedHost: encodedHost)
    }

    /// Canonicalize a raw URL string without Foundation IDNA/UTS46 host mapping.
    /// Shared fixtures use this so Swift, Go, and Lean see the same host spelling.
    public static func key(parsing raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed) else {
            return nil
        }
        let encodedHost = rawHost(from: trimmed) ?? components.percentEncodedHost ?? components.host
        return canonicalize(components: components, encodedHost: encodedHost)
    }

    private static let hostPlaceholder = "sift-host-placeholder.invalid"

    private static func canonicalize(components: URLComponents, encodedHost: String?) -> String? {
        var components = components
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let encodedHost,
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

        var path = components.path
        var items = components.queryItems ?? []
        (host, path, items) = rewritePlatform(host: host, path: path, queryItems: items)
        (components.scheme, path) = rewriteXStatus(
            scheme: scheme,
            host: host,
            port: components.port,
            path: path
        )

        if path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        if path.isEmpty {
            path = "/"
        }
        components.path = path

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
        components.queryItems = filtered.isEmpty ? nil : filtered

        return render(components: components, host: host)
    }

    /// Render the canonical URL without assigning a non-ASCII host back through
    /// `URLComponents.host`, which would apply UTS46 mapping and fold lookalikes.
    private static func render(components: URLComponents, host: String) -> String? {
        var components = components
        let hostIsASCII = host.unicodeScalars.allSatisfy(\.isASCII)
        components.host = hostIsASCII ? host : hostPlaceholder
        guard let rendered = components.string else { return nil }
        guard !hostIsASCII else { return rendered }
        guard let range = rendered.range(of: "://\(hostPlaceholder)") else { return nil }
        return rendered.replacingCharacters(in: range, with: "://\(host)")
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
