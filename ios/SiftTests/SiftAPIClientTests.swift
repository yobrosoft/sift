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
        let configuration = SiftAPIConfiguration(
            baseURL: URL(string: "https://sift.test")!,
            apiKey: "test-api-key"
        )
        client = SiftAPIClient(configuration: configuration, session: MockURLProtocol.makeSession())
    }

    override func tearDown() {
        MockURLProtocol.reset()
        client = nil
        super.tearDown()
    }

    func testFetchFeedSendsBearerTokenAndPaginationQuery() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-api-key")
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
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-api-key")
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

    func testConfigurationRejectsMissingValues() {
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "", apiKey: "key"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "not a url", apiKey: "key"))
    }

    func testConfigurationAcceptsHTTPAndHTTPS() throws {
        let https = try SiftAPIConfiguration.parse(baseURLString: "https://sift.example.com", apiKey: "key")
        XCTAssertEqual(https.baseURL.absoluteString, "https://sift.example.com")
        let http = try SiftAPIConfiguration.parse(baseURLString: "HTTP://localhost:8080", apiKey: "key")
        XCTAssertEqual(http.baseURL.host, "localhost")
    }

    func testConfigurationRejectsNonWebSchemes() {
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "javascript:alert(1)", apiKey: "key"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "file:///tmp/sift", apiKey: "key"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "ftp://files.example.com", apiKey: "key"))
        XCTAssertThrowsError(try SiftAPIConfiguration.parse(baseURLString: "sift://backend", apiKey: "key"))
    }
}
