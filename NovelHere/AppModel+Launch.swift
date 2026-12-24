import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import SwiftUI

// Before and after the launch, and the scene's phase handed to the facade (PLAN 7).
extension AppModel {
    /// What must be in place before `NovelHereServices` launches: in debug simulator builds,
    /// the spend guard of the live Azure runs and the planning caps (`DebugListening`).
    func prepareBeforeLaunch() {
        DownloadSheetModel.forgetBuildThreeChoice(in: defaults)
        #if DEBUG && targetEnvironment(simulator)
            DebugListening.prepareBeforeLaunch(defaults)
        #endif
        #if DEBUG
            DebugDownloads.prepareBeforeLaunch(defaults)
        #endif
    }

    /// What follows a successful launch: the scene's state, the restyle of books imported
    /// before the book's own formatting was kept, files handed over meanwhile, and in debug
    /// builds the automation of the launch arguments.
    func launched() async {
        scans.resumeIfNeeded(into: self)
        await services.setDownloadWording(AppDownloadWording())
        downloads.start(services)
        // The reader's font, made usable in this process without delaying the rest (the Apple
        // fonts downloaded before are being matched already, `activateRememberedFonts`), then
        // the rest of Apple's catalog probed.
        let services = services
        Task { await activateReaderFont(services) }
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
        // Books imported before the book's own formatting was kept get it from their kept
        // sources, at background priority while the app is in the foreground (decision 70):
        // asked after the scene's state, so a launch into the background starts nothing.
        let previous = lastLifecycleEvent
        lastLifecycleEvent = Task {
            await previous?.value
            services.restyleBooksInBackground()
        }
        // A fresh install's sample books (decision 116), before the files handed over at this
        // cold start, which so come first on the shelf.
        if onboardingState.addsSampleBooks { await importSampleBooks() }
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
            scans.enteredBackground()
            // A theme's in-place edit still waiting for its write (design-2 §4.4).
            themeWrites.flush()
            // The sleep timer's length may have changed on Settings → Siri Shortcuts.
            updateHomeScreenMenu()
            send(.enteredBackground)
        case .active where isInBackground:
            isInBackground = false
            send(.enteredForeground)
            scans.becameActive(into: self)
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
/// (design-3 §5.4, §5.7): the Downloads screens' durations, sizes and short reasons
/// (`DownloadText`).
nonisolated struct AppDownloadWording: DownloadWording {
    func downloadingTitle(book: String) -> String {
        String(localized: "Downloading “\(book)”", comment: "The background task card's title while a download runs (design-3 §5.4); the book's title.")
    }

    func progressSubtitle(done: TimeInterval, total: TimeInterval?, othersWaiting: Int) -> String {
        let progress: String
        if let total {
            let done = DownloadText.duration(done)
            let total = DownloadText.duration(total)
            progress = String(
                localized: "\(done) of \(total) downloaded",
                comment: "The background task card's subtitle: listening time downloaded of the download's whole time (design-3 §5.4).")
        } else {
            progress = String(
                localized: "Hasn't started downloading",
                comment: "The background task card's subtitle for a download of the rest of the book before any of it is stored, when its whole time isn't known yet (design-3 §5.4).")
        }
        guard othersWaiting > 0 else { return progress }
        let waiting = String(
            localized: "\(othersWaiting) more waiting",
            comment: "Added to the background task card's subtitle after \" · \" when other downloads wait in the queue (design-3 §5.4).")
        return progress + " · " + waiting
    }

    func pausedTitle() -> String {
        String(localized: "Download paused: open NovelHere", comment: "The background task card's title when a download stopped in the background; the instruction is in the title because the subtitle reads \"Task Failed\" (design-3 §5.4).")
    }

    func shortReason(_ reason: DownloadShortReason?) -> String {
        reason.map { DownloadText.shortReason($0) } ?? ""
    }

    func downloadingWhileListeningTitle() -> String {
        String(localized: "Downloading while you listen", comment: "The background task card's last title when the task ends while audio plays and the download goes on under playback (design-3 §5.4).")
    }

    func downloadedTitle(book: String) -> String {
        String(localized: "Downloaded “\(book)”", comment: "The background task card's title when a download finished (design-3 §5.4); the book's title.")
    }

    func downloadedSubtitle(duration: TimeInterval, bytes: Int64) -> String {
        DownloadText.duration(duration) + " · " + DownloadText.bytes(bytes)
    }

    func pausedNotification(
        book: String, done: TimeInterval, total: TimeInterval?, othersWaiting: Int
    ) -> (title: String, body: String) {
        let title = String(localized: "Download paused", comment: "Title of the local notification when a download the person sent to the background paused there (design-3 §5.7).")
        guard let whole = total else {
            // The rest of the book with nothing stored yet: its whole time isn't known.
            let body = othersWaiting > 0
                ? String(
                    localized: "“\(book)” hasn't started downloading, \(othersWaiting) more waiting. Open NovelHere to continue.",
                    comment: "Body of the \"Download paused\" notification for a download of the rest of the book before any of it is stored, with other downloads paused in the queue: the book, how many others (design-3 §5.7).")
                : String(
                    localized: "“\(book)” hasn't started downloading. Open NovelHere to continue.",
                    comment: "Body of the \"Download paused\" notification for a download of the rest of the book before any of it is stored: the book (design-3 §5.7).")
            return (title, body)
        }
        let done = DownloadText.duration(done)
        let total = DownloadText.duration(whole)
        let body = othersWaiting > 0
            ? String(
                localized: "“\(book)”: \(done) of \(total) downloaded, \(othersWaiting) more waiting. Open NovelHere to continue.",
                comment: "Body of the \"Download paused\" notification with other downloads paused in the queue: the book, listening time downloaded, the whole time, how many others (design-3 §5.7).")
            : String(
                localized: "“\(book)”: \(done) of \(total) downloaded. Open NovelHere to continue.",
                comment: "Body of the \"Download paused\" notification: the book, listening time downloaded, the whole time (design-3 §5.7).")
        return (title, body)
    }

    func downloadedNotification(book: String, duration: TimeInterval, bytes: Int64) -> (title: String, body: String) {
        let title = String(localized: "Downloaded", comment: "Title of the local notification when a download finished while NovelHere wasn't active (design-3 §5.7).")
        let duration = DownloadText.duration(duration)
        let size = DownloadText.bytes(bytes)
        let body = String(
            localized: "“\(book)” · \(duration) · \(size) is ready to listen offline.",
            comment: "Body of the \"Downloaded\" notification: the book, its listening time and size (design-3 §5.7).")
        return (title, body)
    }
}
