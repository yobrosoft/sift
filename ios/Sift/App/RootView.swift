import SwiftUI
import SiftCore

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.isRestoringSession {
                ProgressView("Restoring session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.isSignedIn {
                SignInView()
            } else if model.isCheckingOnboarding && model.instructions == nil && model.posts.isEmpty {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.needsOnboarding {
                OnboardingView()
            } else {
                authenticatedFeed
            }
        }
        .task {
            BackgroundAppRefresh.attach(model)
            await model.bootstrap()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setScenePhaseActive(phase == .active)
        }
    }

    private var authenticatedFeed: some View {
        @Bindable var model = model
        return NavigationStack {
            FeedView()
                .safeAreaInset(edge: .bottom) {
                    if let label = model.bottomBarText {
                        Text(label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(.bar)
                    }
                }
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
        }
        .sheet(item: Binding(
            get: { model.safariURL.flatMap(WebURL.safariURL(from:)).map(SafariPage.init) },
            set: { model.safariURL = $0?.url }
        )) { page in
            SafariView(url: page.url)
                .ignoresSafeArea()
        }
    }
}

private struct SafariPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
