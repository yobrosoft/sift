import Foundation
import XCTest

#if canImport(UIKit)
import SwiftUI
import UIKit
@testable import SiftCore
@testable import Sift

@MainActor
final class UISnapshotTests: XCTestCase {
    func testFeedAndSettingsSnapshotsAreWritten() throws {
        let directory = snapshotDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let model = makePreviewModel()
        try writeSnapshot(
            named: "feed-all.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(model)
        )

        model.setFeedFilter(.platform(.jack))
        try writeSnapshot(
            named: "feed-jack.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(model)
        )

        model.setFeedFilter(.all)
        try writeSnapshot(
            named: "settings.png",
            directory: directory,
            root: SettingsView()
                .environment(model)
        )
    }

    private func makePreviewModel() -> AppModel {
        let secrets = InMemorySecretStore()
        let persistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence),
            secrets: secrets
        )
        model.settings = AppSettings(baseURLString: "https://sift.test")
        model.isSignedIn = true
        model.feedState = .loaded
        model.instructions = InstructionsDocument(instructions: "Prefer primary sources and Jack highlights.")
        model.instructionsDraft = model.instructions?.instructions ?? ""
        model.posts = samplePosts()
        return model
    }

    private func samplePosts() -> [Post] {
        let now = Date()
        return [
            Post(
                id: "jack-1",
                platform: .jack,
                url: URL(string: "https://example.com/jack/markets")!,
                authorName: "Jack",
                authorHandle: "jack",
                title: "Jack highlights: overnight markets and policy notes",
                summary: "A concise editorial briefing of the stories worth reading this morning.",
                body: "Jack curated three overnight developments: a central-bank remark that moved yields, a chip-supply update from two primary sources, and a research note on model evaluation. The briefing keeps the original claims intact and skips recycled commentary.",
                publishedAt: now.addingTimeInterval(-1_800),
                curatedAt: now
            ),
            Post(
                id: "hn-1",
                platform: .hackernews,
                url: URL(string: "https://news.ycombinator.com/item?id=1")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "Show HN: A tiny on-device curator",
                summary: "A walkthrough of keeping ranking local.",
                body: "The prototype scores candidate posts on device and only uploads the keep decisions.",
                publishedAt: now.addingTimeInterval(-3_600),
                curatedAt: now
            ),
            Post(
                id: "yt-1",
                platform: .youtube,
                url: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!,
                authorName: "Sift Lab",
                authorHandle: "siftlab",
                title: "How Sift ranks a mixed feed",
                summary: "A short demo of All versus Jack versus source filters.",
                publishedAt: now.addingTimeInterval(-7_200),
                curatedAt: now
            ),
        ]
    }

    private func snapshotDirectory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["SIFT_SNAPSHOT_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("sift-snapshots", isDirectory: true)
    }

    private func writeSnapshot<V: View>(named name: String, directory: URL, root: V) throws {
        let size = CGSize(width: 393, height: 852)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.backgroundColor = .systemBackground
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            XCTFail("Failed to encode \(name)")
            return
        }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)

        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "missing \(name)")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let byteCount = (attributes[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(byteCount, 5_000, "\(name) looks blank (\(byteCount) bytes)")
        window.isHidden = true
    }
}
#endif
