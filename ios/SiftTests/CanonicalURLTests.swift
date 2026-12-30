import Foundation
import XCTest
@testable import SiftCore

final class CanonicalURLTests: XCTestCase {
    func testYouTubeAndShortLinksCanonicalizeToWatchURL() {
        let watch = CanonicalURL.key(for: URL(string: "https://www.youtube.com/watch?v=abc123")!)
        XCTAssertEqual(watch, CanonicalURL.key(for: URL(string: "https://youtu.be/abc123?si=sharetoken")!))
        XCTAssertEqual(watch, CanonicalURL.key(for: URL(string: "https://m.youtube.com/shorts/abc123?feature=share")!))
        XCTAssertEqual(watch, CanonicalURL.key(for: URL(string: "https://youtube.com/watch?v=abc123")!))
        XCTAssertEqual(watch, "https://youtube.com/watch?v=abc123")
    }

    func testTwitterHostsFoldToXAndDropShareParams() {
        let canonical = CanonicalURL.key(for: URL(string: "https://x.com/joel/status/99")!)
        XCTAssertEqual(canonical, CanonicalURL.key(for: URL(string: "https://twitter.com/joel/status/99/")!))
        XCTAssertEqual(canonical, CanonicalURL.key(for: URL(string: "https://www.twitter.com/joel/status/99?s=20&t=sharetoken")!))
        XCTAssertEqual(canonical, CanonicalURL.key(for: URL(string: "https://x.com/i/status/99")!))
        XCTAssertEqual(canonical, CanonicalURL.key(for: URL(string: "https://mobile.x.com/i/web/status/99")!))
        XCTAssertEqual(canonical, "https://x.com/i/status/99")
    }

    func testXStatusCanonicalizationLeavesNonMatchingURLsUntouched() {
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://x.com/jack")!), "https://x.com/jack")
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://x.com/i/status/abc")!), "https://x.com/i/status/abc")
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://x.com/jack/status/20/photo/1")!), "https://x.com/jack/status/20/photo/1")
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://api.x.com/2/status/20")!), "https://api.x.com/2/status/20")
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://notx.com/jack/status/20")!), "https://notx.com/jack/status/20")
        XCTAssertEqual(CanonicalURL.key(for: URL(string: "https://x.com:8080/jack/status/20")!), "https://x.com:8080/jack/status/20")
    }

    func testTrailingDotHostAndTrackingParamsAreNormalized() {
        XCTAssertEqual(
            CanonicalURL.key(for: URL(string: "HTTPS://Example.COM./Path/?utm_source=hn&b=2&a=1#frag")!),
            "https://example.com/Path?a=1&b=2"
        )
    }

    func testLookalikeUnicodeHostsDoNotFoldOntoX() {
        XCTAssertEqual(
            CanonicalURL.key(parsing: "https://TWİTTER.com/jack/status/20"),
            "https://twİtter.com/jack/status/20"
        )
        XCTAssertEqual(
            CanonicalURL.key(parsing: "https://tw%C4%B0tter.com/a"),
            "https://twİtter.com/a"
        )
        XCTAssertEqual(
            CanonicalURL.key(parsing: "https://K.example.com/a"),
            "https://K.example.com/a"
        )
        XCTAssertEqual(
            CanonicalURL.key(parsing: "https://%E2%84%AA.example.com/a"),
            "https://K.example.com/a"
        )
        XCTAssertNotEqual(
            CanonicalURL.key(parsing: "https://TWİTTER.com/jack/status/20"),
            CanonicalURL.key(parsing: "https://x.com/i/status/20")
        )
    }

    func testSharedCanonicalURLFixture() throws {
        let fixture = try loadSharedCanonicalURLFixture()
        XCTAssertFalse(fixture.cases.isEmpty, "shared fixture has no cases")
        for testCase in fixture.cases {
            XCTAssertEqual(
                CanonicalURL.key(parsing: testCase.input),
                testCase.canonical,
                "\(testCase.category): \(testCase.name)"
            )
            XCTAssertEqual(
                CanonicalURL.key(parsing: testCase.canonical),
                testCase.canonical,
                "idempotence \(testCase.category): \(testCase.name)"
            )
        }
    }
}

private struct CanonicalURLFixture: Decodable {
    let cases: [CanonicalURLFixtureCase]
}

private struct CanonicalURLFixtureCase: Decodable {
    let name: String
    let category: String
    let input: String
    let canonical: String
}

private func loadSharedCanonicalURLFixture() throws -> CanonicalURLFixture {
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let fixtureURL = repoRoot.appendingPathComponent("testdata/canonical_urls.json")
    let data = try Data(contentsOf: fixtureURL)
    return try JSONDecoder().decode(CanonicalURLFixture.self, from: data)
}
