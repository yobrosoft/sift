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
}
