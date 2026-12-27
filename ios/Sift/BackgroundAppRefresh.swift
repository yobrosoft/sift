import Foundation
#if os(iOS) && canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// iOS background-app-refresh registration and scheduling.
/// Guarded so SwiftPM Linux/macOS builds never import BackgroundTasks.
enum BackgroundAppRefresh {
    static let identifier = "com.yobrosoft.sift.refresh"
    static let earliestBeginInterval: TimeInterval = 15 * 60

    @MainActor
    static var model: AppModel?

    @MainActor
    static func attach(_ model: AppModel) {
        self.model = model
    }

    static func register() {
        #if os(iOS) && canImport(BackgroundTasks)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
        #endif
    }

    static func scheduleNext() {
        #if os(iOS) && canImport(BackgroundTasks)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliestBeginInterval)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    #if os(iOS) && canImport(BackgroundTasks)
    private static func handle(_ task: BGAppRefreshTask) {
        let box = BackgroundRefreshTaskBox(task)
        let work = Task { @MainActor in
            defer { scheduleNext() }
            guard let model else {
                box.complete(success: false)
                return
            }
            await model.prepareForBackgroundRefresh()
            await model.checkForNewPostsInBackground()
            box.complete(success: !Task.isCancelled)
        }
        task.expirationHandler = {
            work.cancel()
            box.complete(success: false)
        }
    }
    #endif
}

#if os(iOS) && canImport(BackgroundTasks)
private final class BackgroundRefreshTaskBox: @unchecked Sendable {
    let task: BGAppRefreshTask
    private let lock = NSLock()
    private var completed = false

    init(_ task: BGAppRefreshTask) {
        self.task = task
    }

    func complete(success: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return }
        completed = true
        task.setTaskCompleted(success: success)
    }
}
#endif
