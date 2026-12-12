#if os(iOS)
import ListeningCoordinator
import UIKit

/// `UIApplication.beginBackgroundTask` as `BackgroundTaskRunning` (PLAN 7: one task for the
/// grace window after a pause).
///
/// On expiration the task is ended inside the system's handler, before it returns, as UIKit
/// requires, and the coordinator is told; its own `end` for that task then does nothing.
/// Never leaks a task (PLAN 7): the system ends an app that keeps one past its time.
@MainActor
public final class SystemBackgroundTasks: BackgroundTaskRunning {
    /// The tasks begun and not ended yet.
    private var open: Set<UIBackgroundTaskIdentifier> = []

    public init() {}

    public func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID? {
        let expired = ExpiringTask()
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "NovelHere.pause") { [weak self] in
            if let identifier = expired.identifier { self?.endOpen(identifier) }
            onExpiration()
        }
        guard identifier != .invalid else { return nil }
        expired.identifier = identifier
        open.insert(identifier)
        return BackgroundTaskID(rawValue: identifier.rawValue)
    }

    /// Ends a task begun here, or the one a continued task's expiration handler took
    /// (`SystemContinuedProcessing`, design-3 §5.4's ordered stop), which the download
    /// runner ends through this adapter too.
    public func end(_ task: BackgroundTaskID) async {
        let identifier = UIBackgroundTaskIdentifier(rawValue: task.rawValue)
        if open.contains(identifier) {
            endOpen(identifier)
        } else {
            _ = BGExpiryBackgroundTask.end(identifier)
        }
    }

    private func endOpen(_ identifier: UIBackgroundTaskIdentifier) {
        guard open.remove(identifier) != nil else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

/// The identifier the expiration handler ends; set once `beginBackgroundTask` has returned.
/// Both run on the main actor.
@MainActor
private final class ExpiringTask {
    var identifier: UIBackgroundTaskIdentifier?
}
#endif
