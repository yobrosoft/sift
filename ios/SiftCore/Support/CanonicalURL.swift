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
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard var host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return nil }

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
        components.host = host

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

        return components.string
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
}
