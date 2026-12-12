import Foundation
import OSLog
import SystemAdapters
import UserNotifications

/// The app's `UNUserNotificationCenter` delegate (design-3 §5.7, decision 99): tapping a
/// download's notification ("Downloaded", "Download paused") opens NovelHere on 听书's
/// Downloads list, where a finished download is listed and a paused one continues by itself.
/// Set before the app finishes launching (`NovelHereApp.init`), so a tap that launched the app
/// is delivered too. The runner posts nothing while NovelHere is active, so one arriving then
/// is not shown over the app.
///
/// The completion-handler methods, not the `async` ones: Swift calls an `async` delegate
/// method's completion from the concurrency pool, and UIKit's completion of a notification
/// response must run on the main thread. Every tap ended the app that way before it came to
/// the front ("Call must be made on main thread", 2026-12-07).
final class DownloadNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    /// Weak: the app owns the model.
    private weak var model: AppModel?
    private nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Downloads")

    init(model: AppModel) {
        self.model = model
    }

    /// Becomes the center's delegate (which holds it weakly; the app keeps the router).
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let opensDownloads = Self.opensDownloads(
            response.notification.request.content.userInfo, action: response.actionIdentifier)
        Self.logger.info(
            "Notification tapped: opens Downloads \(opensDownloads, privacy: .public), main thread \(Thread.isMainThread, privacy: .public)")
        // Called once, on the main thread (`onMainThread`).
        nonisolated(unsafe) let completionHandler = completionHandler
        Self.onMainThread { [weak self] in
            if opensDownloads { self?.model?.showDownloads() }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // NovelHere is in front: its screens show the download's state.
        completionHandler([])
    }

    /// The tap of a download's notification, which carries its identifier under
    /// `identifierKey`, opens the Downloads list; dismissing it from Notification Center
    /// (only reported for a category that asks) opens nothing.
    nonisolated static func opensDownloads(
        _ userInfo: [AnyHashable: Any], action: String = UNNotificationDefaultActionIdentifier
    ) -> Bool {
        action == UNNotificationDefaultActionIdentifier
            && userInfo[SystemDownloadNotifications.identifierKey] is String
    }

    /// Runs `work` on the main thread: at once when called there (UIKit delivers a response
    /// there), else queued.
    private nonisolated static func onMainThread(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
    }
}
