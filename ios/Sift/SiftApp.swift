import SwiftUI

@main
struct SiftApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let created = AppModel()
        _model = State(initialValue: created)
        BackgroundAppRefresh.attach(created)
        BackgroundAppRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setScenePhaseActive(phase == .active)
            if phase == .background {
                model.flushPendingPersistence()
            }
            if phase != .active {
                BackgroundAppRefresh.scheduleNext()
            }
        }
    }
}
