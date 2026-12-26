import Foundation
import XCTest
@testable import SiftCore

final class WebURLTests: XCTestCase {
    func testAcceptsHTTPAndHTTPS() {
        XCTAssertEqual(
            WebURL.safariURL(from: "https://example.com/post")?.absoluteString,
            "https://example.com/post"
        )
        XCTAssertEqual(
            WebURL.safariURL(from: "http://example.com/post")?.absoluteString,
            "http://example.com/post"
        )
    }

    func testAcceptsUppercaseSchemes() {
        XCTAssertNotNil(WebURL.safariURL(from: "HTTPS://example.com/post"))
        XCTAssertNotNil(WebURL.safariURL(from: "HTTP://example.com/post"))
        XCTAssertEqual(WebURL.safariURL(from: URL(string: "HTTPS://example.com/a")!)?.host, "example.com")
    }

    func testRejectsNonWebSchemes() {
        XCTAssertNil(WebURL.safariURL(from: "javascript:alert(1)"))
        XCTAssertNil(WebURL.safariURL(from: "file:///tmp/post.html"))
        XCTAssertNil(WebURL.safariURL(from: "tel:+15555550100"))
        XCTAssertNil(WebURL.safariURL(from: "mailto:ada@example.com"))
    }

    func testRejectsMissingHostAndMalformedURLs() {
        XCTAssertNil(WebURL.safariURL(from: "https://"))
        XCTAssertNil(WebURL.safariURL(from: "/relative/path"))
        XCTAssertNil(WebURL.safariURL(from: "not a url"))
        XCTAssertNil(WebURL.safariURL(from: ""))
        if let hostless = URL(string: "https:") {
            XCTAssertNil(WebURL.safariURL(from: hostless))
        }
    }

    func testHTTPURLRejectsCredentialsAndNonWebSchemes() {
        XCTAssertEqual(
            WebURL.httpURL(from: "https://cdn.example/avatar.jpg")?.absoluteString,
            "https://cdn.example/avatar.jpg"
        )
        XCTAssertNil(WebURL.httpURL(from: "https://user:secret@cdn.example/avatar.jpg"))
        XCTAssertNil(WebURL.httpURL(from: "https://user@cdn.example/avatar.jpg"))
        XCTAssertNil(WebURL.httpURL(from: "javascript:alert(1)"))
        XCTAssertNil(WebURL.httpURL(from: "file:///tmp/post.html"))
        XCTAssertNil(WebURL.httpURL(from: "https://"))
        XCTAssertNil(WebURL.httpURL(from: "  "))
    }

    func testHTTPURLRejectsOverlongURLs() {
        let allowed = "https://example.com/" + String(repeating: "a", count: WebURL.maxHTTPURLLength - "https://example.com/".count)
        XCTAssertEqual(allowed.count, WebURL.maxHTTPURLLength)
        XCTAssertNotNil(WebURL.httpURL(from: allowed))

        let tooLong = allowed + "x"
        XCTAssertEqual(tooLong.count, WebURL.maxHTTPURLLength + 1)
        XCTAssertNil(WebURL.httpURL(from: tooLong))
        if let constructed = URL(string: tooLong) {
            XCTAssertNil(WebURL.httpURL(from: constructed))
        }
    }
}
