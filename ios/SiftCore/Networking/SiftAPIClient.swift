import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol SiftAPIClientProtocol: Sendable {
    func fetchFeed(limit: Int, cursor: String?) async throws -> FeedPage
    func getInstructions() async throws -> InstructionsDocument
    func putInstructions(_ request: PutInstructionsRequest) async throws -> InstructionsDocument
    func refresh() async throws -> RefreshAcceptedResponse
}

public final class SiftAPIClient: SiftAPIClientProtocol, @unchecked Sendable {
    public static let defaultFeedLimit = 20

    private let configuration: SiftAPIConfiguration
    private let tokenProvider: AccessTokenProviding?
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        configuration: SiftAPIConfiguration,
        tokenProvider: AccessTokenProviding? = nil,
        session: URLSession = .shared,
        decoder: JSONDecoder = .sift,
        encoder: JSONEncoder = JSONEncoder()
    ) {
        self.configuration = configuration
        self.tokenProvider = tokenProvider
        self.session = session
        self.decoder = decoder
        self.encoder = encoder
    }

    public func fetchFeed(limit: Int = defaultFeedLimit, cursor: String? = nil) async throws -> FeedPage {
        var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor, !cursor.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await sendAuthenticated(method: "GET", path: "/v1/feed", query: items, body: Optional<Data>.none)
    }

    public func getInstructions() async throws -> InstructionsDocument {
        try await sendAuthenticated(method: "GET", path: "/v1/instructions", query: [], body: Optional<Data>.none)
    }

    public func putInstructions(_ request: PutInstructionsRequest) async throws -> InstructionsDocument {
        let body = try JSONEncoder.sift.encode(request)
        return try await sendAuthenticated(method: "PUT", path: "/v1/instructions", query: [], body: body)
    }

    public func refresh() async throws -> RefreshAcceptedResponse {
        try await sendAuthenticated(method: "POST", path: "/v1/refresh", query: [], body: Data("{}".utf8))
    }

    public func signInWithApple(identityToken: String) async throws -> AuthTokenResponse {
        let body = try encoder.encode(AppleAuthRequest(identityToken: identityToken))
        return try await sendUnauthenticated(method: "POST", path: "/v1/auth/apple", body: body)
    }

    public func refreshSession(refreshToken: String) async throws -> AuthTokenResponse {
        let body = try encoder.encode(RefreshAuthRequest(refreshToken: refreshToken))
        return try await sendUnauthenticated(method: "POST", path: "/v1/auth/refresh", body: body)
    }

    public func logout(refreshToken: String) async throws {
        let body = try encoder.encode(RefreshAuthRequest(refreshToken: refreshToken))
        try await sendUnauthenticatedNoContent(method: "POST", path: "/v1/auth/logout", body: body)
    }

    private func sendAuthenticated<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?
    ) async throws -> Response {
        let token = try await requireAccessToken()
        do {
            return try await send(
                method: method,
                path: path,
                query: query,
                body: body,
                accessToken: token
            )
        } catch let error as SiftAPIError {
            guard case .unauthorized = error else { throw error }
            let refreshed = try await refreshAccessToken(failedAccessToken: token)
            return try await send(
                method: method,
                path: path,
                query: query,
                body: body,
                accessToken: refreshed
            )
        }
    }

    private func sendUnauthenticated<Response: Decodable>(
        method: String,
        path: String,
        body: Data?
    ) async throws -> Response {
        try await send(method: method, path: path, query: [], body: body, accessToken: nil)
    }

    private func sendUnauthenticatedNoContent(method: String, path: String, body: Data?) async throws {
        let request = try makeRequest(method: method, path: path, query: [], body: body, accessToken: nil)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SiftAPIError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SiftAPIError.transport("The server returned a non-HTTP response.")
        }

        if (200..<300).contains(http.statusCode) {
            return
        }
        throw mapError(status: http.statusCode, data: data, headers: http)
    }

    private func send<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?,
        accessToken: String?
    ) async throws -> Response {
        let request = try makeRequest(
            method: method,
            path: path,
            query: query,
            body: body,
            accessToken: accessToken
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SiftAPIError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SiftAPIError.transport("The server returned a non-HTTP response.")
        }

        if (200..<300).contains(http.statusCode) {
            do {
                return try decoder.decode(Response.self, from: data)
            } catch {
                throw SiftAPIError.decoding("Could not decode the server response.")
            }
        }

        throw mapError(status: http.statusCode, data: data, headers: http)
    }

    func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?,
        accessToken: String? = nil
    ) throws -> URLRequest {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw SiftAPIError.invalidBaseURL
        }

        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let requestPath = path.hasPrefix("/") ? path : "/\(path)"
        if basePath.isEmpty {
            components.path = requestPath
        } else {
            components.path = "/\(basePath)\(requestPath)"
        }
        components.queryItems = query.isEmpty ? nil : query

        guard let url = components.url else {
            throw SiftAPIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func requireAccessToken() async throws -> String {
        guard let tokenProvider else {
            throw SiftAPIError.unauthorized
        }
        return try await tokenProvider.currentAccessToken()
    }

    private func refreshAccessToken(failedAccessToken: String) async throws -> String {
        guard let tokenProvider else {
            throw SiftAPIError.unauthorized
        }
        return try await tokenProvider.refreshIfNeeded(failedAccessToken: failedAccessToken)
    }

    private func mapError(status: Int, data: Data, headers: HTTPURLResponse) -> SiftAPIError {
        let body = try? decoder.decode(APIErrorBody.self, from: data)
        let message = body?.error ?? HTTPURLResponse.localizedString(forStatusCode: status)

        switch status {
        case 401:
            return .unauthorized
        case 429:
            var snapshot = body?.cooldownSnapshot ?? CooldownSnapshot()
            if snapshot.retryAfterSeconds == nil, let header = headers.value(forHTTPHeaderField: "Retry-After"), let seconds = Int(header) {
                snapshot.retryAfterSeconds = seconds
            }
            return .cooldown(snapshot, message: message.isEmpty ? "Refresh cooldown active." : message)
        case 503:
            return .refreshUnconfigured(message)
        default:
            return .http(status: status, message: message)
        }
    }
}
