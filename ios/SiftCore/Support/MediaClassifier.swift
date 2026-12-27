import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Classified media for a feed post. Kept UIKit-free so `swift test` can run on Linux and macOS.
public struct PostMedia: Equatable, Hashable, Sendable {
    public var youtubeVideoID: String?
    public var youtubeEmbedURL: URL?
    public var directVideoURL: URL?
    public var posterURL: URL?
    public var imageURLs: [URL]

    public init(
        youtubeVideoID: String? = nil,
        youtubeEmbedURL: URL? = nil,
        directVideoURL: URL? = nil,
        posterURL: URL? = nil,
        imageURLs: [URL] = []
    ) {
        self.youtubeVideoID = youtubeVideoID
        self.youtubeEmbedURL = youtubeEmbedURL
        self.directVideoURL = directVideoURL
        self.posterURL = posterURL
        self.imageURLs = imageURLs
    }

    public var showsVideoCard: Bool {
        youtubeVideoID != nil || directVideoURL != nil
    }

    public var hasImages: Bool {
        !imageURLs.isEmpty
    }

    public var hasMedia: Bool {
        showsVideoCard || hasImages
    }
}

public enum MediaClassifier: Sendable {
    public static let youtubeEmbedHost = "www.youtube-nocookie.com"
    public static let youtubeThumbnailHost = "i.ytimg.com"
    public static let youtubeEmbedOrigin = "https://sift.yobrosoft.com"
    public static let youtubeEmbedReferer = "https://sift.yobrosoft.com/"

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "m3u8"]
    private static let youtubeIDLength = 11
    private static let youtubeIDAlphabet = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
    )
    private static let youtubeHosts: Set<String> = [
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "youtu.be",
        "www.youtu.be",
        "youtube-nocookie.com",
        "www.youtube-nocookie.com",
    ]

    public static func classify(_ post: Post) -> PostMedia {
        let youtubeID = youtubeVideoID(from: post)
        let embedURL = youtubeID.flatMap(youtubeEmbedURL(for:))

        var imageURLs: [URL] = []
        var seenImages = Set<String>()
        var firstDirectVideo: URL?

        func consider(_ raw: URL?) {
            guard let url = raw.flatMap(WebURL.httpURL(from:)) else { return }
            if isDirectVideoURL(url) {
                if firstDirectVideo == nil {
                    firstDirectVideo = url
                }
                return
            }
            if youtubeVideoID(from: url) != nil {
                return
            }
            let key = url.absoluteString
            guard seenImages.insert(key).inserted else { return }
            imageURLs.append(url)
        }

        for mediaURL in post.mediaURLs {
            consider(mediaURL)
        }

        let thumbnail = post.thumbnailURL.flatMap(WebURL.httpURL(from:))
        let thumbnailIsVideo = thumbnail.map(isDirectVideoURL) ?? false
        if firstDirectVideo == nil, thumbnailIsVideo {
            firstDirectVideo = thumbnail
        }

        let posterURL: URL?
        if let youtubeID {
            if let thumbnail, !thumbnailIsVideo {
                posterURL = thumbnail
            } else {
                posterURL = youtubeThumbnailURL(for: youtubeID)
            }
        } else if firstDirectVideo != nil {
            if let thumbnail, !thumbnailIsVideo {
                posterURL = thumbnail
            } else {
                posterURL = imageURLs.first
            }
        } else {
            posterURL = nil
        }

        if youtubeID == nil, firstDirectVideo == nil, imageURLs.isEmpty, let thumbnail, !thumbnailIsVideo {
            consider(thumbnail)
        }

        if let posterURL, youtubeID != nil || firstDirectVideo != nil {
            imageURLs.removeAll { $0.absoluteString == posterURL.absoluteString }
        }

        return PostMedia(
            youtubeVideoID: youtubeID,
            youtubeEmbedURL: embedURL,
            directVideoURL: youtubeID == nil ? firstDirectVideo : nil,
            posterURL: posterURL,
            imageURLs: imageURLs
        )
    }

    public static func youtubeVideoID(from post: Post) -> String? {
        if let id = youtubeVideoID(from: post.url) {
            return id
        }
        for mediaURL in post.mediaURLs {
            if let id = youtubeVideoID(from: mediaURL) {
                return id
            }
        }
        return nil
    }

    public static func youtubeVideoID(from url: URL) -> String? {
        guard let safeURL = WebURL.httpURL(from: url) else { return nil }
        guard var host = safeURL.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard youtubeHosts.contains(host) else { return nil }

        let path = safeURL.path
        if host == "youtu.be" || host == "www.youtu.be" {
            return validatedYouTubeID(firstPathComponent(path))
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if components.first == "watch" {
            let items = URLComponents(url: safeURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let rawID = items.first(where: { $0.name == "v" })?.value
            return validatedYouTubeID(rawID)
        }
        if components.count >= 2 {
            switch components[0] {
            case "shorts", "embed", "live", "v":
                return validatedYouTubeID(components[1])
            default:
                break
            }
        }
        return nil
    }

    public static func youtubeVideoID(from string: String) -> String? {
        guard let url = WebURL.httpURL(from: string) else { return nil }
        return youtubeVideoID(from: url)
    }

    public static func youtubeEmbedURL(for videoID: String) -> URL? {
        guard let id = validatedYouTubeID(videoID) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = youtubeEmbedHost
        components.path = "/embed/\(id)"
        components.queryItems = [
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "autoplay", value: "1"),
            URLQueryItem(name: "rel", value: "0"),
            URLQueryItem(name: "origin", value: youtubeEmbedOrigin),
        ]
        return components.url
    }

    public static func youtubeEmbedBaseURL() -> URL {
        URL(string: youtubeEmbedOrigin)!
    }

    public static func youtubeEmbedRequest(for embedURL: URL) -> URLRequest {
        var request = URLRequest(url: embedURL)
        request.setValue(youtubeEmbedReferer, forHTTPHeaderField: "Referer")
        return request
    }

    public static func youtubeEmbedHTML(for embedURL: URL) -> String {
        let src = htmlEscaped(embedURL.absoluteString)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>
          html, body { margin: 0; padding: 0; background: #000; height: 100%; overflow: hidden; }
          iframe { position: absolute; inset: 0; width: 100%; height: 100%; border: 0; }
        </style>
        </head>
        <body>
        <iframe src="\(src)"
                allow="autoplay; encrypted-media; picture-in-picture; fullscreen"
                allowfullscreen
                playsinline="1"
                referrerpolicy="strict-origin-when-cross-origin">
        </iframe>
        </body>
        </html>
        """
    }

    public static func youtubeThumbnailURL(for videoID: String) -> URL? {
        guard let id = validatedYouTubeID(videoID) else { return nil }
        return URL(string: "https://\(youtubeThumbnailHost)/vi/\(id)/hqdefault.jpg")
    }

    public static func isDirectVideoURL(_ url: URL) -> Bool {
        guard WebURL.httpURL(from: url) != nil else { return false }
        return videoExtensions.contains(pathExtension(of: url))
    }

    public static func isDirectVideoURL(_ string: String) -> Bool {
        guard let url = WebURL.httpURL(from: string) else { return false }
        return isDirectVideoURL(url)
    }

    public static func validatedYouTubeID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count == youtubeIDLength else { return nil }
        guard id.unicodeScalars.allSatisfy({ youtubeIDAlphabet.contains($0) }) else { return nil }
        return id
    }

    private static func firstPathComponent(_ path: String) -> String? {
        path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
    }

    private static func htmlEscaped(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func pathExtension(of url: URL) -> String {
        var path = url.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        let ext = (path as NSString).pathExtension
        return ext.lowercased()
    }
}
