import SwiftUI
import UIKit

private struct FeedSnapshotImagesKey: EnvironmentKey {
    static let defaultValue: [String: Data] = [:]
}

extension EnvironmentValues {
    var feedSnapshotImages: [String: Data] {
        get { self[FeedSnapshotImagesKey.self] }
        set { self[FeedSnapshotImagesKey.self] = newValue }
    }
}

struct FeedMediaImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var placeholder: Color = Color.secondary.opacity(0.12)

    @Environment(\.feedSnapshotImages) private var snapshotImages

    var body: some View {
        Group {
            if let url, let data = snapshotImages[url.absoluteString], let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
    }
}
