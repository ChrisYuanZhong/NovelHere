#if os(iOS)
    import Foundation
    import ListeningCoordinator
    import UserNotifications

    /// The two local notifications of a download (design-3 §5.7), "Downloaded" and
    /// "Download paused", through `UNUserNotificationCenter`: local only, at the default
    /// interruption level (a free personal team can sign them; Time Sensitive and push are
    /// paid capabilities). One identifier per kind replaces the earlier one. Tapping one
    /// opens HereBook; the app's notification delegate takes it to 听书 (`userInfo` names the
    /// notification).
    public struct SystemDownloadNotifications: DownloadNotifying {
        /// `userInfo` key of the notification's identifier.
        public static let identifierKey = "HereBook.download.notification"
        /// The thread the notifications are grouped under.
        public static let threadIdentifier = "HereBook.downloads"

        public init() {}

        public func authorization() async -> NotificationAuthorization {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: .notDetermined
            case .denied: .denied
            case .authorized: .authorized
            case .provisional: .provisional
            case .ephemeral: .ephemeral
            @unknown default: .denied
            }
        }

        public func requestAuthorization() async -> Bool {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }

        public func post(_ notice: DownloadNotification) async {
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.sound = .default
            content.interruptionLevel = .active
            content.threadIdentifier = Self.threadIdentifier
            content.userInfo = [Self.identifierKey: notice.identifier]
            // A delivered one with the same identifier goes first, so the newer one shows.
            center.removeDeliveredNotifications(withIdentifiers: [notice.identifier])
            try? await center.add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
        }

        public func remove(identifier: String) async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }
#endif
