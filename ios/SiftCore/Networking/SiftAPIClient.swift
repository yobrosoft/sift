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
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        configuration: SiftAPIConfiguration,
        session: URLSession = .shared,
        decoder: JSONDecoder = .sift,
        encoder: JSONEncoder = .sift
    ) {
        self.configuration = configuration
        self.session = session
        self.decoder = decoder
        self.encoder = encoder
    }

    public func fetchFeed(limit: Int = defaultFeedLimit, cursor: String? = nil) async throws -> FeedPage {
        var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor, !cursor.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await send(method: "GET", path: "/v1/feed", query: items, body: Optional<Data>.none)
    }

    public func getInstructions() async throws -> InstructionsDocument {
        try await send(method: "GET", path: "/v1/instructions", query: [], body: Optional<Data>.none)
    }

    public func putInstructions(_ request: PutInstructionsRequest) async throws -> InstructionsDocument {
        let body = try encoder.encode(request)
        return try await send(method: "PUT", path: "/v1/instructions", query: [], body: body)
    }

    public func refresh() async throws -> RefreshAcceptedResponse {
        try await send(method: "POST", path: "/v1/refresh", query: [], body: Data("{}".utf8))
    }

    private func send<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?
    ) async throws -> Response {
        let request = try makeRequest(method: method, path: path, query: query, body: body)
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

    func makeRequest(method: String, path: String, query: [URLQueryItem], body: Data?) throws -> URLRequest {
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
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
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
