import CoreModel
import Foundation
import ListeningShared

/// The words of the background task's card and of the download notifications (design-3
/// §5.4, §5.7). The package holds no user-visible text: the app hands its localized wording
/// over after the launch (`NovelHereServices.setDownloadWording`); until then, and in tests,
/// `PlainDownloadWording` (English) is used.
public protocol DownloadWording: Sendable {
    /// "Downloading “天才俱乐部”".
    func downloadingTitle(book: String) -> String
    /// "3 h 10 min of 15 h", plus " · 2 more waiting" when others wait. Without a whole
    /// (the rest of the book, nothing stored yet): "Hasn't started downloading".
    func progressSubtitle(done: TimeInterval, total: TimeInterval?, othersWaiting: Int) -> String
    /// "Download paused: open NovelHere".
    func pausedTitle() -> String
    /// The card's subtitle after a background stop: "No internet", "Service busy", …; nil
    /// for no known reason.
    func shortReason(_ reason: DownloadShortReason?) -> String
    /// "Downloading while you listen".
    func downloadingWhileListeningTitle() -> String
    /// "Downloaded “天才俱乐部”".
    func downloadedTitle(book: String) -> String
    /// "15 h · 324 MB".
    func downloadedSubtitle(duration: TimeInterval, bytes: Int64) -> String
    /// "Download paused" and "“天才俱乐部”: 3 h 10 min of 15 h downloaded. Open NovelHere to
    /// continue." (with " · 2 more waiting"); without a whole, "“天才俱乐部” hasn't started
    /// downloading. Open NovelHere to continue."
    func pausedNotification(
        book: String, done: TimeInterval, total: TimeInterval?, othersWaiting: Int
    ) -> (title: String, body: String)
    /// "Downloaded" and "“天才俱乐部” · 15 h · 324 MB is ready to listen offline."
    func downloadedNotification(book: String, duration: TimeInterval, bytes: Int64) -> (title: String, body: String)
}

/// English wording with the system's duration and byte formatters: the default until the
/// app hands over its localized one.
public struct PlainDownloadWording: DownloadWording {
    public init() {}

    static func duration(_ seconds: TimeInterval) -> String {
        let clamped = max(seconds.isFinite ? seconds : 0, 0)
        return Duration.seconds(clamped.rounded()).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated, zeroValueUnits: .hide))
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountText.string(count)
    }

    public func downloadingTitle(book: String) -> String { "Downloading “\(book)”" }

    public func progressSubtitle(done: TimeInterval, total: TimeInterval?, othersWaiting: Int) -> String {
        let base = total.map { "\(Self.duration(done)) of \(Self.duration($0))" } ?? "Hasn't started downloading"
        guard othersWaiting > 0 else { return base }
        return base + " · \(othersWaiting) more waiting"
    }

    public func pausedTitle() -> String { "Download paused: open NovelHere" }

    public func shortReason(_ reason: DownloadShortReason?) -> String {
        switch reason {
        case .noInternet: "No internet"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .serviceBusy: "Service busy"
        case .connectionUnreliable: "Connection unreliable"
        case .quotaUsedUp: "Quota used up"
        case .notEnoughStorage: "Not enough storage"
        case .weakConnection: "Weak connection"
        case .voiceUnavailable: "Voice unavailable"
        case .waitingForUnlock: "Waiting for unlock"
        case .applyingReplacements: "Applying replacements"
        case nil: ""
        }
    }

    public func downloadingWhileListeningTitle() -> String { "Downloading while you listen" }

    public func downloadedTitle(book: String) -> String { "Downloaded “\(book)”" }

    public func downloadedSubtitle(duration: TimeInterval, bytes: Int64) -> String {
        "\(Self.duration(duration)) · \(Self.bytes(bytes))"
    }

    public func pausedNotification(
        book: String, done: TimeInterval, total: TimeInterval?, othersWaiting: Int
    ) -> (title: String, body: String) {
        var body = total.map { "“\(book)”: \(Self.duration(done)) of \(Self.duration($0)) downloaded." }
            ?? "“\(book)” hasn't started downloading."
        if othersWaiting > 0 { body += " · \(othersWaiting) more waiting." }
        return ("Download paused", body + " Open NovelHere to continue.")
    }

    public func downloadedNotification(book: String, duration: TimeInterval, bytes: Int64) -> (title: String, body: String) {
        ("Downloaded", "“\(book)” · \(Self.duration(duration)) · \(Self.bytes(bytes)) is ready to listen offline.")
    }
}
