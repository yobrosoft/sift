import SwiftUI
import SiftCore

struct FeedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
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
            } else {
                List {
                    ForEach(model.posts) { post in
                        Button {
                            model.openPost(post)
                        } label: {
                            PostRow(post: post)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.visible)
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
            }
        }
        .refreshable {
            await model.refreshFeedFromPull()
        }
    }

    private func refreshablePlaceholder<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, minHeight: 420)
        }
    }
}
