import Foundation
import XCTest
@testable import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ExpansionLeadFetcherTests: XCTestCase {
    private var fetcher: ExpansionLeadFetcher!
    private var handleStore: InMemoryYouTubeHandleChannelIDStore!
    private let channelID = "UCBJycsmduvYEL83R_U4JriQ"

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        handleStore = InMemoryYouTubeHandleChannelIDStore()
        fetcher = ExpansionLeadFetcher(
            session: MockURLProtocol.makeSession(),
            handleChannelIDStore: handleStore
        )
    }

    override func tearDown() {
        MockURLProtocol.reset()
        fetcher = nil
        handleStore = nil
        super.tearDown()
    }

    func testYouTubeHTMLLargerThanDefaultCapSucceedsUnderEightMegabyteLimit() async throws {
        let html = Self.channelHTML(channelID: channelID, handle: "3blue1brown", minimumBytes: 2_600_000)
        XCTAssertGreaterThan(html.utf8.count, SourceFetchLimits.maxHTMLBytes)
        XCTAssertLessThanOrEqual(html.utf8.count, SourceFetchLimits.maxYouTubeHTMLBytes)

        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.host, "www.youtube.com")
            XCTAssertEqual(request.url?.path, "/@3blue1brown")
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "text/html",
                    "Content-Length": "\(html.utf8.count)",
                ],
                body: Data(html.utf8)
            )
        }

        let url = URL(string: "https://www.youtube.com/@3blue1brown")!
        let fetched = try await fetcher.fetchHTML(from: url)
        XCTAssertEqual(fetched.utf8.count, html.utf8.count)
        XCTAssertEqual(handleStore.channelID(forHandle: "@3blue1brown"), channelID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testNonYouTubeHTMLAboveTwoMegabytesIsRejected() async {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.host, "example.com")
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxHTMLBytes + 8)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "text/html",
                    "Content-Length": "\(body.count)",
                ],
                body: body
            )
        }

        do {
            _ = try await fetcher.fetchHTML(from: URL(string: "https://example.com/article")!)
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testYouTubeHTMLAboveEightMegabytesIsRejected() async {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@huge")
            let body = Data(repeating: 0x61, count: SourceFetchLimits.maxYouTubeHTMLBytes + 8)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "text/html",
                    "Content-Length": "\(body.count)",
                ],
                body: body
            )
        }

        do {
            _ = try await fetcher.fetchHTML(from: URL(string: "https://www.youtube.com/@huge")!)
            XCTFail("expected oversized response")
        } catch let error as SourceFetchError {
            XCTAssertEqual(error, .oversizedResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testHandleCacheHitSkipsYouTubeHTMLDownload() async throws {
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        MockURLProtocol.setHandler { _ in
            XCTFail("cached YouTube identity resolution must not download HTML")
            return .init(status: 500, headers: [:], body: Data())
        }

        let identity = try await fetcher.resolveYouTubeIdentity(
            for: URL(string: "https://www.youtube.com/@mkbhd")!
        )
        XCTAssertEqual(identity.handle, "@mkbhd")
        XCTAssertEqual(identity.channelID, channelID)
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)

        let resolved = try await fetcher.canonicalYouTubeChannelID(for: "@mkbhd")
        XCTAssertEqual(resolved, channelID)
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)
    }

    func testFetchHTMLReturnsRealHTMLEvenWhenHandleIsCached() async throws {
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        let realHTML = """
        <html><head><title>MKBHD</title>
        <link rel="canonical" href="https://www.youtube.com/@mkbhd">
        </head><body>real channel page</body></html>
        """
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@mkbhd")
            return .init(
                status: 200,
                headers: ["Content-Type": "text/html"],
                body: Data(realHTML.utf8)
            )
        }

        let html = try await fetcher.fetchHTML(from: URL(string: "https://www.youtube.com/@mkbhd")!)
        XCTAssertEqual(html, realHTML)
        XCTAssertTrue(html.contains("real channel page"))
        XCTAssertFalse(html.contains("youtube.com/channel/\(channelID)"))
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testResolveYouTubeIdentityCacheMissFetchesHTMLAndPopulatesCache() async throws {
        let realHTML = """
        <html><head>
        <link rel="canonical" href="https://www.youtube.com/channel/\(channelID)">
        <link rel="canonical" href="https://www.youtube.com/@mkbhd">
        </head></html>
        """
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@mkbhd")
            return .init(
                status: 200,
                headers: ["Content-Type": "text/html"],
                body: Data(realHTML.utf8)
            )
        }

        let identity = try await fetcher.resolveYouTubeIdentity(
            for: URL(string: "https://www.youtube.com/@mkbhd")!
        )
        XCTAssertEqual(identity.handle, "@mkbhd")
        XCTAssertEqual(identity.channelID, channelID)
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), channelID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)

        MockURLProtocol.setHandler { _ in
            XCTFail("repeat identity resolution must use the handle cache")
            return .init(status: 500, headers: [:], body: Data())
        }
        let cached = try await fetcher.resolveYouTubeIdentity(
            for: URL(string: "https://www.youtube.com/@MKBHD")!
        )
        XCTAssertEqual(cached.channelID, channelID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testCanonicalHandleResolutionPopulatesCacheAndSkipsRepeatHTML() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/@mkbhd")
            return .init(
                status: 200,
                headers: ["Content-Type": "text/html"],
                body: Data(#"<link rel="canonical" href="https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ">"#.utf8)
            )
        }

        let first = try await fetcher.canonicalYouTubeChannelID(for: "@mkbhd")
        XCTAssertEqual(first, channelID)
        XCTAssertEqual(handleStore.channelID(forHandle: "@mkbhd"), channelID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)

        let second = try await fetcher.canonicalYouTubeChannelID(for: "@MKBHD")
        XCTAssertEqual(second, channelID)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testYouTubeLeadFetchReusesCachedChannelIDForAtomFeed() async throws {
        handleStore.store(channelID: channelID, forHandle: "@mkbhd")
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/feeds/videos.xml")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "channel_id" })?.value, self.channelID)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/atom+xml"],
                body: Data(Self.sampleFeed.utf8)
            )
        }

        let lead = ExpansionLead(
            id: "youtube:@mkbhd",
            kind: .youtubeChannel,
            value: "@mkbhd",
            provenancePostID: "post-1",
            provenanceLabel: "MKBHD",
            weight: 1,
            lastEngagedAt: Date()
        )
        let posts = try await fetcher.fetchCandidates(for: lead, limit: 1)
        XCTAssertEqual(posts.map(\.title), ["First video"])
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
        XCTAssertEqual(MockURLProtocol.requestCount(path: "/@mkbhd"), 0)
    }

    func testYouTubeHTMLHostNormalizationIsASCIIOnlyAndStripsTrailingDots() {
        XCTAssertTrue(ExpansionLeadFetcher.isYouTubeHTMLURL(URL(string: "https://WWW.YouTube.COM./@mkbhd")!))
        XCTAssertTrue(ExpansionLeadFetcher.isYouTubeHTMLURL(URL(string: "https://m.youtube.com/@mkbhd")!))
        XCTAssertFalse(ExpansionLeadFetcher.isYouTubeHTMLURL(URL(string: "https://example.com/article")!))
        XCTAssertFalse(ExpansionLeadFetcher.isYouTubeHTMLURL(URL(string: "https://youtuK.be/@mkbhd")!))
        if let lookalike = URL(string: "https://you%E2%84%AAtube.com/@mkbhd") {
            XCTAssertFalse(ExpansionLeadFetcher.isYouTubeHTMLURL(lookalike))
        }
    }

    private static func channelHTML(channelID: String, handle: String, minimumBytes: Int) -> String {
        let prefix = """
        <html><head>
        <link rel="canonical" href="https://www.youtube.com/channel/\(channelID)">
        <link rel="canonical" href="https://www.youtube.com/@\(handle)">
        </head><body>
        """
        let suffix = "</body></html>"
        let paddingCount = max(0, minimumBytes - prefix.utf8.count - suffix.utf8.count)
        return prefix + String(repeating: "x", count: paddingCount) + suffix
    }

    private static let sampleFeed = """
    <?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
      <title>MKBHD</title>
      <entry>
        <id>yt:video:abc123</id>
        <yt:videoId>abc123</yt:videoId>
        <title>First video</title>
        <link rel="alternate" href="https://www.youtube.com/watch?v=abc123"/>
        <author>
          <name>MKBHD</name>
        </author>
        <published>2026-12-25T12:00:00+00:00</published>
      </entry>
    </feed>
    """
}
