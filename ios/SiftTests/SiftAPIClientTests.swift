import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class SiftAPIClientTests: XCTestCase {
    private var client: SiftAPIClient!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        let configuration = SiftAPIConfiguration(baseURL: URL(string: "https://sift.test")!)
        client = SiftAPIClient(
            configuration: configuration,
            tokenProvider: StaticTokenProvider(token: "test-access-token"),
            session: MockURLProtocol.makeSession()
        )
    }

    override func tearDown() {
        MockURLProtocol.reset()
        client = nil
        super.tearDown()
    }

    func testFetchFeedSendsBearerTokenAndPaginationQuery() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-access-token")
            XCTAssertEqual(request.url?.path, "/v1/feed")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "limit" })?.value, "20")
            XCTAssertEqual(items.first(where: { $0.name == "cursor" })?.value, "abc123")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let page = try await client.fetchFeed(limit: 20, cursor: "abc123")
        XCTAssertTrue(page.posts.isEmpty)
        XCTAssertNil(page.nextCursor)
    }

    func testUnauthorizedMapsToAPIError() async {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"unauthorized"}"#.utf8)
            )
        }

        do {
            _ = try await client.fetchFeed()
            XCTFail("expected unauthorized")
        } catch let error as SiftAPIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testPutInstructionsSendsJSONBody() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/v1/instructions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-access-token")
            let body = MockURLProtocol.lastBody ?? Data()
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(object?["instructions"] as? String, "Prefer primary sources.")
            XCTAssertEqual(object?["trigger_refresh"] as? Bool, true)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"Prefer primary sources.","updated_at":"2026-12-26T02:20:00Z","last_refresh_requested_at":null,"refresh":{"status":"requested"}}"#.utf8)
            )
        }

        let saved = try await client.putInstructions(
            PutInstructionsRequest(instructions: "Prefer primary sources.", triggerRefresh: true)
        )
        XCTAssertEqual(saved.instructions, "Prefer primary sources.")
        XCTAssertEqual(saved.refresh?.status, "requested")
    }

    func testRefreshCooldownUsesRetryAfterSecondsFallback() async {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/refresh")
            return .init(
                status: 429,
                headers: ["Content-Type": "application/json", "Retry-After": "90"],
                body: Data(#"{"error":"refresh cooldown active","retry_after_seconds":90}"#.utf8)
            )
        }

        do {
            _ = try await client.refresh()
            XCTFail("expected cooldown")
        } catch let error as SiftAPIError {
            guard case .cooldown(let snapshot, let message) = error else {
                return XCTFail("expected cooldown, got \(error)")
            }
            XCTAssertEqual(snapshot.retryAfterSeconds, 90)
            XCTAssertEqual(message, "refresh cooldown active")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testRefreshCooldownPrefersRetryAtWhenPresent() async {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 429,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"refresh cooldown active","retry_after_seconds":90,"retry_at":"2026-12-26T02:26:00Z","cooldown_seconds":300}"#.utf8)
            )
        }

        do {
            _ = try await client.refresh()
            XCTFail("expected cooldown")
        } catch let error as SiftAPIError {
            guard case .cooldown(let snapshot, _) = error else {
                return XCTFail("expected cooldown, got \(error)")
            }
            XCTAssertEqual(snapshot.retryAt, RFC3339.parse("2026-12-26T02:26:00Z"))
            XCTAssertEqual(snapshot.cooldownSeconds, 300)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testRefreshAcceptedDecodesOptionalCooldownFields() async throws {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 202,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"status":"refresh_requested","last_refresh_requested_at":"2026-12-26T02:21:00Z"}"#.utf8)
            )
        }

        let response = try await client.refresh()
        XCTAssertEqual(response.status, "refresh_requested")
        XCTAssertEqual(response.lastRefreshRequestedAt, RFC3339.parse("2026-12-26T02:21:00Z"))
        XCTAssertNil(response.retryAt)
        XCTAssertNil(response.cooldownSeconds)
    }

    func testAppleSignInPostsIdentityTokenWithoutBearer() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/auth/apple")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let body = MockURLProtocol.lastBody ?? Data()
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(object?["identity_token"] as? String, "apple-identity-token")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"access_token":"access-1","token_type":"Bearer","expires_in":900,"refresh_token":"refresh-1","user_id":"joel"}"#.utf8)
            )
        }

        let unauthenticated = SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: URL(string: "https://sift.test")!),
            session: MockURLProtocol.makeSession()
        )
        let tokens = try await unauthenticated.signInWithApple(identityToken: "apple-identity-token")
        XCTAssertEqual(tokens.accessToken, "access-1")
        XCTAssertEqual(tokens.refreshToken, "refresh-1")
        XCTAssertEqual(tokens.userId, "joel")
        XCTAssertEqual(tokens.expiresIn, 900)
    }

    func testLogoutAcceptsNoContent() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/logout")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let body = MockURLProtocol.lastBody ?? Data()
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertEqual(object?["refresh_token"] as? String, "refresh-1")
            return .init(status: 204, headers: [:], body: Data())
        }

        let unauthenticated = SiftAPIClient(
            configuration: SiftAPIConfiguration(baseURL: URL(string: "https://sift.test")!),
            session: MockURLProtocol.makeSession()
        )
        try await unauthenticated.logout(refreshToken: "refresh-1")
    }

    func testConfigurationRejectsMissingValues() {
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: ""))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "not a url"))
    }

    func testConfigurationAcceptsHTTPAndHTTPS() throws {
        let https = try SiftAPIConfiguration.parse(baseURLString: "https://sift.example.com")
        XCTAssertEqual(https.baseURL.absoluteString, "https://sift.example.com")
        let http = try SiftAPIConfiguration.parse(baseURLString: "HTTP://localhost:8080")
        XCTAssertEqual(http.baseURL.host, "localhost")
    }

    func testConfigurationNormalizesTrailingSlashAndWhitespace() throws {
        let parsed = try SiftAPIConfiguration.parse(baseURLString: "  https://sift.example.com/  ")
        XCTAssertEqual(SiftAPIConfiguration.normalizedBaseURLString("https://sift.example.com/"), "https://sift.example.com")
        XCTAssertEqual(parsed.baseURL.host, "sift.example.com")
        XCTAssertEqual(
            SiftAPIConfiguration.defaultBaseURLString,
            "https://sift-api-151782966477.asia-southeast1.run.app"
        )
    }

    func testConfigurationRejectsNonWebSchemes() {
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "javascript:alert(1)"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "file:///tmp/sift"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "ftp://files.example.com"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "sift://backend"))
    }
}

private struct StaticTokenProvider: AccessTokenProviding {
    var token: String

    func currentAccessToken() async throws -> String { token }

    func refreshIfNeeded(failedAccessToken: String?) async throws -> String {
        throw SiftAPIError.unauthorized
    }
}
