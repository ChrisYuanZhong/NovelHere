import Foundation
import SystemAdapters
import UserNotifications

/// The app's `UNUserNotificationCenter` delegate (design-3 §5.7): tapping a download's
/// notification ("Download paused", "Downloaded") opens HereBook on 听书, where the download
/// continues by itself. Set before the app finishes launching (`HereBookApp.init`), so a tap
/// that launched the app is delivered too. The runner posts nothing while HereBook is
/// active, so one arriving then is not shown over the app.
final class DownloadNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    /// Weak: the app owns the model.
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    /// Becomes the center's delegate (which holds it weakly; the app keeps the router).
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard Self.isDownloadNotification(userInfo) else { return }
        await MainActor.run { model?.showListen() }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // HereBook is in front: its screens show the download's state.
        []
    }

    /// A download's notification carries its identifier under `identifierKey`.
    nonisolated static func isDownloadNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        userInfo[SystemDownloadNotifications.identifierKey] is String
    }
}
