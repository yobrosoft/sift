import Foundation
import XCTest
@testable import SiftCore

final class JSONCodingTests: XCTestCase {
    func testFeedPageDecodesPostsAndCursor() throws {
        let json = """
        {
          "posts": [
            {
              "id": "abc",
              "platform": "youtube",
              "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
              "author_name": "Ada",
              "author_handle": "@ada",
              "title": "A talk",
              "summary": "One sentence takeaway.",
              "thumbnail_url": "https://img.example/thumb.jpg",
              "tags": ["ai"],
              "published_at": "2026-12-25T12:00:00Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": "Y3Vyc29y"
        }
        """.data(using: .utf8)!

        let page = try JSONDecoder.sift.decode(FeedPage.self, from: json)
        XCTAssertEqual(page.posts.count, 1)
        XCTAssertEqual(page.nextCursor, "Y3Vyc29y")
        XCTAssertEqual(page.posts[0].platform, .youtube)
        XCTAssertEqual(page.posts[0].title, "A talk")
        XCTAssertEqual(page.posts[0].thumbnailURL?.absoluteString, "https://img.example/thumb.jpg")
        XCTAssertEqual(page.posts[0].authorHandle, "@ada")
    }

    func testFeedPageTreatsNullCursorAndOmittedOptionalsAsEmpty() throws {
        let json = """
        {
          "posts": [
            {
              "id": "abc",
              "platform": "rss",
              "url": "https://example.com/p/1",
              "author_name": "Ada",
              "author_handle": "ada",
              "summary": "Takeaway.",
              "tags": [],
              "published_at": "2026-12-25T12:00:00.000Z",
              "curated_at": "2026-12-26T02:20:00Z"
            }
          ],
          "next_cursor": null
        }
        """.data(using: .utf8)!

        let page = try JSONDecoder.sift.decode(FeedPage.self, from: json)
        XCTAssertNil(page.nextCursor)
        XCTAssertNil(page.posts[0].title)
        XCTAssertNil(page.posts[0].thumbnailURL)
        XCTAssertEqual(page.posts[0].platform, .rss)
    }

    func testInstructionsDecodeWithoutHardeningFields() throws {
        let json = """
        {
          "instructions": "",
          "updated_at": null,
          "last_refresh_requested_at": null
        }
        """.data(using: .utf8)!

        let document = try JSONDecoder.sift.decode(InstructionsDocument.self, from: json)
        XCTAssertEqual(document.instructions, "")
        XCTAssertNil(document.updatedAt)
        XCTAssertNil(document.lastRefreshRequestedAt)
        XCTAssertNil(document.retryAt)
        XCTAssertNil(document.cooldownSeconds)
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: document.cooldown), 0)
    }

    func testInstructionsDecodeOptionalCooldownFields() throws {
        let json = """
        {
          "instructions": "Prefer primary sources.",
          "updated_at": "2026-12-26T02:20:00Z",
          "last_refresh_requested_at": "2026-12-26T02:21:00Z",
          "retry_at": "2026-12-26T02:26:00Z",
          "cooldown_seconds": 300
        }
        """.data(using: .utf8)!

        let document = try JSONDecoder.sift.decode(InstructionsDocument.self, from: json)
        XCTAssertEqual(document.cooldownSeconds, 300)
        XCTAssertEqual(document.retryAt, RFC3339.parse("2026-12-26T02:26:00Z"))
    }

    func testPutInstructionsEncodesSnakeCase() throws {
        let payload = PutInstructionsRequest(instructions: "No outrage bait.", triggerRefresh: true)
        let data = try JSONEncoder.sift.encode(payload)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["instructions"] as? String, "No outrage bait.")
        XCTAssertEqual(object?["trigger_refresh"] as? Bool, true)
        XCTAssertNil(object?["triggerRefresh"])
    }

    func testPutInstructionsPartialRefreshCooldown() throws {
        let json = """
        {
          "instructions": "Saved even if refresh is cooling down.",
          "updated_at": "2026-12-26T02:22:00Z",
          "last_refresh_requested_at": "2026-12-26T02:21:00Z",
          "refresh": {
            "status": "cooldown",
            "retry_after_seconds": 240,
            "error": "refresh cooldown active"
          }
        }
        """.data(using: .utf8)!

        let document = try JSONDecoder.sift.decode(InstructionsDocument.self, from: json)
        XCTAssertEqual(document.instructions, "Saved even if refresh is cooling down.")
        XCTAssertEqual(document.refresh?.status, "cooldown")
        XCTAssertEqual(document.refresh?.retryAfterSeconds, 240)
        XCTAssertTrue(document.refresh?.userFacingMessage.contains("Instructions saved") == true)
    }

    func testRefreshAcceptedAndCooldownErrorBodies() throws {
        let accepted = """
        {
          "status": "refresh_requested",
          "last_refresh_requested_at": "2026-12-26T02:21:00Z",
          "retry_at": "2026-12-26T02:26:00Z",
          "cooldown_seconds": 300
        }
        """.data(using: .utf8)!
        let response = try JSONDecoder.sift.decode(RefreshAcceptedResponse.self, from: accepted)
        XCTAssertEqual(response.status, "refresh_requested")
        XCTAssertEqual(response.cooldown.retryAt, RFC3339.parse("2026-12-26T02:26:00Z"))

        let limited = """
        {
          "error": "refresh cooldown active",
          "retry_after_seconds": 120
        }
        """.data(using: .utf8)!
        let error = try JSONDecoder.sift.decode(APIErrorBody.self, from: limited)
        XCTAssertEqual(error.retryAfterSeconds, 120)
        XCTAssertNil(error.retryAt)
    }

    func testCooldownFallbackUsesLastRefreshWhenHardeningFieldsAreAbsent() {
        let last = RFC3339.parse("2026-12-26T02:21:00Z")!
        let now = RFC3339.parse("2026-12-26T02:22:00Z")!
        let snapshot = CooldownSnapshot(lastRefreshRequestedAt: last)
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: snapshot, now: now), 240)
    }

    func testCooldownPrefersRetryAtOverFallback() {
        let now = RFC3339.parse("2026-12-26T02:22:00Z")!
        let snapshot = CooldownSnapshot(
            retryAt: RFC3339.parse("2026-12-26T02:23:30Z"),
            cooldownSeconds: 300,
            retryAfterSeconds: 10,
            lastRefreshRequestedAt: RFC3339.parse("2026-12-26T02:21:00Z")
        )
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: snapshot, now: now), 90)
    }

    func testRetryAfterOnlyCooldownStaysFixedUntilAnchored() {
        let now = RFC3339.parse("2026-12-26T02:22:00Z")!
        let later = now.addingTimeInterval(5)
        let snapshot = CooldownSnapshot(retryAfterSeconds: 20)

        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: snapshot, now: now), 20)
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: snapshot, now: later), 20)

        let anchored = RefreshCooldown.anchored(snapshot, now: now)
        XCTAssertEqual(anchored.retryAt, now.addingTimeInterval(20))
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: anchored, now: now), 20)
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: anchored, now: later), 15)
        XCTAssertEqual(RefreshCooldown.remainingSeconds(from: anchored, now: now.addingTimeInterval(20)), 0)
    }

    func testAnchoredCooldownLeavesExistingRetryAtUnchanged() {
        let now = RFC3339.parse("2026-12-26T02:22:00Z")!
        let retryAt = RFC3339.parse("2026-12-26T02:23:30Z")!
        let snapshot = CooldownSnapshot(retryAt: retryAt, retryAfterSeconds: 20)
        let anchored = RefreshCooldown.anchored(snapshot, now: now)
        XCTAssertEqual(anchored.retryAt, retryAt)
    }
}
