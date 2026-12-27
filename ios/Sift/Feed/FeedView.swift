import SwiftUI
import SiftCore

struct FeedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.isConfigured {
                FeedFilterBar(
                    filters: model.feedFilters,
                    selection: model.feedFilter,
                    onSelect: { model.setFeedFilter($0) }
                )
            }
            feedContent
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
        .task(id: filterFillID) {
            await model.ensureVisiblePostsForActiveFilter()
        }
    }

    @ViewBuilder
    private var feedContent: some View {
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
                ForEach(model.visiblePosts) { post in
                    Button {
                        model.openPost(post)
                    } label: {
                        PostRow(post: post)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(post.platform == .jack ? .hidden : .visible)
                    .listRowBackground(Color.clear)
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

    private var filterFillID: String {
        "\(model.feedFilter)-\(model.posts.count)-\(model.visiblePosts.count)-\(model.nextCursor ?? "")-\(model.feedState == .loading)"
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
}
