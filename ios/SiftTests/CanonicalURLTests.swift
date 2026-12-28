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
        XCTAssertEqual(canonical, "https://x.com/joel/status/99")
    }

    func testTrailingDotHostAndTrackingParamsAreNormalized() {
        XCTAssertEqual(
            CanonicalURL.key(for: URL(string: "HTTPS://Example.COM./Path/?utm_source=hn&b=2&a=1#frag")!),
            "https://example.com/Path?a=1&b=2"
        )
    }

    func testSharedCanonicalURLFixture() throws {
        let fixture = try loadSharedCanonicalURLFixture()
        XCTAssertFalse(fixture.cases.isEmpty, "shared fixture has no cases")
        for testCase in fixture.cases {
            let url = try XCTUnwrap(URL(string: testCase.input), testCase.name)
            XCTAssertEqual(
                CanonicalURL.key(for: url),
                testCase.canonical,
                "\(testCase.category): \(testCase.name)"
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
