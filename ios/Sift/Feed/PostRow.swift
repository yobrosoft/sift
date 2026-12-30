import SwiftUI
import SiftCore

struct PostRow: View {
    let post: Post
    var onOpen: () -> Void = {}
    var onLightbox: () -> Void = {}
    var onVideoStarted: () -> Void = {}
    var onVideoStopped: () -> Void = {}
    var onVideoThreshold: () -> Void = {}
    var onMoreLikeThis: () -> Void = {}
    var onDismissLead: () -> Void = {}

    @State private var lightboxIndex: Int?

    var body: some View {
        Group {
            if post.platform == .jack {
                JackNewsCard(
                    post: post,
                    onOpen: onOpen,
                    onOpenLightbox: openLightbox,
                    onVideoStarted: onVideoStarted,
                    onVideoStopped: onVideoStopped,
                    onVideoThreshold: onVideoThreshold
                )
            } else {
                standardCard
            }
        }
        .fullScreenCover(isPresented: lightboxPresented) {
            ImageLightbox(
                urls: classifiedMedia.imageURLs,
                startIndex: lightboxIndex ?? 0,
                onDismiss: { lightboxIndex = nil }
            )
        }
    }

    private func openLightbox(_ index: Int) {
        onLightbox()
        lightboxIndex = index
    }

    private var classifiedMedia: PostMedia {
        MediaClassifier.classify(post)
    }

    private var lightboxPresented: Binding<Bool> {
        Binding(
            get: { lightboxIndex != nil },
            set: { if !$0 { lightboxIndex = nil } }
        )
    }

    private var standardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                header
                if let replyTo = post.replyTo {
                    replyParentBlock(replyTo)
                }
                content
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the original post")

            if classifiedMedia.hasMedia {
                PostMediaSection(
                    media: classifiedMedia,
                    cornerRadius: 14,
                    onOpenLightbox: openLightbox,
                    onVideoStarted: onVideoStarted,
                    onVideoStopped: onVideoStopped,
                    onVideoThreshold: onVideoThreshold
                )
            }

            footer
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

            if post.isLeadDiscovered {
                provenanceControls
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var provenanceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(post.provenanceLabel ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.12), in: Capsule())
                .accessibilityLabel(post.provenanceLabel ?? "Discovered source")

            HStack(spacing: 12) {
                Button("More like this", action: onMoreLikeThis)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Boosts this discovered source")
                Button("Dismiss Lead", role: .destructive, action: onDismissLead)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Mutes this discovered source and removes the card")
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            AuthorAvatar(url: post.authorAvatarURL, initials: post.authorInitials)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !post.authorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !post.formattedAuthorHandle.isEmpty {
                        Text(post.formattedAuthorHandle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(post.publishedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)
            PlatformBadge(platform: post.platform)
        }
    }

    private func replyParentBlock(_ replyTo: ReplyContext) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color.secondary.opacity(0.55))
                .frame(width: 3)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(replyTo.replyLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let name = replyTo.distinctAuthorName {
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Text(replyTo.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(replyAccessibilityLabel(replyTo))
    }

    private func replyAccessibilityLabel(_ replyTo: ReplyContext) -> String {
        var parts = [replyTo.replyLabel]
        if let name = replyTo.distinctAuthorName {
            parts.append(name)
        }
        parts.append(replyTo.text)
        return parts.joined(separator: ". ")
    }

    @ViewBuilder
    private var content: some View {
        if let headline = post.headlineText {
            Text(headline)
                .font(.headline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
        }

        if !post.displayedCardBodyText.isEmpty {
            Text(post.displayedCardBodyText)
                .font(.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(post.headlineText == nil ? 8 : 6)
        }

        if let caption = post.distinctSummaryCaption {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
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

    private var displayName: String {
        let name = post.authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        let handle = post.formattedAuthorHandle
        return handle.isEmpty ? post.platform.badgeLabel : handle
    }
}

private struct AuthorAvatar: View {
    let url: URL?
    let initials: String

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        monogram
                    }
                }
            } else {
                monogram
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var monogram: some View {
        Text(initials)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.14))
    }
}

struct PlatformBadge: View {
    let platform: Platform

    var body: some View {
        HStack(spacing: 4) {
            if platform == .jack {
                Image(systemName: platform.symbolName)
                    .font(.caption2.weight(.semibold))
            }
            Text(platform.badgeLabel)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.16), in: Capsule())
        .foregroundStyle(color)
    }

    private var color: Color {
        switch platform {
        case .x: return .primary
        case .youtube: return .red
        case .rss: return .orange
        case .instagram: return .pink
        case .tiktok: return .cyan
        case .web: return .blue
        case .hackernews: return Color(red: 1.0, green: 0.40, blue: 0.0)
        case .jack: return .indigo
        }
    }
}
