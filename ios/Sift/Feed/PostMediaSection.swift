import AVKit
import SiftCore
import SwiftUI

struct PostMediaSection: View {
    let media: PostMedia
    var cornerRadius: CGFloat = 14
    var onOpenLightbox: (Int) -> Void
    var onVideoStarted: () -> Void = {}
    var onVideoStopped: () -> Void = {}
    var onVideoThreshold: () -> Void = {}

    @State private var isPlayingYouTube = false
    @State private var player: AVPlayer?
    @State private var isPlayingDirectVideo = false
    @State private var watchTask: Task<Void, Never>?

    var body: some View {
        if media.hasMedia {
            VStack(alignment: .leading, spacing: 8) {
                if media.youtubeVideoID != nil, let embedURL = media.youtubeEmbedURL {
                    youtubeCard(embedURL: embedURL)
                } else if let videoURL = media.directVideoURL {
                    directVideoCard(url: videoURL)
                }

                if media.imageURLs.count == 1, let url = media.imageURLs.first {
                    imageButton(url: url, index: 0, aspectRatio: 16 / 9)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        }
                } else if media.imageURLs.count > 1 {
                    imageGallery
                }
            }
            .onDisappear(perform: stopPlayback)
        }
    }

    @ViewBuilder
    private func youtubeCard(embedURL: URL) -> some View {
        ZStack {
            if isPlayingYouTube {
                YouTubeEmbedView(embedURL: embedURL)
            } else {
                videoPoster(showYouTubeBadge: true)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func directVideoCard(url: URL) -> some View {
        ZStack {
            if isPlayingDirectVideo, let player {
                VideoPlayer(player: player)
            } else {
                videoPoster(showYouTubeBadge: false)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .onAppear {
            if isPlayingDirectVideo, player == nil {
                startDirectVideo(url: url)
            }
        }
    }

    private func videoPoster(showYouTubeBadge: Bool) -> some View {
        Button(action: startPlayback) {
            ZStack {
                FeedMediaImage(
                    url: media.posterURL,
                    contentMode: .fill,
                    placeholder: Color.black.opacity(0.82)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                Color.black.opacity(0.18)

                Image(systemName: "play.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(16)
                    .background(.black.opacity(0.58), in: Circle())

                if showYouTubeBadge {
                    VStack {
                        Spacer()
                        HStack {
                            Text("YouTube")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule())
                            Spacer()
                        }
                        .padding(10)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showYouTubeBadge ? "Play YouTube video" : "Play video")
    }

    private var imageGallery: some View {
        let urls = Array(media.imageURLs.prefix(4))
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                imageButton(url: urls[0], index: 0, aspectRatio: 1)
                imageButton(url: urls[1], index: 1, aspectRatio: 1)
            }
            if urls.count == 3 {
                imageButton(url: urls[2], index: 2, aspectRatio: 16 / 9)
            } else if urls.count >= 4 {
                HStack(spacing: 4) {
                    imageButton(url: urls[2], index: 2, aspectRatio: 1)
                    ZStack(alignment: .bottomTrailing) {
                        imageButton(url: urls[3], index: 3, aspectRatio: 1)
                        if media.imageURLs.count > 4 {
                            Text("+\(media.imageURLs.count - 4)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule())
                                .padding(8)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            Text("\(media.imageURLs.count)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.black.opacity(0.5), in: Capsule())
                .padding(8)
                .allowsHitTesting(false)
                .accessibilityLabel("\(media.imageURLs.count) images")
        }
    }

    private func imageButton(url: URL, index: Int, aspectRatio: CGFloat) -> some View {
        Button {
            onOpenLightbox(index)
        } label: {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay {
                    FeedMediaImage(url: url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .clipped()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View image \(index + 1)")
    }

    private func startPlayback() {
        if media.youtubeVideoID != nil {
            isPlayingYouTube = true
            beginWatchTracking()
            return
        }
        if let url = media.directVideoURL {
            startDirectVideo(url: url)
        }
    }

    private func startDirectVideo(url: URL) {
        let avPlayer = AVPlayer(url: url)
        player = avPlayer
        isPlayingDirectVideo = true
        avPlayer.play()
        beginWatchTracking()
    }

    private func beginWatchTracking() {
        onVideoStarted()
        watchTask?.cancel()
        watchTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(EngagementLimits.videoWatchSeconds + 0.05))
            guard !Task.isCancelled else { return }
            if isPlayingYouTube || isPlayingDirectVideo {
                onVideoThreshold()
            }
        }
    }

    private func stopPlayback() {
        let wasPlaying = isPlayingYouTube || isPlayingDirectVideo
        watchTask?.cancel()
        watchTask = nil
        isPlayingYouTube = false
        isPlayingDirectVideo = false
        player?.pause()
        player = nil
        if wasPlaying {
            onVideoStopped()
        }
    }
}
