import SwiftUI

@main
struct SiftApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundAppRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onAppear {
                    BackgroundAppRefresh.model = model
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setScenePhaseActive(phase == .active)
            if phase != .active {
                BackgroundAppRefresh.scheduleNext()
            }
        }
    }
}
