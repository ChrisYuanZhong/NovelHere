import BookLibrary
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import Observation
import Storage
import SystemAdapters

/// The app's one model: it launches `HereBookServices` at app start, mirrors what the facade
/// publishes into plain properties for the views, forwards the system's events to the
/// facade, and holds where the UI is (tab, reader, player, first run, consent).
///
/// **What each UI area may use** (read-only unless marked; actions go to the facade
/// directly through `services`, except the helpers named here):
///
/// - Every area: `services` (only in views shown once launched, which all area views are),
///   `nowPlaying`, `settings`, `togglePlayPause()`, and from Shared the
///   `message` / `statusText` / `offersRetry` helpers for errors and the cloud's state and
///   `BookCoverView`.
/// - Library (`LibraryView`, `ReaderView`): `books`, `positions`, `isImportingBook`,
///   `bookImporter` (every import, the picker's and "Open in"'s), `openReader(bookID:)`,
///   `closeReader()`; `services.deleteBook` and `services.library` (outline, covers, the
///   source file, chapters, resources); the reader saves and reads its position with
///   `services.saveReadingPosition` / `services.readingPosition`, and presents
///   `FullPlayerView` in a sheet of its own (the root's sheet cannot come up over the cover).
/// - Player (`MiniPlayerView`, `FullPlayerView`, `ListenView`): `usage`, `configs`,
///   `sleepTimerDeadline`, `needsCloudConsent`, `requestCloudConsent()`, `showFullPlayer()`;
///   writes `isFullPlayerPresented`, `selectedTab`. `FullPlayerView` closes itself with
///   `dismiss`, as it may be the reader's sheet.
/// - Settings (`SettingsView`, `FirstRunView`, `ConsentView`): `configs`, `usage`,
///   `cloudConsent`, `needsCloudConsent`, `giveCloudConsent()`, `declineCloudConsent()`,
///   `withdrawCloudConsent()`, `dismissFirstRun()`, `requestCloudConsent()`.
///
/// The root decides when the first-run and consent screens appear (`onboarding`); their
/// views only call the helpers above.
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case ready
        case failed(LaunchError)
    }

    // MARK: Launch

    private(set) var phase = Phase.launching
    /// Nil until the launch succeeded. Code that can run before (the URL handler, the debug
    /// automation) reads this; views use `services`.
    private(set) var launchedServices: HereBookServices?

    // MARK: What the facade publishes, as last received

    private(set) var books: [BookRecord] = []
    /// Every book's reading and listening positions by book id, as stored (the library's
    /// progress). The listening one changes at every sentence while playing.
    private(set) var positions: [String: BookPositions] = [:]
    private(set) var configs: [ConfigSummary] = []
    private(set) var settings = ListeningSettingsValues()
    private(set) var nowPlaying = NowPlayingSnapshot.idle
    /// When a minutes sleep timer ends, on the wall clock: the snapshot's seconds left
    /// counted from when it arrived. Snapshots come at changes only, so while paused the
    /// figure in the last one can be long out of date; this stays right.
    private(set) var sleepTimerDeadline: Date?
    private(set) var usage: [UsageMeter] = []
    /// When the user agreed to the cloud voice; nil while they have not (PLAN 14).
    private(set) var cloudConsent: Date?

    // MARK: Where the UI is

    var selectedTab = AppTab.library
    /// The book open in the reader, a full-screen cover over everything.
    var reader: ReaderRoute?
    var isFullPlayerPresented = false
    /// The first-run or consent screen, presented by the root.
    var onboarding: OnboardingScreen?
    /// Every book import, the library's picker and "Open in" alike; the library shows its
    /// progress, questions and failures.
    let bookImporter = BookImporter()

    // MARK: Internals

    @ObservationIgnored let system: SystemEnvironment
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var observers: [Task<Void, Never>] = []
    /// Lifecycle events go to the facade one after another, in the order they happened.
    @ObservationIgnored var lastLifecycleEvent: Task<Void, Never>?
    @ObservationIgnored var isInBackground = false
    /// Files handed to the app ("Open in") before the launch finished.
    @ObservationIgnored var pendingImports: [URL] = []
    @ObservationIgnored var onboardingState = OnboardingState()

    /// Makes the system's adapters (PLAN 7: at app start, not in a view, so the remote
    /// command handlers exist on a background launch with no window). `start()` launches.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        system = SystemEnvironment(onDeviceVoiceLabel: PlayerStateText.onDeviceVoice)
        #if DEBUG
            selectedTab = DebugLaunch.initialTab(defaults) ?? .library
        #endif
    }

    /// The facade. Valid in every view shown once the launch succeeded (`phase == .ready`),
    /// which every area's view is; nowhere else.
    var services: HereBookServices {
        guard let launchedServices else { preconditionFailure("HereBookServices is used before the launch finished") }
        return launchedServices
    }

    var isImportingBook: Bool { bookImporter.isRunning }

    // MARK: - Launch

    /// Launches the facade, at app start and again from the failure screen (`retryLaunch`).
    func start() {
        Task { await launch() }
    }

    func retryLaunch() {
        guard case .failed = phase else { return }
        start()
    }

    private func launch() async {
        phase = .launching
        #if DEBUG
            DebugLaunch.resetDataIfAsked(defaults)
        #endif
        do throws(LaunchError) {
            let services = try await HereBookServices.launch(try system.make())
            launchedServices = services
            follow(services)
            phase = .ready
            await launched()
        } catch {
            phase = .failed(error)
        }
    }

    /// Mirrors every stream of the facade into the model, and forwards the system's events
    /// (audio session, remote commands) in the order they came, for the life of the app.
    private func follow(_ services: HereBookServices) {
        let events = system.events
        observers = [
            Task { [weak self] in
                for await books in services.books() {
                    self?.books = books
                    self?.booksChanged()
                }
            },
            Task { [weak self] in
                for await configs in services.configs() {
                    self?.configs = configs
                    self?.configsChanged()
                }
            },
            Task { [weak self] in
                for await consent in services.cloudConsent() {
                    self?.cloudConsent = consent
                    self?.cloudConsentChanged()
                }
            },
            Task { [weak self] in
                for await positions in services.positions() { self?.positions = positions }
            },
            Task { [weak self] in
                for await settings in services.settings() { self?.settings = settings }
            },
            Task { [weak self] in
                for await snapshot in services.nowPlaying() {
                    self?.nowPlaying = snapshot
                    self?.sleepTimerDeadline = snapshot.sleepTimer?.secondsLeft.map { Date.now.addingTimeInterval($0) }
                }
            },
            Task { [weak self] in
                for await usage in services.usage() { self?.usage = usage }
            },
            Task {
                for await event in events { await services.handle(event) }
            },
        ]
    }
}

/// The root's tabs (PLAN 10: 书架 / 听书 / 设置).
enum AppTab: String, Hashable, CaseIterable {
    case library, listen, settings
}

/// The book the reader shows.
struct ReaderRoute: Identifiable, Hashable {
    let bookID: String
    var id: String { bookID }
}
