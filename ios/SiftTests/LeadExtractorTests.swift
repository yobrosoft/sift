import Foundation
import XCTest
@testable import SiftCore

final class LeadExtractorTests: XCTestCase {
    func testGitHubRepoHostNormalizationIsASCIIOnlyAndStripsTrailingDots() {
        XCTAssertEqual(
            LeadExtractor.githubRepo(from: URL(string: "https://GitHub.COM./Yobrosoft/Sift.git")!),
            "yobrosoft/sift"
        )
        XCTAssertEqual(
            LeadExtractor.githubRepo(from: URL(string: "https://WWW.GITHUB.COM/yobrosoft/sift")!),
            "yobrosoft/sift"
        )
        XCTAssertNil(LeadExtractor.githubRepo(from: URL(string: "https://github.com.evil.example/yobrosoft/sift")!))
        if let lookalike = URL(string: "https://githu%C4%B0.com/yobrosoft/sift") {
            XCTAssertNil(LeadExtractor.githubRepo(from: lookalike))
        }
    }

    func testYouTubeChannelHostNormalizationIsASCIIOnlyAndStripsTrailingDots() {
        XCTAssertEqual(
            LeadExtractor.youtubeChannel(from: URL(string: "https://WWW.YouTube.COM./@MKBHD")!),
            "@mkbhd"
        )
        XCTAssertEqual(
            LeadExtractor.youtubeChannel(from: URL(string: "https://m.youtube.com./channel/UCBJycsmduvYEL83R_U4JriQ")!),
            "UCBJycsmduvYEL83R_U4JriQ"
        )
        XCTAssertNil(LeadExtractor.youtubeChannel(from: URL(string: "https://youtube.com.evil.example/@mkbhd")!))
        XCTAssertNil(LeadExtractor.youtubeChannel(from: URL(string: "https://youtuK.be/@mkbhd")!))
    }

    func testXHandleNormalizationAndValidation() {
        XCTAssertEqual(LeadExtractor.normalizedXHandle("  @OpenAI  "), "openai")
        XCTAssertEqual(LeadExtractor.normalizedXHandle("Karpathy"), "karpathy")
        XCTAssertEqual(LeadExtractor.xAuthorLeadID(handle: "@OpenAI"), "x:openai")
        XCTAssertNil(LeadExtractor.normalizedXHandle(""))
        XCTAssertNil(LeadExtractor.normalizedXHandle("   "))
        XCTAssertNil(LeadExtractor.normalizedXHandle("@"))
        XCTAssertNil(LeadExtractor.normalizedXHandle("this_handle_is_too_long"))
        XCTAssertNil(LeadExtractor.normalizedXHandle("bad-handle"))
        XCTAssertNil(LeadExtractor.normalizedXHandle("hello world"))
        XCTAssertNil(LeadExtractor.normalizedXHandle("名前"))
    }

    func testXAuthorAndReplyParentLeadsAreExtractedFromXPostsOnly() {
        let reply = Post(
            id: "x-reply",
            platform: .x,
            url: URL(string: "https://x.com/ada/status/2")!,
            authorName: "Ada Lovelace",
            authorHandle: "@Ada",
            summary: "Reply",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100),
            replyTo: ReplyContext(
                authorName: "Grace Hopper",
                authorHandle: "GHopper",
                text: "Keep ranking on device."
            )
        )
        let leads = LeadExtractor.leads(from: reply)
        XCTAssertEqual(Set(leads.map(\.id)), Set(["x:ada", "x:ghopper"]))
        XCTAssertTrue(leads.allSatisfy { $0.kind == .xAuthor })

        let web = Post(
            id: "web-1",
            platform: .web,
            url: URL(string: "https://example.com/story")!,
            authorName: "Ada",
            authorHandle: "@ada",
            summary: "Not an X post",
            publishedAt: Date(timeIntervalSince1970: 1_798_200_000),
            curatedAt: Date(timeIntervalSince1970: 1_798_200_100)
        )
        XCTAssertFalse(LeadExtractor.leads(from: web).contains(where: { $0.kind == .xAuthor }))
    }
}
