import SwiftUI
import SiftCore

struct JackNewsCard: View {
    let post: Post
    var onOpen: () -> Void = {}
    var onOpenLightbox: (Int) -> Void = { _ in }
    var onVideoStarted: () -> Void = {}
    var onVideoStopped: () -> Void = {}
    var onVideoThreshold: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let headline = post.headlineText {
                    Text(headline)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !previewText.isEmpty {
                    Text(previewText)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(3)
                        .lineLimit(12)
                }
                if let caption = post.distinctSummaryCaption, caption != previewText {
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the original post")

            if classifiedMedia.hasMedia {
                PostMediaSection(
                    media: classifiedMedia,
                    cornerRadius: 12,
                    onOpenLightbox: onOpenLightbox,
                    onVideoStarted: onVideoStarted,
                    onVideoStopped: onVideoStopped,
                    onVideoThreshold: onVideoThreshold
                )
            }

            footer
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.indigo.opacity(0.10))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(jackAccent.opacity(0.18), lineWidth: 1)
        }
        .contentShape(Rectangle())
    }

    private var classifiedMedia: PostMedia {
        MediaClassifier.classify(post)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: Platform.jack.symbolName)
                .font(.body.weight(.semibold))
                .foregroundStyle(jackAccent)
                .frame(width: 36, height: 36)
                .background(jackAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Jack")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(post.publishedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private var footer: some View {
        let tags = post.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if post.sourceDomain != nil || !tags.isEmpty {
            HStack(spacing: 8) {
                if let domain = post.sourceDomain {
                    Text(domain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !tags.isEmpty {
                    Text(tags.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var previewText: String {
        let body = post.primaryBodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            return body
        }
        return post.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var jackAccent: Color {
        .indigo
    }
}
