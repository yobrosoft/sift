import SwiftUI
import SiftCore

struct FeedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if model.isConfigured {
                    FeedFilterBar(
                        filters: model.feedFilters,
                        selection: model.feedFilter,
                        onSelect: { model.setFeedFilter($0) }
                    )
                    if let notice = model.xSourceNotice {
                        xSourceNoticeBanner(notice)
                    }
                }
                feedContent(proxy: proxy)
                    .overlay(alignment: .top) {
                        if model.isConfigured {
                            newPostsPill(proxy: proxy)
                        }
                    }
            }
        }
        .navigationTitle("Sift")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .task(id: model.feedFilter) {
            await model.ensureVisiblePostsForActiveFilter()
        }
    }

    @ViewBuilder
    private func feedContent(proxy: ScrollViewProxy) -> some View {
        if !model.isConfigured {
            refreshablePlaceholder {
                ContentUnavailableView {
                    Label("Connect Sift", systemImage: "link")
                } description: {
                    Text("Sign in with Apple to load your curated feed.")
                } actions: {
                    Button("Open Settings") {
                        model.showSettings = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else if model.feedState == .loading && model.posts.isEmpty {
            ProgressView("Loading feed…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .failed(let message) = model.feedState, model.posts.isEmpty {
            refreshablePlaceholder {
                ContentUnavailableView {
                    Label("Could not load feed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await model.loadFeed(reset: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else if model.posts.isEmpty && model.shouldAutoAdvanceFeed {
            ProgressView("Loading feed…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    await model.loadMoreIfFeedHasCursor()
                }
        } else if model.posts.isEmpty {
            refreshablePlaceholder {
                if model.awaitingFirstCuration {
                    ContentUnavailableView {
                        Label("Gathering your first posts", systemImage: "sparkles")
                    } description: {
                        Text("Sift is curating your feed. Pull to refresh in a moment.")
                    } actions: {
                        Button("Reload feed") {
                            Task { await model.loadFeed(reset: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView {
                        Label("No posts yet", systemImage: "tray")
                    } description: {
                        Text("Pull to refresh after the curator approves new posts.")
                    } actions: {
                        Button("Reload feed") {
                            Task { await model.loadFeed(reset: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        } else if model.visiblePosts.isEmpty {
            if model.hasMorePages && !model.feedPagingPaused {
                ProgressView("Loading \(model.feedFilter.title) posts…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { await model.ensureVisiblePostsForActiveFilter() }
            } else {
                refreshablePlaceholder {
                    ContentUnavailableView {
                        Label("No \(model.feedFilter.title) posts", systemImage: model.feedFilter.symbolName)
                    } description: {
                        Text("Nothing from this source is in the current feed.")
                    }
                }
            }
        } else {
            List {
                Color.clear
                    .frame(height: 0)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .id(Self.feedTopAnchorID)
                    .accessibilityHidden(true)
                ForEach(model.visiblePosts) { post in
                    PostRow(
                        post: post,
                        onOpen: { model.openPost(post) },
                        onLightbox: { model.lightboxDidOpen(post) },
                        onVideoStarted: { model.videoPlaybackStarted(post) },
                        onVideoStopped: { model.videoPlaybackStopped(post) },
                        onVideoThreshold: { model.videoPlaybackReachedThreshold(post) },
                        onMoreLikeThis: { model.moreLikeThis(post) },
                        onDismissLead: { model.dismissLead(for: post) }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(post.platform == .jack ? .hidden : .visible)
                    .listRowBackground(Color.clear)
                    .onAppear { model.cardDidAppear(post) }
                    .onDisappear { model.cardDidDisappear(post) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Dismiss", role: .destructive) {
                            model.dismissPost(post)
                        }
                        Button("Boost") {
                            model.boostPost(post)
                        }
                        .tint(.accentColor)
                    }
                    .contextMenu {
                        Button("More like this") {
                            model.boostPost(post)
                        }
                        Button("Dismiss", role: .destructive) {
                            model.dismissPost(post)
                        }
                    }
                    .task {
                        await model.loadMoreIfNeeded(current: post)
                    }
                }
                if model.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .refreshable {
                await model.refreshFeedFromPull()
            }
        }
    }

    private func xSourceNoticeBanner(_ notice: String) -> some View {
        Button {
            model.showSettings = true
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(0.12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(notice)
        .accessibilityHint("Opens Settings")
    }

    @ViewBuilder
    private func newPostsPill(proxy: ScrollViewProxy) -> some View {
        let count = model.pendingPostsForActiveFilter.count
        if count > 0 {
            Button {
                model.applyPendingPosts()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    proxy.scrollTo(Self.feedTopAnchorID, anchor: .top)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up")
                        .font(.caption.weight(.bold))
                    Text(PendingFeedQueue.pillLabel(forCount: count))
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.accentColor)
                        .shadow(color: Color.black.opacity(0.16), radius: 8, y: 3)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .accessibilityLabel(PendingFeedQueue.pillLabel(forCount: count))
            .accessibilityHint("Shows new posts and scrolls to the top of the feed")
            .accessibilityAddTraits(.isButton)
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: count)
        }
    }

    private func refreshablePlaceholder<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, minHeight: 420)
        }
        .refreshable {
            await model.refreshFeedFromPull()
        }
    }

    private static let feedTopAnchorID = "feed-top-anchor"
}
