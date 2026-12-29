import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class SourceHTTPClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testChunkAccumulatorAllowsExactMaxBytesAndRejectsOverflow() throws {
        var accumulator = SourceHTTPChunkAccumulator(maxBytes: 10)
        try accumulator.append(Data(repeating: 0x61, count: 6))
        try accumulator.append(Data(repeating: 0x62, count: 4))
        XCTAssertEqual(accumulator.data.count, 10)
        XCTAssertEqual(accumulator.data, Data(repeating: 0x61, count: 6) + Data(repeating: 0x62, count: 4))

        XCTAssertThrowsError(try accumulator.append(Data([0x63]))) { error in
            XCTAssertEqual(error as? SourceFetchError, .oversizedResponse)
        }
        XCTAssertEqual(accumulator.data.count, 10)
    }

    func testChunkAccumulatorRejectsMultiChunkOverflowOfMaxBytesPlusOne() {
        var accumulator = SourceHTTPChunkAccumulator(maxBytes: 10)
        XCTAssertNoThrow(try accumulator.append(Data(repeating: 0x61, count: 7)))
        XCTAssertThrowsError(try accumulator.append(Data(repeating: 0x62, count: 4))) { error in
            XCTAssertEqual(error as? SourceFetchError, .oversizedResponse)
        }
        XCTAssertEqual(accumulator.data.count, 7)
    }

    func testChunkAccumulatorContentLengthBoundary() {
        XCTAssertFalse(SourceHTTPChunkAccumulator.contentLengthExceedsLimit(10, maxBytes: 10))
        XCTAssertTrue(SourceHTTPChunkAccumulator.contentLengthExceedsLimit(11, maxBytes: 10))
        XCTAssertFalse(SourceHTTPChunkAccumulator.contentLengthExceedsLimit(-1, maxBytes: 10))
        XCTAssertFalse(SourceHTTPChunkAccumulator.contentLengthExceedsLimit(0, maxBytes: 10))
    }

    func testExactMaxBytesBoundaryPasses() async throws {
        let body = Data(repeating: 0x61, count: 32)
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Sift/1.0")
            XCTAssertEqual(request.timeoutInterval, SourceFetchLimits.requestTimeout)
            return .init(
                status: 200,
                headers: ["Content-Length": "\(body.count)"],
                body: body
            )
        }

        let data = try await SourceHTTPClient.get(
            session: MockURLProtocol.makeSession(),
            url: URL(string: "https://sift.test/exact")!,
            accept: "text/plain",
            maxBytes: 32
        )
        XCTAssertEqual(data, body)
    }

    func testMultiChunkOverflowCancelsAndThrowsOversizedResponse() async {
        MockURLProtocol.setHandler { _ in
            var stub = MockURLProtocol.Stub(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: Data(repeating: 0x61, count: 11)
            )
            stub.chunkSize = 4
            return stub
        }

        do {
            _ = try await SourceHTTPClient.get(
                session: MockURLProtocol.makeSession(),
                url: URL(string: "https://sift.test/overflow")!,
                accept: "application/octet-stream",
                maxBytes: 10
            )
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testContentLengthAboveMaxBytesRejectsBeforeBody() async {
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Length": "11"],
                body: Data(repeating: 0x61, count: 4)
            )
        }

        do {
            _ = try await SourceHTTPClient.get(
                session: MockURLProtocol.makeSession(),
                url: URL(string: "https://sift.test/length")!,
                accept: "application/octet-stream",
                maxBytes: 10
            )
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testNon2xxStatusIsPreserved() async {
        MockURLProtocol.setHandler { _ in
            .init(status: 404, headers: [:], body: Data("missing".utf8))
        }

        do {
            _ = try await SourceHTTPClient.get(
                session: MockURLProtocol.makeSession(),
                url: URL(string: "https://sift.test/missing")!,
                accept: "text/plain",
                maxBytes: 1024
            )
            XCTFail("expected HTTP error")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .httpStatus(404))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testLargeMultiMegabytePayloadCompletesCleanly() async throws {
        let body = Data(repeating: 0x78, count: 2_600_000)
        MockURLProtocol.setHandler { _ in
            var stub = MockURLProtocol.Stub(
                status: 200,
                headers: [
                    "Content-Type": "text/html",
                    "Content-Length": "\(body.count)",
                ],
                body: body
            )
            stub.chunkSize = 64 * 1024
            return stub
        }

        let data = try await SourceHTTPClient.get(
            session: MockURLProtocol.makeSession(),
            url: URL(string: "https://sift.test/channel")!,
            accept: "text/html",
            maxBytes: 8_388_608
        )
        XCTAssertEqual(data.count, 2_600_000)
        XCTAssertEqual(data, body)
    }

    func testTaskCancelMapsToCancellationError() async {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "request started")
        MockURLProtocol.onRequestStarted = { _ in started.fulfill() }
        MockURLProtocol.setHandler { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/plain"],
                body: Data("ok".utf8),
                hold: hold
            )
        }

        let session = MockURLProtocol.makeSession()
        let task = Task {
            try await SourceHTTPClient.get(
                session: session,
                url: URL(string: "https://sift.test/cancel")!,
                accept: "text/plain",
                maxBytes: 1024
            )
        }

        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        hold.signal()

        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // Matches SourceHTTPClient cancellation mapping.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }

    func testXHTTPSessionDelegateStillWorksAlongsideSourceHTTPClient() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Sift/1.0")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"ok":true}"#.utf8)
            )
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.timeoutIntervalForRequest = SourceFetchLimits.requestTimeout
        configuration.timeoutIntervalForResource = SourceFetchLimits.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        let session = URLSession(
            configuration: configuration,
            delegate: XRedirectDenyingDelegate(),
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        let data = try await SourceHTTPClient.get(
            session: session,
            url: URL(string: "https://api.x.com/2/tweets/search/recent")!,
            accept: "application/json",
            maxBytes: SourceFetchLimits.maxJSONBytes,
            extraHeaders: ["Authorization": "Bearer test-token"]
        )
        XCTAssertEqual(data, Data(#"{"ok":true}"#.utf8))
    }

    func testXRedirectRefusalSurvivesSourceHTTPClientTaskDelegate() async {
        MockURLProtocol.setHandler { request in
            if request.url?.host == "evil.example" {
                XCTFail("redirect target must not be requested")
                return .init(status: 200, headers: [:], body: Data("stolen".utf8))
            }
            XCTAssertEqual(request.url?.host, "api.x.com")
            return .init(
                status: 302,
                headers: ["Location": "https://evil.example/steal"],
                body: Data()
            )
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.timeoutIntervalForRequest = SourceFetchLimits.requestTimeout
        configuration.timeoutIntervalForResource = SourceFetchLimits.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        let session = URLSession(
            configuration: configuration,
            delegate: XRedirectDenyingDelegate(),
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        do {
            _ = try await SourceHTTPClient.get(
                session: session,
                url: URL(string: "https://api.x.com/2/tweets/search/recent")!,
                accept: "application/json",
                maxBytes: SourceFetchLimits.maxJSONBytes,
                extraHeaders: ["Authorization": "Bearer test-token"]
            )
            XCTFail("expected HTTP 302 after refused redirect")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .httpStatus(302))
        } catch {
            XCTFail("unexpected error \(error)")
        }

        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(MockURLProtocol.recordedRequests.first?.request.url?.host, "api.x.com")
        XCTAssertFalse(
            MockURLProtocol.recordedRequests.contains { $0.request.url?.host == "evil.example" }
        )
    }

    #if !canImport(FoundationNetworking)
    func testStreamTaskDelegateDoesNotImplementRedirectCallback() {
        let delegate = SourceHTTPStreamDelegate(maxBytes: 16)
        let selector = #selector(
            URLSessionTaskDelegate.urlSession(
                _:task:willPerformHTTPRedirection:newRequest:completionHandler:
            )
        )
        XCTAssertFalse(
            delegate.responds(to: selector),
            "task delegate must leave redirects to session.delegate"
        )
    }
    #endif
}
