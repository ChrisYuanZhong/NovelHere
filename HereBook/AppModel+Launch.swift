import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import SwiftUI

// Before and after the launch, and the scene's phase handed to the facade (PLAN 7).
extension AppModel {
    /// What must be in place before `HereBookServices` launches: in debug simulator builds,
    /// the spend guard of the live Azure runs and the planning caps (`DebugListening`).
    func prepareBeforeLaunch() {
        #if DEBUG && targetEnvironment(simulator)
            DebugListening.prepareBeforeLaunch(defaults)
        #endif
        #if DEBUG
            DebugDownloads.prepareBeforeLaunch(defaults)
        #endif
    }

    /// What follows a successful launch: the scene's state, files handed over meanwhile,
    /// and in debug builds the automation of the launch arguments.
    func launched() async {
        await services.setDownloadWording(AppDownloadWording())
        downloads.start(services)
        // The reader's Apple font, made usable in this process without delaying the rest.
        let services = services
        Task { await activateChosenFont(services) }
        if isInBackground {
            send(.enteredBackground)
        } else {
            // The first launch into the foreground: downloads paused by a kill continue
            // (design-3 §5.5); later returns come as `.enteredForeground`.
            let previous = lastLifecycleEvent
            lastLifecycleEvent = Task {
                await previous?.value
                await services.sceneBecameActive()
            }
        }
        let waiting = pendingImports
        pendingImports = []
        removeStrayInboxFiles(keeping: waiting)
        for url in waiting { await importBook(at: url) }
        #if DEBUG
            await runDebugLaunch(services)
        #endif
    }

    /// The scene went to the background or came back (PLAN 7: the coordinator notes a
    /// possible suspension; the diagnostics log is written out).
    func scenePhaseChanged(to scenePhase: ScenePhase) {
        switch scenePhase {
        case .background where !isInBackground:
            isInBackground = true
            // A theme's in-place edit still waiting for its write (design-2 §4.4).
            themeWrites.flush()
            send(.enteredBackground)
        case .active where isInBackground:
            isInBackground = false
            send(.enteredForeground)
        default:
            break
        }
    }

    /// Hands a lifecycle event to the facade after the ones before it. Before the launch it
    /// is dropped; `launched()` sends the background state the scene is in.
    private func send(_ event: SystemEvent) {
        guard let services = launchedServices else { return }
        let previous = lastLifecycleEvent
        lastLifecycleEvent = Task {
            await previous?.value
            await services.handle(event)
        }
    }
}

/// The background task card's and the download notifications' words, in the app's language
/// (design-3 §5.4, §5.7). Durations and sizes come from the system formatters.
nonisolated struct AppDownloadWording: DownloadWording {
    static func duration(_ seconds: TimeInterval) -> String {
        let clamped = max(seconds.isFinite ? seconds : 0, 0)
        return Duration.seconds(clamped.rounded()).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated, zeroValueUnits: .hide))
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountText.string(count)
    }

    func downloadingTitle(book: String) -> String {
        String(localized: "Downloading “\(book)”", comment: "The background task card's title while a download runs (design-3 §5.4); the book's title.")
    }

    func progressSubtitle(done: TimeInterval, total: TimeInterval, othersWaiting: Int) -> String {
        let done = Self.duration(done)
        let total = Self.duration(total)
        let progress = String(
            localized: "\(done) of \(total) downloaded",
            comment: "The background task card's subtitle: listening time downloaded of the download's whole time (design-3 §5.4).")
        guard othersWaiting > 0 else { return progress }
        let waiting = String(
            localized: "\(othersWaiting) more waiting",
            comment: "Added to the background task card's subtitle after \" · \" when other downloads wait in the queue (design-3 §5.4).")
        return progress + " · " + waiting
    }

    func pausedTitle() -> String {
        String(localized: "Download paused: open HereBook", comment: "The background task card's title when a download stopped in the background; the instruction is in the title because the subtitle reads \"Task Failed\" (design-3 §5.4).")
    }

    func shortReason(_ reason: DownloadShortReason?) -> String {
        switch reason {
        case .noInternet: String(localized: "No internet", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .waitingForWiFi: String(localized: "Waiting for Wi-Fi", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .serviceBusy: String(localized: "Service busy", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .connectionUnreliable: String(localized: "Connection unreliable", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .freeCharactersUsedUp: String(localized: "Free characters used up", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .notEnoughStorage: String(localized: "Not enough storage", comment: "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .weakConnection: String(localized: "Weak connection", comment: "Short reason a download paused, on the background task card: a satellite-only path (design-3 §6.6).")
        case .voiceUnavailable: String(localized: "Voice unavailable", comment: "Short reason a download paused, on the background task card: its voice was rejected, removed or turned off, or cloud voices are off.")
        case .waitingForUnlock: String(localized: "Waiting for unlock", comment: "Short reason a download paused, on the background task card: the key can't be read before the iPhone is first unlocked.")
        case nil: ""
        }
    }

    func downloadingWhileListeningTitle() -> String {
        String(localized: "Downloading while you listen", comment: "The background task card's last title when the task ends while audio plays and the download goes on under playback (design-3 §5.4).")
    }

    func downloadedTitle(book: String) -> String {
        String(localized: "Downloaded “\(book)”", comment: "The background task card's title when a download finished (design-3 §5.4); the book's title.")
    }

    func downloadedSubtitle(duration: TimeInterval, bytes: Int64) -> String {
        Self.duration(duration) + " · " + Self.bytes(bytes)
    }

    func pausedNotification(
        book: String, done: TimeInterval, total: TimeInterval, othersWaiting: Int
    ) -> (title: String, body: String) {
        let title = String(localized: "Download paused", comment: "Title of the local notification when a download the person sent to the background paused there (design-3 §5.7).")
        let done = Self.duration(done)
        let total = Self.duration(total)
        let body = othersWaiting > 0
            ? String(
                localized: "“\(book)”: \(done) of \(total) downloaded, \(othersWaiting) more waiting. Open HereBook to continue.",
                comment: "Body of the \"Download paused\" notification with other downloads paused in the queue: the book, listening time downloaded, the whole time, how many others (design-3 §5.7).")
            : String(
                localized: "“\(book)”: \(done) of \(total) downloaded. Open HereBook to continue.",
                comment: "Body of the \"Download paused\" notification: the book, listening time downloaded, the whole time (design-3 §5.7).")
        return (title, body)
    }

    func downloadedNotification(book: String, duration: TimeInterval, bytes: Int64) -> (title: String, body: String) {
        let title = String(localized: "Downloaded", comment: "Title of the local notification when a download finished while HereBook wasn't active (design-3 §5.7).")
        let duration = Self.duration(duration)
        let size = Self.bytes(bytes)
        let body = String(
            localized: "“\(book)” · \(duration) · \(size) is ready to listen offline.",
            comment: "Body of the \"Downloaded\" notification: the book, its listening time and size (design-3 §5.7).")
        return (title, body)
    }
}
