import Listening
import SystemAdapters
import Testing
import UserNotifications
@testable import NovelHere

/// A tapped download notification opens 听书's Downloads list (decision 99): both kinds the
/// runner posts, by the identifier their `userInfo` carries; nothing else does.
struct DownloadNotificationRouterTests {
    private func userInfo(of notice: DownloadNotification) -> [AnyHashable: Any] {
        SystemDownloadNotifications.content(of: notice).userInfo
    }

    @Test func bothDownloadNotificationsOpenTheDownloads() {
        let downloaded = DownloadNotification(
            identifier: DownloadNotification.downloadedIdentifier("d1"), title: "Downloaded", body: "")
        let paused = DownloadNotification(
            identifier: DownloadNotification.pausedIdentifier, title: "Download Paused", body: "")
        #expect(DownloadNotificationRouter.opensDownloads(userInfo(of: downloaded)))
        #expect(DownloadNotificationRouter.opensDownloads(userInfo(of: paused)))
    }

    @Test func otherNotificationsOpenNothing() {
        #expect(!DownloadNotificationRouter.opensDownloads([:]))
        #expect(!DownloadNotificationRouter.opensDownloads(["aps": ["alert": "Hello"]]))
        // The key with something other than an identifier.
        #expect(!DownloadNotificationRouter.opensDownloads([SystemDownloadNotifications.identifierKey: 1]))
    }

    @Test func onlyTheTapOpens() {
        let notice = DownloadNotification(
            identifier: DownloadNotification.downloadedIdentifier("d1"), title: "Downloaded", body: "")
        #expect(
            !DownloadNotificationRouter.opensDownloads(
                userInfo(of: notice), action: UNNotificationDismissActionIdentifier))
    }

    /// The content `post` shows: words, thread, sound, level and the identifier the router
    /// reads.
    @Test func contentCarriesTheIdentifier() {
        let notice = DownloadNotification(identifier: DownloadNotification.pausedIdentifier, title: "T", body: "B")
        let content = SystemDownloadNotifications.content(of: notice)
        #expect(content.title == "T")
        #expect(content.body == "B")
        #expect(content.threadIdentifier == SystemDownloadNotifications.threadIdentifier)
        #expect(content.interruptionLevel == .active)
        #expect(content.sound != nil)
        #expect(content.userInfo[SystemDownloadNotifications.identifierKey] as? String == DownloadNotification.pausedIdentifier)
    }
}
