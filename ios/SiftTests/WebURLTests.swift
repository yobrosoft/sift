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

    func testNormalizedHostUsesASCIILowercasingAndScalarDotTrimming() {
        XCTAssertEqual(WebURL.normalizedHost("Example.COM."), "example.com")
        XCTAssertEqual(WebURL.normalizedHost("EXAMPLE.com.."), "example.com")
        XCTAssertNil(WebURL.normalizedHost("  Twitter.COM  "))
        XCTAssertNil(WebURL.normalizedHost("x.com "))
        XCTAssertNil(WebURL.normalizedHost(" x.com"))
        XCTAssertEqual(WebURL.normalizedHost("TWİTTER.com"), "twİtter.com")
        XCTAssertEqual(WebURL.normalizedHost("twİtter.com"), "twİtter.com")
        XCTAssertEqual(WebURL.normalizedHost("K.example.com"), "K.example.com")
        XCTAssertEqual(WebURL.normalizedHost("[::1]"), "[::1]")
        XCTAssertNil(WebURL.normalizedHost(""))
        XCTAssertNil(WebURL.normalizedHost("..."))
        XCTAssertNil(WebURL.normalizedHost("   "))
        XCTAssertNotEqual(WebURL.normalizedHost("TWİTTER.com"), "twitter.com")
        XCTAssertNotEqual(WebURL.normalizedHost("K.example.com"), "k.example.com")
    }

    func testPercentDecodeUTF8DecodesMultiByteSequences() {
        XCTAssertEqual(WebURL.percentDecodeUTF8("tw%C4%B0tter.com"), "twİtter.com")
        XCTAssertEqual(WebURL.percentDecodeUTF8("%E2%84%AA.example.com"), "K.example.com")
        XCTAssertEqual(WebURL.percentDecodeUTF8("%E2%82%AC"), "€")
        XCTAssertEqual(WebURL.percentDecodeUTF8("example.com"), "example.com")
        XCTAssertEqual(WebURL.percentDecodeUTF8("%ZZ"), "%ZZ")
    }
}
