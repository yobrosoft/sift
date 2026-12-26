import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
final class AppModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testSaveSettingsClearsInstructionsDraft() throws {
        let model = makeModel()
        model.instructionsDraft = "old draft from previous server"
        try model.saveSettings(baseURLString: "https://sift-b.test", apiKey: "key-b")
        XCTAssertEqual(model.instructionsDraft, "")
        XCTAssertNil(model.instructions)
        XCTAssertTrue(model.posts.isEmpty)
    }

    func testStaleFeedResponseIsDroppedAfterSettingsChange() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "first feed request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.host == "sift-a.test" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.host == "sift-a.test" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "old", summary: "stale post").utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
            )
        }

        let model = makeModel()
        try model.saveSettings(baseURLString: "https://sift-a.test", apiKey: "key-a")

        let load = Task { await model.loadFeed(reset: true) }
        await fulfillment(of: [started], timeout: 2)

        try model.saveSettings(baseURLString: "https://sift-b.test", apiKey: "key-b")
        hold.signal()
        await load.value

        XCTAssertTrue(model.posts.isEmpty)
        XCTAssertEqual(model.settings.baseURLString, "https://sift-b.test")
    }

    func testStaleInstructionsResponseIsDroppedAfterSettingsChange() async throws {
        let hold = DispatchSemaphore(value: 0)
        let started = expectation(description: "instructions request started")
        MockURLProtocol.onRequestStarted = { request in
            if request.url?.path == "/v1/instructions", request.url?.host == "sift-a.test" {
                started.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            if request.url?.host == "sift-a.test" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"instructions":"from server A","updated_at":null,"last_refresh_requested_at":null}"#.utf8),
                    hold: hold
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"instructions":"from server B","updated_at":null,"last_refresh_requested_at":null}"#.utf8)
            )
        }

        let model = makeModel()
        try model.saveSettings(baseURLString: "https://sift-a.test", apiKey: "key-a")
        model.instructionsDraft = "local draft"

        let load = Task { await model.loadInstructions() }
        await fulfillment(of: [started], timeout: 2)

        try model.saveSettings(baseURLString: "https://sift-b.test", apiKey: "key-b")
        XCTAssertEqual(model.instructionsDraft, "")
        hold.signal()
        await load.value

        XCTAssertEqual(model.instructionsDraft, "")
        XCTAssertNil(model.instructions)
    }

    func testInFlightLoadMoreDoesNotAppendAfterFeedReset() async throws {
        let holdMore = DispatchSemaphore(value: 0)
        let moreStarted = expectation(description: "load more started")
        MockURLProtocol.onRequestStarted = { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                moreStarted.fulfill()
            }
        }
        MockURLProtocol.setHandler { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "cursor" })?
                .value
            if cursor == "page-2" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(Self.feedJSON(id: "stale-more", summary: "stale page").utf8),
                    hold: holdMore
                )
            }
            if request.url?.query?.contains("cursor=") == true {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"posts":[],"next_cursor":null}"#.utf8)
                )
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Self.feedJSON(id: "fresh", summary: "fresh post", nextCursor: "page-2").utf8)
            )
        }

        let model = makeModel()
        try model.saveSettings(baseURLString: "https://sift.test", apiKey: "key")
        await model.loadFeed(reset: true)
        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(model.nextCursor, "page-2")

        let loadMore = Task { await model.loadFeed(reset: false) }
        await fulfillment(of: [moreStarted], timeout: 2)

        await model.loadFeed(reset: true)
        holdMore.signal()
        await loadMore.value

        XCTAssertEqual(model.posts.map(\.id), ["fresh"])
        XCTAssertEqual(model.nextCursor, "page-2")
        XCTAssertFalse(model.posts.contains(where: { $0.id == "stale-more" }))
    }

    private func makeModel() -> AppModel {
        AppModel(
            settingsStore: SettingsStore(
                secrets: InMemorySecretStore(),
                persistence: InMemorySettingsPersistence()
            ),
            session: MockURLProtocol.makeSession()
        )
    }

    private static func feedJSON(id: String, summary: String, nextCursor: String? = nil) -> String {
        let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
        return """
        {
          "posts": [
            {
              "id": "\(id)",
              "platform": "web",
              "url": "https://example.com/\(id)",
              "author_name": "Ada",
              "author_handle": "@ada",
              "summary": "\(summary)",
              "tags": [],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": \(cursor)
        }
        """
    }
}
