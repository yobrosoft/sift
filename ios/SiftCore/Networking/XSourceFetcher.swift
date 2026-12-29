import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Refuses every HTTP redirect so `Authorization: Bearer` cannot follow to another origin or `http://`.
public final class XRedirectDenyingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum XHTTPSession {
    public static func make() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = SourceFetchLimits.requestTimeout
        configuration.timeoutIntervalForResource = SourceFetchLimits.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        return URLSession(
            configuration: configuration,
            delegate: XRedirectDenyingDelegate(),
            delegateQueue: nil
        )
    }
}

/// On-device X recent-search fetcher with Keychain bearer auth, `since_id` tracking, and spend caps.
public actor XSourceFetcher: SourceFetching {
    private let session: URLSession
    private let tokenProvider: any XBearerTokenProviding
    private let userID: String
    private let stateStore: any XFetchStateStoring
    private let defaultMaxResults: Int
    private let dailyPostReadCap: Int
    private let now: @Sendable () -> Date

    private var sinceIDs: [String: String]
    private var budgetDay: String?
    private var postsReadToday: Int
    private var reservedToday = 0

    private struct BudgetReservation {
        var count: Int
        var day: String
    }

    public init(
        session: URLSession = XHTTPSession.make(),
        tokenProvider: (any XBearerTokenProviding)? = nil,
        userID: String,
        stateStore: any XFetchStateStoring = UserDefaultsXFetchStateStore(),
        maxResults: Int = XFetchLimits.defaultMaxResults,
        dailyPostReadCap: Int = XFetchLimits.defaultDailyPostReadCap,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.tokenProvider = tokenProvider ?? SecretStoreXBearerTokenProvider(userID: userID)
        self.userID = userID
        self.stateStore = stateStore
        self.defaultMaxResults = XFetchLimits.clampedMaxResults(maxResults)
        self.dailyPostReadCap = XFetchLimits.clampedDailyCap(dailyPostReadCap)
        self.now = now
        let loaded = stateStore.load(userID: userID).bounded()
        self.sinceIDs = loaded.sinceIDs
        self.budgetDay = loaded.budgetDay
        self.postsReadToday = max(loaded.postsReadToday, 0)
    }

    public func fetchCandidates(for source: FeedSource, limit: Int) async throws -> [CandidatePost] {
        let posts = try await fetchPosts(for: source, limit: limit)
        return posts.map { Self.candidate(from: $0, sourceID: source.id) }
    }

    /// Fetches recent posts and maps tweets plus author expansions into Sift `Post` values.
    public func fetchPosts(for source: FeedSource, limit: Int) async throws -> [Post] {
        guard source.kind == .x else {
            throw XSourceFetchError.unsupportedSource(source.kind)
        }

        let query = try XQueryBuilder.query(from: source.identifier)
        let requested = limit <= 0 ? defaultMaxResults : limit
        return try await fetchPosts(query: query, limit: requested)
    }

    public func sinceID(for identifier: String) throws -> String? {
        let query = try XQueryBuilder.query(from: identifier)
        return sinceIDs[query]
    }

    public func postsReadTodayCount() -> Int {
        refreshBudgetIfNeeded()
        return postsReadToday
    }

    func fetchPosts(query: String, limit: Int) async throws -> [Post] {
        try await fetchPosts(query: query, limit: limit, allowSinceIDRetry: true)
    }

    private func fetchPosts(query: String, limit: Int, allowSinceIDRetry: Bool) async throws -> [Post] {
        guard query.count <= XFetchLimits.maxQueryLength else {
            throw XSourceFetchError.oversizedQuery
        }

        let token = try resolvedToken()
        let reserved = try reserveBudget(limit: limit)
        let sinceID = sinceIDs[query]

        do {
            let payload = try await performSearch(
                query: query,
                maxResults: reserved.count,
                sinceID: sinceID,
                token: token
            )
            let posts = reconcileSuccess(query: query, payload: payload, reserved: reserved, limit: limit)
            return posts
        } catch let error as XSourceFetchError {
            releaseReservation(reserved)
            if allowSinceIDRetry, case .httpStatus(400) = error, sinceID != nil {
                sinceIDs.removeValue(forKey: query)
                persistState()
                return try await fetchPosts(query: query, limit: limit, allowSinceIDRetry: false)
            }
            throw error
        } catch is CancellationError {
            releaseReservation(reserved)
            throw CancellationError()
        } catch {
            releaseReservation(reserved)
            if SourceHTTPClient.isCancellation(error) {
                throw CancellationError()
            }
            throw XSourceFetchError.transport
        }
    }

    private func performSearch(
        query: String,
        maxResults: Int,
        sinceID: String?,
        token: String
    ) async throws -> XRecentSearchResponse {
        let url = try Self.searchURL(
            query: query,
            maxResults: maxResults,
            sinceID: sinceID
        )

        let data: Data
        do {
            data = try await SourceHTTPClient.get(
                session: session,
                url: url,
                accept: "application/json",
                maxBytes: SourceFetchLimits.maxJSONBytes,
                extraHeaders: ["Authorization": "Bearer \(token)"]
            )
        } catch let error as SourceFetchError {
            throw Self.mapHTTPError(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if SourceHTTPClient.isCancellation(error) {
                throw CancellationError()
            }
            throw XSourceFetchError.transport
        }

        do {
            return try JSONDecoder().decode(XRecentSearchResponse.self, from: data)
        } catch {
            throw XSourceFetchError.decoding
        }
    }

    private func reserveBudget(limit: Int) throws -> BudgetReservation {
        refreshBudgetIfNeeded()
        syncPersistedSpend()
        let remaining = dailyPostReadCap - postsReadToday - reservedToday
        guard remaining >= XFetchLimits.minMaxResults else {
            throw XSourceFetchError.dailyCapReached
        }

        let desired = XFetchLimits.clampedMaxResults(limit)
        let maxResults = min(desired, remaining, XFetchLimits.maxMaxResults)
        guard maxResults >= XFetchLimits.minMaxResults else {
            throw XSourceFetchError.dailyCapReached
        }
        reservedToday += maxResults
        return BudgetReservation(count: maxResults, day: budgetDay ?? Self.utcDay(now()))
    }

    private func reconcileSuccess(
        query: String,
        payload: XRecentSearchResponse,
        reserved: BudgetReservation,
        limit: Int
    ) -> [Post] {
        refreshBudgetIfNeeded()
        if reserved.day == budgetDay {
            reservedToday = max(reservedToday - reserved.count, 0)
            postsReadToday += payload.data?.count ?? 0
        }
        let curatedAt = now()
        let posts = Self.posts(
            from: payload,
            curatedAt: curatedAt,
            limit: max(limit, 0) == 0 ? reserved.count : limit
        )

        if let advanced = Self.advancedSinceID(from: payload) {
            if let existing = sinceIDs[query] {
                if Self.isNewerID(advanced, than: existing) {
                    sinceIDs[query] = advanced
                }
            } else {
                sinceIDs[query] = advanced
            }
        }
        persistState()
        return posts
    }

    private func releaseReservation(_ reserved: BudgetReservation) {
        refreshBudgetIfNeeded()
        guard reserved.day == budgetDay else { return }
        reservedToday = max(reservedToday - reserved.count, 0)
    }

    /// Another live fetcher for the same user may have persisted a higher spend.
    private func syncPersistedSpend() {
        let loaded = stateStore.load(userID: userID)
        guard loaded.budgetDay == budgetDay else { return }
        postsReadToday = max(postsReadToday, max(loaded.postsReadToday, 0))
    }

    private func resolvedToken() throws -> String {
        let raw: String?
        do {
            raw = try tokenProvider.bearerToken()
        } catch {
            throw XSourceFetchError.missingToken
        }
        guard let token = XBearerToken.normalized(raw) else {
            throw XSourceFetchError.missingToken
        }
        return token
    }

    private func refreshBudgetIfNeeded() {
        let day = Self.utcDay(now())
        if budgetDay != day {
            budgetDay = day
            postsReadToday = 0
            reservedToday = 0
            persistState()
        } else {
            syncPersistedSpend()
        }
    }

    private func persistState() {
        syncPersistedSpend()
        let state = XFetchPersistedState(
            sinceIDs: sinceIDs,
            budgetDay: budgetDay,
            postsReadToday: postsReadToday
        ).bounded()
        sinceIDs = state.sinceIDs
        stateStore.save(state, userID: userID)
    }

    static func searchURL(query: String, maxResults: Int, sinceID: String?) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = XFetchLimits.searchHost
        components.path = XFetchLimits.searchPath
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "max_results", value: String(maxResults)),
            URLQueryItem(name: "tweet.fields", value: XFetchLimits.tweetFields),
            URLQueryItem(name: "expansions", value: XFetchLimits.expansions),
            URLQueryItem(name: "user.fields", value: XFetchLimits.userFields),
            URLQueryItem(name: "media.fields", value: XFetchLimits.mediaFields),
        ]
        if let sinceID, isNumericID(sinceID) {
            items.append(URLQueryItem(name: "since_id", value: sinceID))
        }
        components.queryItems = items
        guard let url = components.url, WebURL.httpURL(from: url) != nil else {
            throw XSourceFetchError.invalidURL
        }
        return url
    }

    static func mapHTTPError(_ error: SourceFetchError) -> XSourceFetchError {
        switch error {
        case .httpStatus(401):
            return .unauthorized
        case .httpStatus(403):
            return .forbidden
        case .httpStatus(429):
            return .rateLimited
        case .httpStatus(let status):
            return .httpStatus(status)
        case .oversizedResponse:
            return .oversizedResponse
        case .decoding:
            return .decoding
        case .invalidURL:
            return .invalidURL
        case .nonHTTPResponse:
            return .nonHTTPResponse
        case .transport:
            return .transport
        default:
            return .transport
        }
    }

    static func posts(from payload: XRecentSearchResponse, curatedAt: Date, limit: Int) -> [Post] {
        var usersByID: [String: XUser] = [:]
        for user in payload.includes?.users ?? [] {
            let id = user.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            usersByID[id] = user
        }

        var mediaByKey: [String: XMedia] = [:]
        for media in payload.includes?.media ?? [] {
            let key = media.mediaKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty else { continue }
            mediaByKey[key] = media
        }

        var posts: [Post] = []
        posts.reserveCapacity(min(payload.data?.count ?? 0, max(limit, 0)))
        for tweet in payload.data ?? [] {
            guard posts.count < limit || limit <= 0 else { break }
            guard let post = post(
                from: tweet,
                usersByID: usersByID,
                mediaByKey: mediaByKey,
                curatedAt: curatedAt
            ) else {
                continue
            }
            posts.append(post)
        }
        return posts
    }

    static func post(
        from tweet: XTweet,
        usersByID: [String: XUser],
        mediaByKey: [String: XMedia] = [:],
        curatedAt: Date
    ) -> Post? {
        let tweetID = tweet.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNumericID(tweetID) else { return nil }

        let text = preferredText(from: tweet)
        guard !text.isEmpty else { return nil }

        let user = tweet.authorID.flatMap { usersByID[$0] }
        let username = user?.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = user?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let handle = username.isEmpty ? "" : Post.formattedHandle(username)
        let authorName: String
        if !name.isEmpty {
            authorName = name
        } else if !username.isEmpty {
            authorName = username
        } else {
            authorName = "X"
        }

        guard let url = statusURL(tweetID: tweetID, username: username) else {
            return nil
        }

        let publishedAt = tweet.createdAt.flatMap(RFC3339.parse) ?? curatedAt
        let summary = HTMLText.plainExcerpt(from: text, limit: SourceFetchLimits.excerptLength) ?? text
        let mediaURLs = mediaURLs(for: tweet, mediaByKey: mediaByKey)

        return Post(
            id: tweetID,
            platform: .x,
            url: url,
            authorName: authorName,
            authorHandle: handle,
            title: summary,
            summary: summary,
            body: text,
            thumbnailURL: mediaURLs.first,
            mediaURLs: mediaURLs,
            publishedAt: publishedAt,
            curatedAt: curatedAt
        )
    }

    /// Prefers non-empty `note_tweet.text` so long posts are not truncated to the 280-character `text`.
    static func preferredText(from tweet: XTweet) -> String {
        let note = tweet.noteTweet?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !note.isEmpty {
            return note
        }
        return tweet.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func mediaURLs(for tweet: XTweet, mediaByKey: [String: XMedia]) -> [URL] {
        var urls: [URL] = []
        var seen: Set<String> = []
        for rawKey in tweet.attachments?.mediaKeys ?? [] {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, let media = mediaByKey[key] else { continue }
            guard let url = displayURL(for: media) else { continue }
            let identity = url.absoluteString
            guard seen.insert(identity).inserted else { continue }
            urls.append(url)
            if urls.count >= XFetchLimits.maxMediaURLsPerPost {
                break
            }
        }
        return urls
    }

    static func displayURL(for media: XMedia) -> URL? {
        let type = media.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch type {
        case "video", "animated_gif":
            return httpsMediaURL(from: media.previewImageURL) ?? httpsMediaURL(from: media.url)
        default:
            return httpsMediaURL(from: media.url) ?? httpsMediaURL(from: media.previewImageURL)
        }
    }

    static func httpsMediaURL(from raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        guard url.scheme?.lowercased() == "https" else { return nil }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func candidate(from post: Post, sourceID: UUID) -> CandidatePost {
        let author: String?
        if !post.authorName.isEmpty, post.authorName != "X" {
            author = post.authorName
        } else if !post.authorHandle.isEmpty {
            author = post.authorHandle
        } else {
            author = nil
        }
        return CandidatePost(
            platform: .x,
            title: post.displayTitle,
            url: post.url,
            author: author,
            body: post.body,
            thumbnailURL: post.thumbnailURL ?? post.mediaURLs.first,
            publishedAt: post.publishedAt,
            sourceID: sourceID
        )
    }

    static func statusURL(tweetID: String, username: String) -> URL? {
        if let handle = sanitizedPathHandle(username) {
            return WebURL.httpURL(from: "https://x.com/\(handle)/status/\(tweetID)")
        }
        return WebURL.httpURL(from: "https://x.com/i/status/\(tweetID)")
    }

    static func sanitizedPathHandle(_ raw: String) -> String? {
        XQueryBuilder.sanitizedHandle(raw)
    }

    static func advancedSinceID(from payload: XRecentSearchResponse) -> String? {
        if let newest = payload.meta?.newestID?.trimmingCharacters(in: .whitespacesAndNewlines),
           isNumericID(newest) {
            return newest
        }
        var newest: String?
        for id in (payload.data ?? []).map(\.id) where isNumericID(id) {
            if let current = newest {
                if isNewerID(id, than: current) {
                    newest = id
                }
            } else {
                newest = id
            }
        }
        return newest
    }

    static func isNumericID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        return trimmed.allSatisfy(\.isNumber)
    }

    static func isNewerID(_ lhs: String, than rhs: String) -> Bool {
        if lhs.count != rhs.count {
            return lhs.count > rhs.count
        }
        return lhs > rhs
    }

    static func utcDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

struct XRecentSearchResponse: Decodable, Sendable {
    var data: [XTweet]?
    var includes: XIncludes?
    var meta: XSearchMeta?
}

struct XIncludes: Decodable, Sendable {
    var users: [XUser]?
    var media: [XMedia]?
}

struct XUser: Decodable, Sendable {
    var id: String
    var username: String?
    var name: String?
}

struct XMedia: Decodable, Sendable {
    var mediaKey: String?
    var type: String?
    var url: String?
    var previewImageURL: String?

    enum CodingKeys: String, CodingKey {
        case mediaKey = "media_key"
        case type
        case url
        case previewImageURL = "preview_image_url"
    }
}

struct XNoteTweet: Decodable, Sendable {
    var text: String?
}

struct XAttachments: Decodable, Sendable {
    var mediaKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case mediaKeys = "media_keys"
    }
}

struct XTweet: Decodable, Sendable {
    var id: String
    var text: String?
    var createdAt: String?
    var authorID: String?
    var noteTweet: XNoteTweet?
    var attachments: XAttachments?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case createdAt = "created_at"
        case authorID = "author_id"
        case noteTweet = "note_tweet"
        case attachments
    }
}

struct XSearchMeta: Decodable, Sendable {
    var newestID: String?
    var oldestID: String?
    var resultCount: Int?

    enum CodingKeys: String, CodingKey {
        case newestID = "newest_id"
        case oldestID = "oldest_id"
        case resultCount = "result_count"
    }
}
