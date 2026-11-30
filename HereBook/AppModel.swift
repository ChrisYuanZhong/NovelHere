import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import Observation
import OSLog
import ReaderFonts
import Storage
import SystemAdapters

/// The app's one model: it launches `HereBookServices` at app start, mirrors what the facade
/// publishes into plain properties for the views, forward the system's events to the
/// facade, and holds where the UI is (tab, reader, player, first run, consent).
///
/// **What each UI area may use** (read-only unless marked; actions go to the facade
/// directly through `services`, except the helpers named here):
///
/// - Every area: `services` (only in views shown once launched, which all area views are),
///   `nowPlaying`, `settings`, `togglePlayPause()`, and from Shared the
///   `message` / `statusText` / `offersRetry` helpers for errors and the cloud's state and
///   `BookCoverView`.
/// - Library (`LibraryView`, `ReaderView`): `books`, `latestActivity` (each book's latest
///   read, listen or import, for the Recently Read order), `shelf` (each book's latest
///   position, observed per book), `isImportingBook`, `bookImporter` (every import, the
///   picker's and "Open in"'s), `openReader(bookID:)`, `closeReader()`; `services.deleteBook`
///   and `services.library` (outline, covers, the source file, chapters, resources); the
///   reader saves and reads its position with `services.saveReadingPosition` /
///   `services.readingPosition`, and presents `FullPlayerView` in a sheet of its own (the
///   root's sheet cannot come up over the cover).
/// - Reader (`Reader/`, and its sheets through `ReaderNavigating`): `readerAppearance` and
///   `setReaderAppearance(_:)`, `importedFonts` and `fontsChanged()`; `services` for
///   bookmarks, search, fonts and theme pictures.
/// - Player (`MiniPlayerView`, `FullPlayerView`, `ListenView`): `usage`, `configs`,
///   `sleepTimerDeadline`, `needsCloudConsent`, `requestCloudConsent()`, `showFullPlayer()`;
///   writes `isFullPlayerPresented`, `selectedTab`. `FullPlayerView` closes itself with
///   `dismiss`, as it may be the reader's sheet. `ListenView`'s voice row pushes Settings'
///   `ConfigListView` (语音配置) in its own stack.
/// - Settings (`SettingsView`, `FirstRunView`, `ConsentView`): `configs`, `usage`,
///   `cloudConsent`, `needsCloudConsent`, `giveCloudConsent()`, `declineCloudConsent()`,
///   `withdrawCloudConsent()`, `dismissFirstRun()`, `requestCloudConsent()`.
/// - The Azure setup and the voice editor (`Settings/`, design-2 §7, §8): `configs` (each
///   with its `azure` settings and non-secret `keyID`), `voiceCatalogs` (read and written:
///   the voice lists fetched in this process, by region host), and through `services` the
///   setup's calls (`fetchAzureVoices`, `refreshAzureVoices`, `cachedAzureVoices`,
///   `playSample`, `addAzureVoice`, `updateAzureVoice`, `audioSize(ofVoices:)`,
///   `discardAudio(ofVoices:)`), each refused without consent. A typed key lives only in
///   the setup's own state until Add.
///
/// The root decides when the first-run and consent screens appear (`onboarding`); their
/// views only call the helpers above. App Intents reach the launched facade without a
/// view through `ServicesProvider`, which waits for `ready()`.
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
    /// Each book's latest activity by id, the latest of its import and its reading and
    /// listening saves (PLAN 10 "Library sort"). The facade publishes it only when the
    /// books' order by it changes, not at every sentence heard, so the shelf re-sorts then.
    private(set) var latestActivity: [String: Date] = [:]
    /// Each book's latest position (reading or listening, whichever moved last), one
    /// observable value per book: a row of the shelf follows its own book only, so the
    /// listening position, which moves at every sentence, re-renders one row.
    let shelf = ShelfPositions()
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
    /// The reader's appearance as stored, or as just set (`setReaderAppearance`).
    private(set) var readerAppearance = ReaderAppearance()
    /// The imported fonts, registered and usable by PostScript name; empty until the
    /// launch's registration has run.
    private(set) var importedFonts: [ImportedFont] = []
    /// The Azure voice lists fetched in this process, by region host (design-2 §7.4): the
    /// setup's and the editor's voice picker show them, and a fetch or Refresh replaces one.
    /// The facade keeps the last one of each host on disk too (`cachedAzureVoices`).
    var voiceCatalogs: [String: AzureVoiceCatalog] = [:]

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
    /// The launch under way or done (`ready()` waits for it).
    @ObservationIgnored private var launching: Task<Void, Never>?
    /// Counts `setReaderAppearance` calls: only the latest one's outcome is shown.
    @ObservationIgnored private var appearanceChanges = 0
    /// The appearances saved here whose echo from the database has not come yet, oldest
    /// first: an echo of an older one arriving after a newer one was set is not shown.
    @ObservationIgnored private var unechoedAppearances: [ReaderAppearance] = []
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Launch")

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
        launching = Task { await launch() }
    }

    func retryLaunch() {
        guard case .failed = phase else { return }
        start()
    }

    /// The facade once launched, for code that runs without a view (App Intents, through
    /// `ServicesProvider`): waits for the launch under way, not for what follows it (files
    /// handed over, `launched()`); throws the launch's failure.
    func ready() async throws(LaunchError) -> HereBookServices {
        while true {
            if let launchedServices { return launchedServices }
            if case .failed(let error) = phase { throw error }
            await launching?.value
        }
    }

    private func launch() async {
        phase = .launching
        #if DEBUG
            DebugLaunch.resetDataIfAsked(defaults)
        #endif
        prepareBeforeLaunch()
        do throws(LaunchError) {
            let clock = ContinuousClock()
            let started = clock.now
            let services = try await HereBookServices.launch(try system.make())
            let milliseconds = (clock.now - started) / .milliseconds(1)
            Self.logger.info("HereBookServices.launch: \(milliseconds, format: .fixed(precision: 1)) ms")
            launchedServices = services
            follow(services)
            phase = .ready
            // Not awaited: an intent waiting in `ready()` goes on now, not after an import
            // of a file handed over at the same cold start.
            Task { await launched() }
        } catch {
            phase = .failed(error)
        }
    }

    /// Mirrors every stream of the facade into the model, and forward the system's events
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
                for await positions in services.positions() { self?.shelf.update(positions) }
            },
            Task { [weak self] in
                for await activity in services.latestActivity() { self?.latestActivity = activity }
            },
            Task { [weak self] in
                for await appearance in services.readerAppearance() { self?.storedAppearanceChanged(to: appearance) }
            },
            Task { [weak self] in
                let fonts = await services.importedFonts()
                self?.importedFonts = fonts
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

// The reader's settings as the app holds them (PLAN 4.5 "Appearance").
extension AppModel {
    /// Shows `appearance` at once and saves it. A save that fails is in the diagnostics log,
    /// and the mirror goes back to what is stored, unless the appearance was set again
    /// meanwhile.
    func setReaderAppearance(_ appearance: ReaderAppearance) {
        readerAppearance = appearance
        appearanceChanges += 1
        unechoedAppearances.append(appearance)
        let change = appearanceChanges
        let services = services
        Task {
            await services.setReaderAppearance(appearance)
            var stored = services.readerAppearance().makeAsyncIterator()
            guard let value = await stored.next(), change == appearanceChanges, value != appearance else { return }
            // The save failed: what is stored is shown, and no echo of the saves is coming.
            unechoedAppearances = []
            readerAppearance = value
        }
    }

    /// The database's appearance changed: an echo of a save made here (shown already), an
    /// older save's late echo (not shown over the newer value), or a change of the facade's
    /// own (an imported font removed), which is shown.
    private func storedAppearanceChanged(to appearance: ReaderAppearance) {
        if let index = unechoedAppearances.firstIndex(of: appearance) {
            unechoedAppearances.removeFirst(index + 1)
            return
        }
        readerAppearance = appearance
    }

    /// The imported fonts changed (an import or a removal): read the list again.
    func fontsChanged() async {
        importedFonts = await services.importedFonts()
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
