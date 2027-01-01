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

        let images = snapshotImages()
        let model = makePreviewModel()
        try writeSnapshot(
            named: "feed-all.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(model)
            .environment(\.feedSnapshotImages, images)
        )
        try writeSnapshot(
            named: "feed-all-dark.png",
            directory: directory,
            colorScheme: .dark,
            root: NavigationStack {
                FeedView()
            }
            .environment(model)
            .environment(\.feedSnapshotImages, images)
        )

        let signInModel = makePreviewModel()
        signInModel.isSignedIn = false
        try writeSnapshot(
            named: "sign-in-light.png",
            directory: directory,
            root: SignInView()
                .environment(signInModel)
        )
        try writeSnapshot(
            named: "sign-in-dark.png",
            directory: directory,
            colorScheme: .dark,
            root: SignInView()
                .environment(signInModel)
        )

        model.setFeedFilter(.platform(.jack))
        try writeSnapshot(
            named: "feed-jack.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(model)
            .environment(\.feedSnapshotImages, images)
        )

        let mediaModel = makePreviewModel(posts: mediaShowcasePosts())
        try writeSnapshot(
            named: "feed-media.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(mediaModel)
            .environment(\.feedSnapshotImages, images)
        )

        let dedupModel = makePreviewModel(posts: dedupShowcasePosts())
        try writeSnapshot(
            named: "feed-dedup.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(dedupModel)
            .environment(\.feedSnapshotImages, images)
        )
        try writeSnapshot(
            named: "feed-dedup-dark.png",
            directory: directory,
            colorScheme: .dark,
            root: NavigationStack {
                FeedView()
            }
            .environment(dedupModel)
            .environment(\.feedSnapshotImages, images)
        )

        model.setFeedFilter(.all)
        try writeSnapshot(
            named: "settings.png",
            directory: directory,
            root: SettingsView()
                .environment(model)
        )

        let sourcesSecrets = InMemorySecretStore()
        try sourcesSecrets.setXBearerToken("snapshot-token-must-not-appear", forUserID: "joel")
        let sourcesModel = makePreviewModel(secrets: sourcesSecrets)
        sourcesModel.feedSourcesUserID = "joel"
        sourcesModel.feedSources = [
            FeedSource(kind: .x, identifier: "@openai", isEnabled: true),
            FeedSource(kind: .hackernews, identifier: "Top", isEnabled: true),
        ]
        sourcesModel.reloadXCredentialState()
        sourcesModel.xRefreshCadence = .fourHours
        sourcesModel.xSourceNotice = XSourceNotice.unauthorized
        try writeSnapshot(
            named: "settings-sources.png",
            directory: directory,
            root: NavigationStack {
                SourcesView()
            }
            .environment(sourcesModel)
        )

        let generatedSecrets = InMemorySecretStore()
        try generatedSecrets.setXBearerToken("snapshot-token-must-not-appear", forUserID: "joel")
        let generatedModel = makePreviewModel(secrets: generatedSecrets)
        generatedModel.feedSourcesUserID = "joel"
        generatedModel.feedSources = [
            FeedSource(kind: .x, identifier: "@openai", isEnabled: true, origin: .manual),
            FeedSource(kind: .hackernews, identifier: "Top", isEnabled: true, origin: .manual),
            FeedSource(kind: .x, identifier: "@karpathy", isEnabled: true, origin: .generated),
            FeedSource(kind: .youtube, identifier: "@mkbhd", isEnabled: true, origin: .generated),
        ]
        generatedModel.reloadXCredentialState()
        generatedModel.xRefreshCadence = .fourHours
        let generatedSize = CGSize(width: 393, height: 1_280)
        try writeSnapshot(
            named: "settings-sources-generated.png",
            directory: directory,
            size: generatedSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(generatedModel)
        )
        try writeSnapshot(
            named: "settings-sources-generated-dark.png",
            directory: directory,
            colorScheme: .dark,
            size: generatedSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(generatedModel)
        )

        let archivedModel = makePreviewModel()
        archivedModel.feedSourcesUserID = "joel"
        archivedModel.feedSources = [
            FeedSource(kind: .x, identifier: "@openai", isEnabled: true, origin: .manual),
            FeedSource(kind: .hackernews, identifier: "Top", isEnabled: true, origin: .manual),
            FeedSource(kind: .x, identifier: "@stale", isEnabled: false, origin: .generated, isArchived: true),
        ]
        let archivedSize = CGSize(width: 393, height: 1_280)
        try writeSnapshot(
            named: "settings-sources-archived.png",
            directory: directory,
            size: archivedSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(archivedModel)
        )
        try writeSnapshot(
            named: "settings-sources-archived-dark.png",
            directory: directory,
            colorScheme: .dark,
            size: archivedSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(archivedModel)
        )

        let xControlsSecrets = InMemorySecretStore()
        try xControlsSecrets.setXBearerToken("snapshot-token-must-not-appear", forUserID: "joel")
        let xControlsPersistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let xControlsStore = SettingsStore(
            secrets: xControlsSecrets,
            persistence: xControlsPersistence,
            storageDirectory: makeTestSnapshotDirectory(),
            debounceInterval: 0
        )
        xControlsStore.saveXSpendSettings(
            XSpendSettings(
                paused: true,
                dailyPostReadCap: 100,
                postsPerBatch: 25,
                batchesPerRefresh: 2,
                maxGeneratedXSources: 3,
                includeReplyParents: true,
                includeMedia: false
            ),
            forUserID: "joel"
        )
        let xControlsState = InMemoryXFetchStateStore()
        xControlsState.save(
            XFetchPersistedState(
                dailyPostReadCount: 12,
                dailyPostReadDay: XDailyPostReads.utcDayKey(for: Date())
            ),
            userID: "joel"
        )
        let xControlsModel = AppModel(
            settingsStore: xControlsStore,
            secrets: xControlsSecrets,
            xFetchStateStore: xControlsState
        )
        xControlsModel.settings = AppSettings(baseURLString: "https://sift.test")
        xControlsModel.isSignedIn = true
        xControlsModel.feedSourcesUserID = "joel"
        xControlsModel.feedSources = [
            FeedSource(kind: .x, identifier: "@openai", isEnabled: true),
            FeedSource(kind: .hackernews, identifier: "Top", isEnabled: true),
        ]
        xControlsModel.reloadXCredentialState()
        xControlsModel.xRefreshCadence = .eightHours
        let xControlsSize = CGSize(width: 393, height: 1_720)
        try writeSnapshot(
            named: "settings-sources-x-controls.png",
            directory: directory,
            size: xControlsSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(xControlsModel)
        )
        try writeSnapshot(
            named: "settings-sources-x-controls-dark.png",
            directory: directory,
            colorScheme: .dark,
            size: xControlsSize,
            root: NavigationStack {
                SourcesView()
            }
            .environment(xControlsModel)
        )

        let noticeModel = makePreviewModel()
        noticeModel.xSourceNotice = XSourceNotice.unauthorized
        noticeModel.bannerError = XSourceNotice.unauthorized
        noticeModel.refreshStatus = XSourceNotice.unauthorized
        try writeSnapshot(
            named: "feed-x-notice.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
                    .safeAreaInset(edge: .bottom) {
                        if let label = noticeModel.bottomBarText {
                            Text(label)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(.bar)
                        }
                    }
            }
            .environment(noticeModel)
            .environment(\.feedSnapshotImages, images)
        )

        let pendingModel = makePreviewModel()
        pendingModel.pendingPosts = pendingShowcasePosts()
        pendingModel.setFeedFilter(.all)
        try writeSnapshot(
            named: "feed-new-posts-pill.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(pendingModel)
            .environment(\.feedSnapshotImages, images)
        )

        let provenanceModel = makePreviewModel(posts: provenanceShowcasePosts())
        try writeSnapshot(
            named: "feed-provenance.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(provenanceModel)
            .environment(\.feedSnapshotImages, images)
        )

        let replyModel = makePreviewModel(posts: replyShowcasePosts())
        try writeSnapshot(
            named: "feed-reply.png",
            directory: directory,
            root: NavigationStack {
                FeedView()
            }
            .environment(replyModel)
            .environment(\.feedSnapshotImages, images)
        )
        try writeSnapshot(
            named: "feed-reply-dark.png",
            directory: directory,
            colorScheme: .dark,
            root: NavigationStack {
                FeedView()
            }
            .environment(replyModel)
            .environment(\.feedSnapshotImages, images)
        )
    }

    private func makePreviewModel(posts: [Post]? = nil, secrets: InMemorySecretStore = InMemorySecretStore()) -> AppModel {
        let persistence = InMemorySettingsPersistence(baseURLString: "https://sift.test")
        let model = AppModel(
            settingsStore: SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0),
            secrets: secrets
        )
        model.settings = AppSettings(baseURLString: "https://sift.test")
        model.isSignedIn = true
        model.feedState = .loaded
        model.instructions = InstructionsDocument(instructions: "Prefer primary sources and Jack highlights.")
        model.instructionsDraft = model.instructions?.instructions ?? ""
        model.posts = posts ?? samplePosts()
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
                mediaURLs: [
                    URL(string: "https://sift.test/media/jack-1.jpg")!,
                    URL(string: "https://sift.test/media/jack-2.jpg")!,
                    URL(string: "https://sift.test/media/jack-3.jpg")!,
                ],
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
                thumbnailURL: URL(string: "https://sift.test/media/hn-1.jpg")!,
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
                thumbnailURL: URL(string: "https://sift.test/media/youtube.jpg")!,
                publishedAt: now.addingTimeInterval(-7_200),
                curatedAt: now
            ),
            Post(
                id: "x-dup-1",
                platform: .x,
                url: URL(string: "https://x.com/ada/status/1")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "On-device ranking keeps the feed local.",
                summary: "On-device ranking keeps the feed local.",
                body: "On-device ranking keeps the feed local.",
                publishedAt: now.addingTimeInterval(-8_400),
                curatedAt: now
            ),
        ]
    }

    private func dedupShowcasePosts() -> [Post] {
        let now = Date()
        let tweet = "On-device ranking keeps the feed local and skips recycled commentary."
        let longBody = String(
            repeating: "Long-form note tweets keep going past the classic preview so the card can show the rest of the post. ",
            count: 5
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let longTitle = String(longBody.prefix(280))
        return [
            Post(
                id: "x-dup",
                platform: .x,
                url: URL(string: "https://x.com/ada/status/10")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: tweet,
                summary: tweet,
                body: tweet,
                publishedAt: now.addingTimeInterval(-600),
                curatedAt: now
            ),
            Post(
                id: "web-article",
                platform: .web,
                url: URL(string: "https://example.com/p/ranking")!,
                authorName: "Sift Lab",
                authorHandle: "siftlab",
                title: "Sift keeps ranking on device",
                summary: "A walkthrough of keeping ranking local.",
                body: "The prototype scores candidate posts on device and only uploads the keep decisions.",
                publishedAt: now.addingTimeInterval(-1_200),
                curatedAt: now
            ),
            Post(
                id: "hn-link",
                platform: .hackernews,
                url: URL(string: "https://news.ycombinator.com/item?id=10")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "Show HN: A tiny on-device curator",
                summary: "Show HN: A tiny on-device curator",
                publishedAt: now.addingTimeInterval(-1_800),
                curatedAt: now
            ),
            Post(
                id: "jack-dup",
                platform: .jack,
                url: URL(string: "https://example.com/jack/dedup")!,
                authorName: "Jack",
                authorHandle: "jack",
                title: "Jack picked three overnight stories worth reading this morning.",
                summary: "Jack picked three overnight stories worth reading this morning.",
                body: "Jack picked three overnight stories worth reading this morning.",
                publishedAt: now.addingTimeInterval(-2_400),
                curatedAt: now
            ),
            Post(
                id: "x-long",
                platform: .x,
                url: URL(string: "https://x.com/ada/status/11")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: longTitle,
                summary: longTitle,
                body: longBody,
                publishedAt: now.addingTimeInterval(-3_000),
                curatedAt: now
            ),
        ]
    }

    private func pendingShowcasePosts() -> [Post] {
        let now = Date()
        return (1...4).map { index in
            Post(
                id: "pending-\(index)",
                platform: .web,
                url: URL(string: "https://example.com/pending/\(index)")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "Pending story \(index)",
                summary: "A newly curated post waiting in the pending queue.",
                publishedAt: now.addingTimeInterval(TimeInterval(-60 * index)),
                curatedAt: now.addingTimeInterval(TimeInterval(index))
            )
        }
    }

    private func replyShowcasePosts() -> [Post] {
        let now = Date()
        return [
            Post(
                id: "x-reply-1",
                platform: .x,
                url: URL(string: "https://x.com/ada/status/42")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "The ranking notes match what we measured on device.",
                summary: "The ranking notes match what we measured on device.",
                body: "The ranking notes match what we measured on device.",
                publishedAt: now.addingTimeInterval(-900),
                curatedAt: now,
                replyTo: ReplyContext(
                    authorName: "Grace Hopper",
                    authorHandle: "ghopper",
                    text: "Keep ranking on device so the original claims stay intact and recycled commentary never becomes the source of truth.",
                    url: "https://x.com/i/status/41"
                )
            ),
            Post(
                id: "x-plain-1",
                platform: .x,
                url: URL(string: "https://x.com/siftlab/status/50")!,
                authorName: "Sift Lab",
                authorHandle: "siftlab",
                title: "A regular X post without a parent thread.",
                summary: "A regular X post without a parent thread.",
                body: "A regular X post without a parent thread.",
                publishedAt: now.addingTimeInterval(-1_800),
                curatedAt: now.addingTimeInterval(-60)
            ),
        ]
    }

    private func provenanceShowcasePosts() -> [Post] {
        let now = Date()
        return [
            Post(
                id: "lead-github-1",
                platform: .web,
                url: URL(string: "https://github.com/yobrosoft/sift")!,
                authorName: "Yobrosoft",
                authorHandle: "yobrosoft",
                title: "Sift keeps ranking on device",
                summary: "A discovered repository card with a muted provenance pill.",
                body: "This card was found from a GitHub link you opened. More like this boosts the lead; Dismiss Lead mutes it.",
                publishedAt: now.addingTimeInterval(-900),
                curatedAt: now,
                leadID: "github:yobrosoft/sift",
                provenanceLabel: "From a GitHub link you opened"
            ),
            Post(
                id: "hn-plain",
                platform: .hackernews,
                url: URL(string: "https://news.ycombinator.com/item?id=2")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "A regular curated post",
                summary: "This card has no provenance pill.",
                publishedAt: now.addingTimeInterval(-1_800),
                curatedAt: now
            ),
        ]
    }

    private func mediaShowcasePosts() -> [Post] {
        let now = Date()
        return [
            Post(
                id: "yt-media",
                platform: .youtube,
                url: URL(string: "https://youtu.be/dQw4w9WgXcQ")!,
                authorName: "Sift Lab",
                authorHandle: "siftlab",
                title: "How Sift ranks a mixed feed",
                summary: "Inline playback starts from the 16:9 poster.",
                thumbnailURL: URL(string: "https://sift.test/media/youtube.jpg")!,
                publishedAt: now.addingTimeInterval(-600),
                curatedAt: now
            ),
            Post(
                id: "web-1",
                platform: .web,
                url: URL(string: "https://example.com/p/photo")!,
                authorName: "Ada Lovelace",
                authorHandle: "ada",
                title: "A single field photo from the source",
                summary: "One bounded 16:9 image with a light border.",
                mediaURLs: [
                    URL(string: "https://sift.test/media/single.jpg")!,
                ],
                publishedAt: now.addingTimeInterval(-1_200),
                curatedAt: now
            ),
            Post(
                id: "ig-1",
                platform: .instagram,
                url: URL(string: "https://instagram.com/p/sift-lab")!,
                authorName: "Sift Lab",
                authorHandle: "siftlab",
                title: "Studio stills from the ranking prototype",
                summary: "Three frames from the on-device curator walkthrough.",
                mediaURLs: [
                    URL(string: "https://sift.test/media/gallery-1.jpg")!,
                    URL(string: "https://sift.test/media/gallery-2.jpg")!,
                    URL(string: "https://sift.test/media/gallery-3.jpg")!,
                ],
                publishedAt: now.addingTimeInterval(-1_800),
                curatedAt: now
            ),
        ]
    }

    private func snapshotImages() -> [String: Data] {
        [
            "https://sift.test/media/jack-1.jpg": fixtureImage(title: "Yields", colors: [
                UIColor(red: 0.18, green: 0.28, blue: 0.52, alpha: 1),
                UIColor(red: 0.42, green: 0.55, blue: 0.78, alpha: 1),
            ]),
            "https://sift.test/media/jack-2.jpg": fixtureImage(title: "Chips", colors: [
                UIColor(red: 0.16, green: 0.38, blue: 0.34, alpha: 1),
                UIColor(red: 0.38, green: 0.62, blue: 0.52, alpha: 1),
            ]),
            "https://sift.test/media/jack-3.jpg": fixtureImage(title: "Eval", colors: [
                UIColor(red: 0.42, green: 0.24, blue: 0.46, alpha: 1),
                UIColor(red: 0.68, green: 0.46, blue: 0.70, alpha: 1),
            ]),
            "https://sift.test/media/hn-1.jpg": fixtureImage(title: "On-device", colors: [
                UIColor(red: 0.72, green: 0.38, blue: 0.12, alpha: 1),
                UIColor(red: 0.92, green: 0.62, blue: 0.28, alpha: 1),
            ]),
            "https://sift.test/media/youtube.jpg": fixtureImage(title: "Sift demo", colors: [
                UIColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1),
                UIColor(red: 0.55, green: 0.12, blue: 0.14, alpha: 1),
            ]),
            "https://sift.test/media/gallery-1.jpg": fixtureImage(title: "Frame 1", colors: [
                UIColor(red: 0.55, green: 0.22, blue: 0.38, alpha: 1),
                UIColor(red: 0.82, green: 0.48, blue: 0.58, alpha: 1),
            ]),
            "https://sift.test/media/gallery-2.jpg": fixtureImage(title: "Frame 2", colors: [
                UIColor(red: 0.20, green: 0.32, blue: 0.58, alpha: 1),
                UIColor(red: 0.46, green: 0.58, blue: 0.82, alpha: 1),
            ]),
            "https://sift.test/media/gallery-3.jpg": fixtureImage(title: "Frame 3", colors: [
                UIColor(red: 0.22, green: 0.42, blue: 0.28, alpha: 1),
                UIColor(red: 0.48, green: 0.68, blue: 0.46, alpha: 1),
            ]),
            "https://sift.test/media/single.jpg": fixtureImage(title: "Field", colors: [
                UIColor(red: 0.24, green: 0.36, blue: 0.48, alpha: 1),
                UIColor(red: 0.58, green: 0.70, blue: 0.78, alpha: 1),
            ]),
        ]
    }

    private func fixtureImage(title: String, colors: [UIColor]) -> Data {
        let size = CGSize(width: 640, height: 360)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cgColors = colors.map(\.cgColor) as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: cgColors,
                locations: [0, 1]
            ) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            } else {
                colors.first?.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 42, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ]
            let text = title as NSString
            let textSize = text.size(withAttributes: attributes)
            let rect = CGRect(
                x: 24,
                y: (size.height - textSize.height) / 2,
                width: size.width - 48,
                height: textSize.height
            )
            text.draw(in: rect, withAttributes: attributes)
        }
        return image.pngData() ?? Data()
    }

    private func snapshotDirectory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["SIFT_SNAPSHOT_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("sift-snapshots", isDirectory: true)
    }

    private func writeSnapshot<V: View>(
        named name: String,
        directory: URL,
        colorScheme: ColorScheme = .light,
        size: CGSize = CGSize(width: 393, height: 852),
        root: V
    ) throws {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        let interfaceStyle: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        window.overrideUserInterfaceStyle = interfaceStyle
        let host = UIHostingController(
            rootView: root.environment(\.colorScheme, colorScheme)
        )
        host.overrideUserInterfaceStyle = interfaceStyle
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
