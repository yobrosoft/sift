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
}
