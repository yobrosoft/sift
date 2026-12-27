import SwiftUI
import SiftCore

struct PostRow: View {
    let post: Post

    var body: some View {
        if post.platform == .jack {
            JackNewsCard(post: post)
        } else {
            standardCard
        }
    }

    private var standardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            content
            mediaPreview
            footer
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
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

    @ViewBuilder
    private var content: some View {
        if let headline = post.headlineText {
            Text(headline)
                .font(.headline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
        }

        if !post.primaryBodyText.isEmpty {
            Text(post.primaryBodyText)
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
    private var mediaPreview: some View {
        let urls = post.previewMediaURLs
        if urls.count == 1, let url = urls.first {
            mediaTile(url, aspectRatio: 16 / 9)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { playBadge }
        } else if urls.count > 1 {
            mediaGrid(urls)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { playBadge }
        }
    }

    @ViewBuilder
    private func mediaGrid(_ urls: [URL]) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                mediaTile(urls[0], aspectRatio: 1)
                mediaTile(urls[1], aspectRatio: 1)
            }
            if urls.count == 3 {
                mediaTile(urls[2], aspectRatio: 16 / 9)
            } else if urls.count >= 4 {
                HStack(spacing: 4) {
                    mediaTile(urls[2], aspectRatio: 1)
                    mediaTile(urls[3], aspectRatio: 1)
                }
            }
        }
    }

    private func mediaTile(_ url: URL, aspectRatio: CGFloat) -> some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        Color.secondary.opacity(0.12)
                    }
                }
            }
            .clipped()
    }

    @ViewBuilder
    private var playBadge: some View {
        if post.platform == .youtube {
            Image(systemName: "play.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.55), in: Circle())
                .accessibilityHidden(true)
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
        case .jack: return Color(red: 0.33, green: 0.29, blue: 0.72)
        }
    }
}
