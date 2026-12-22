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

/// The app's one model: it launches `NovelHereServices` at app start, mirrors what the facade
/// publishes into plain properties for the views, forward the system's events to the
/// facade, and holds where the UI is (tab, reader, player, first run, consent).
///
/// **What each UI area may use** (read-only unless marked; actions go to the facade
/// directly through `services`, except the helpers named here):
///
/// - Every area: `services` (only in views shown once launched, which all area views are),
///   `nowPlaying` (the whole snapshot) or, for a view that shows only some of it, `playing`
///   (its parts, each observed alone), `settings`, `togglePlayPause()`, the app's Stop
///   (`stopListening(bookID:readerPlace:from:)`, `stopOpenBook(from:)`, decision 68) and
///   `listeningStop` (raised after each), and from Shared the
///   `message` / `attentionText` / `offersRetry` helpers for errors and the cloud's state and
///   `BookCoverView`.
/// - Library (`LibraryView`, `ReaderView`): `books`, `latestActivity` (each book's latest
///   read, listen or import, for the Recently Read order), `shelf` (each book's progress, its listening
///   position else its reading position, observed per book), `isImportingBook`, `bookImporter` (every import, the
///   picker's and "Open in"'s), `openReader(bookID:)`, `closeReader()`; `services.deleteBook`
///   and `services.library` (outline, covers, the source file, chapters, resources); the
///   reader saves and reads its position with `services.saveReadingPosition` /
///   `services.readingPosition`, opens its book for listening with `openForReader(bookID:)`,
///   and presents `FullPlayerView` in a sheet of its own (the root's sheet cannot come up
///   over the cover).
/// - Reader (`Reader/`, and its sheets through `ReaderNavigating`): `readerAppearance` and
///   `setReaderAppearance(_:)`, `importedFonts` and `fontsChanged()`; `services` for
///   bookmarks, search, fonts and theme pictures. The page shows `themeDraft` over the
///   stored theme (`themeInEffect(systemIsDark:)`) and lays out again when `fontGeneration`
///   grows.
/// - The appearance sheet (`Reader/Appearance/`, design-2 §4, §5): `userThemes`,
///   `themeDraft`, `editedTheme`, and the theme actions of `AppModel+Themes`
///   (`editTheme`, `selectTheme`, `saveThemeDraft`, `discardThemeDraft`, `renameTheme`,
///   `deleteTheme`, `defaultThemeName`, `themeWrites.flush()`); `fontDownloads` (each Apple
///   font's state, Cancel, the failure), `downloadFont(_:)` and `availability(of:)`.
/// - Downloads (`Downloads/`, 听书's Downloads section, Settings → Storage, the library
///   ring): `downloads` (records, totals, per-book shelf marks, and the download actions).
/// - Player (`MiniPlayerView`, `FullPlayerView`, `ListenView`): `playing`, `usage`, `configs`,
///   `needsCloudConsent`, `showFullPlayer()`;
///   writes `isFullPlayerPresented`, `selectedTab`, `listenPath`. `FullPlayerView` closes
///   itself with `dismiss`, as it may be the reader's sheet. `ListenView`'s voice row pushes
///   Settings' `ConfigListView` (服务器语音) in its own stack (`listenPath`), where a tapped
///   download notification opens the Downloads list (`showDownloads()`, decision 99).
/// - Settings (`SettingsView`, `FirstRunView`, `ConsentView`): `configs`, `usage`,
///   `cloudConsent`, `needsCloudConsent`, `giveCloudConsent()`, `declineCloudConsent()`,
///   `withdrawCloudConsent()`, `dismissFirstRun()`.
/// - The Azure setup and the voice editor (`Settings/`, design-2 §7, §8): `configs` (each
///   with its `azure` settings and non-secret `keyID`), `voiceCatalogs` (read and written:
///   the voice lists fetched in this process, by region host), and through `services` the
///   setup's calls (`fetchAzureVoices`, `refreshAzureVoices`, `cachedAzureVoices`,
///   `playSample`, `addAzureVoice`, `saveAzureVoice`, `audioSize(ofVoices:)`,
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
    private(set) var launchedServices: NovelHereServices?

    // MARK: What the facade publishes, as last received

    private(set) var books: [BookRecord] = []
    /// Each book's import by id (its date, and whether its file named a cover), assigned
    /// only when one changes (an import, a delete, "Replace"): a cover's key carries the
    /// date, so a replaced book shows its new cover, and a book whose file named none shows
    /// its generated cover at once (decision 117).
    private(set) var bookImports: [String: BookImport] = [:]
    /// Each book's latest activity by id, the latest of its import and its reading and
    /// listening saves (PLAN 10 "Library sort"). The facade publishes it only when the
    /// books' order by it changes, not at every sentence heard, so the shelf re-sorts then.
    private(set) var latestActivity: [String: Date] = [:]
    /// Each book's progress (its listening position, else its reading position: decision
    /// 68), one observable value per book: a row of the shelf follows its own book only, so
    /// the listening position, which moves at every sentence, re-renders one row.
    let shelf = ShelfPositions()
    /// The downloads, mirrored from the facade (design-3 §9), with their actions.
    let downloads = DownloadsModel()
    private(set) var configs: [ConfigSummary] = []
    private(set) var settings = ListeningSettingsValues()
    /// `settings` are the stored ones, not the defaults of before the launch.
    @ObservationIgnored private var hasReceivedSettings = false
    /// The book's own controls outside the app (decision 151).
    @ObservationIgnored private let bookActivity = BookLiveActivity()
    /// The snapshot as last received: a view that reads it follows every snapshot (about one
    /// a second while playing).
    private(set) var nowPlaying = NowPlayingSnapshot.idle
    /// The snapshot's parts, each observed alone and assigned only when it changes.
    let playing = NowPlayingParts()
    /// Raised after every Stop in the app (decision 68, `stopListening`): the reader showing
    /// that book forgets its marks (`ReaderModel.listeningStopped(_:)`).
    private(set) var listeningStop: ListeningStop?
    private(set) var usage: [UsageMeter] = []
    /// When the user agreed to the cloud voice; nil while they have not (PLAN 14).
    private(set) var cloudConsent: Date?
    /// The reader's appearance as stored, or as just set (`setReaderAppearance`).
    private(set) var readerAppearance = ReaderAppearance()
    /// The imported fonts, registered and usable by PostScript name; empty until the
    /// launch's registration has run.
    private(set) var importedFonts: [ImportedFont] = []
    /// Grows each time the fonts this process can use change (an import or a removal, an
    /// Apple font downloaded or activated: `fontsChanged()`); the reader's text style
    /// carries it, so the page is set again in a family that just became usable.
    var fontGeneration = 0
    /// The user's themes, in the order they were made (design-2 §4), as the facade lists
    /// them; the theme actions (`AppModel+Themes`) change it at once too, so a swatch does
    /// not wait for the list's echo.
    var userThemes: [UserTheme] = []
    /// The theme being made from a built-in in the appearance sheet, in memory only until it
    /// is named (design-2 §4.4): the reader shows it over the stored theme
    /// (`ReaderPage.theme`), and a kill loses it.
    var themeDraft: ThemeDraft?
    /// The Azure voice lists fetched in this process, by region host (design-2 §7.4): the
    /// setup's and the editor's voice picker show them, and a fetch or Refresh replaces one.
    /// The facade keeps the last one of each host on disk too (`cachedAzureVoices`).
    var voiceCatalogs: [String: AzureVoiceCatalog] = [:]

    // MARK: Where the UI is

    var selectedTab = AppTab.library
    /// What 听书's navigation stack shows over its list (its links' and `showDownloads()`'s).
    var listenPath: [ListenDestination] = []
    /// 听书's stack's identity: `showDownloads()` makes a new one, so what its links pushed
    /// by view (a download's detail), which the path does not hold, goes too.
    var listenStack = 0
    /// The book open in the reader, a full-screen cover over everything. The coordinator is
    /// told which (`setReaderBook`): the end of that book writes the reader's place, as the
    /// players' Stop over the reader does (decision 91).
    var reader: ReaderRoute? {
        didSet { launchedServices?.coordinator.setReaderBook(reader?.bookID) }
    }
    /// The page rising for the reader as the player leaves, while it is on screen (Open in
    /// Reader).
    @ObservationIgnored weak var readerRise: ReaderRise?
    var isFullPlayerPresented = false
    /// Grows when a Home Screen action asks the reader to show its player (decision 78): the
    /// root's sheet cannot come up over the reader.
    var readerPlayerRequest = 0
    /// The first-run or consent screen, presented by the root.
    var onboarding: OnboardingScreen?
    /// Every book import, the library's picker and "Open in" alike; the library shows its
    /// progress, questions and failures.
    let bookImporter = BookImporter()
    /// Apple's downloadable Chinese fonts: each family's download state, the downloads and
    /// their Cancel, and the launch's activation of the reader's family (design-2 §5.4).
    let fontDownloads: FontDownloader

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
    /// The Home Screen menu's inputs and its last value (decision 78, `AppModel+HomeScreen`):
    /// every book's positions as last received, nil before the first; the books' list came.
    @ObservationIgnored var storedPositions: [String: BookPositions]?
    /// The first list came: before it, `books` is empty because nothing was read yet, so the
    /// library shows no "No Books" and the Home Screen menu is not set.
    private(set) var hasReceivedBooks = false
    @ObservationIgnored var homeScreenMenu: HomeScreenMenu?
    @ObservationIgnored var hasSetHomeScreenMenu = false
    /// The launch under way or done (`ready()` waits for it).
    @ObservationIgnored private var launching: Task<Void, Never>?
    /// The appearance's and the user themes' writes in order, and the themes' in-place
    /// edits coalesced (design-2 §4.4).
    @ObservationIgnored let themeWrites = ThemeWriteQueue()
    /// Counts `setReaderAppearance` calls: only the latest one's outcome is shown.
    @ObservationIgnored private var appearanceChanges = 0
    /// The appearances saved here whose echo from the database has not come yet, oldest
    /// first: an echo of an older one arriving after a newer one was set is not shown.
    @ObservationIgnored private var unechoedAppearances: [ReaderAppearance] = []
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Launch")
    /// The app's Stop (decision 68), with the player's other logs (offsets only).
    fileprivate static let playerLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Player")

    /// Makes the system's adapters (PLAN 7: at app start, not in a view, so the remote
    /// command handlers exist on a background launch with no window), Now Playing's with
    /// the generated cover of a book without one (decision 117). `start()` launches.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        system = SystemEnvironment(drawCover: { title, author in
            GeneratedCover(title: title, author: author).image(pixelSize: GeneratedCover.nowPlayingPixelSize)
        })
        #if DEBUG
            selectedTab = DebugLaunch.initialTab(defaults) ?? .library
            fontDownloads = DebugFonts.downloader(defaults)
        #else
            fontDownloads = FontDownloader(memory: .defaults(defaults))
        #endif
    }

    /// The facade. Valid in every view shown once the launch succeeded (`phase == .ready`),
    /// which every area's view is; nowhere else.
    var services: NovelHereServices {
        guard let launchedServices else { preconditionFailure("NovelHereServices is used before the launch finished") }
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
    func ready() async throws(LaunchError) -> NovelHereServices {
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
            let services = try await NovelHereServices.launch(try system.make())
            let milliseconds = (clock.now - started) / .milliseconds(1)
            Self.logger.info("NovelHereServices.launch: \(milliseconds, format: .fixed(precision: 1)) ms")
            launchedServices = services
            activateRememberedFonts(services)
            // Before the books' list is followed: the first-run decision counts a shelf that
            // gets the sample books as empty (decision 116), however soon they arrive.
            onboardingState.addsSampleBooks = await services.claimSampleBooks()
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
    private func follow(_ services: NovelHereServices) {
        let events = system.events
        observers = [
            Task { [weak self] in
                for await books in services.books() {
                    self?.books = books
                    self?.noteImports(of: books)
                    self?.booksChanged()
                    if self?.hasReceivedBooks == false { self?.hasReceivedBooks = true }
                    self?.updateHomeScreenMenu()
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
                for await positions in services.positions() {
                    self?.shelf.update(positions)
                    self?.storedPositions = positions
                    self?.updateHomeScreenMenu()
                }
            },
            Task { [weak self] in
                for await activity in services.latestActivity() { self?.latestActivity = activity }
            },
            Task { [weak self] in
                for await appearance in services.readerAppearance() { self?.storedAppearanceChanged(to: appearance) }
            },
            Task { [weak self] in
                for await themes in services.userThemes() { self?.userThemes = themes }
            },
            Task { [weak self] in
                let fonts = await services.importedFonts()
                self?.importedFonts = fonts
            },
            Task { [weak self] in
                for await settings in services.settings() {
                    self?.settings = settings
                    self?.hasReceivedSettings = true
                    self?.updateBookActivity()
                }
            },
            Task { [weak self] in
                for await snapshot in services.nowPlaying() {
                    self?.mirror(snapshot)
                    self?.updateHomeScreenMenu()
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

// Stop (requests-10b/10c, decision 68).
extension AppModel {
    /// Stop in the app: stops `bookID` if it is the book open for listening and clears its
    /// listening position. `readerPlace`: the reader's kept reading progress when the reader
    /// calls; when a reader shows the book and another control stops it (the compact player
    /// over the reader), the coordinator's place for that book (the reader's last rest, its
    /// top line, `readingPlace(of:)`; never where its Play would start, decision 118). Then
    /// brings the mirror up to date and tells the reader.
    func stopListening(bookID: String, readerPlace: TextPosition?, from place: ListeningStopPlace) async {
        let coordinator = services.coordinator
        let readerPlace = readerPlace ?? (reader?.bookID == bookID ? coordinator.readingPlace(of: bookID) : nil)
        #if DEBUG
            let reading = readerPlace.map { "\($0.chapterIndex):\($0.utf16Offset)" } ?? "kept"
            Self.playerLogger.info(
                "Stop Listening: book \(bookID, privacy: .public) from \(String(describing: place), privacy: .public), reading \(reading, privacy: .public)")
        #endif
        await services.stopListening(bookID: bookID, readerPlace: readerPlace, from: place)
        // The mirror now, not when the stream's task runs: a reader told of the Stop must not
        // see the paused sentence.
        mirrorSnapshotNow()
        listeningStop = ListeningStop(bookID: bookID, id: (listeningStop?.id ?? 0) &+ 1, isEnd: false)
    }

    /// The players' Stop: the book open for listening.
    func stopOpenBook(from place: ListeningStopPlace) async {
        guard let bookID = services.coordinator.snapshot.book?.bookID else { return }
        await stopListening(bookID: bookID, readerPlace: nil, from: place)
    }

    /// The coordinator's snapshot in the mirror at once (after a command whose result the
    /// caller reads next), not when the stream's task runs.
    func mirrorSnapshotNow() {
        mirror(services.coordinator.snapshot)
    }

    /// A snapshot into the mirror. The end of a book counts as a Stop of it (decision 91):
    /// its readers drop the listening sentence they keep (`listeningStop`), as after the
    /// app's Stop.
    private func mirror(_ snapshot: NowPlayingSnapshot) {
        let ends = snapshot.state == .ended
            && (nowPlaying.state != .ended || nowPlaying.book?.bookID != snapshot.book?.bookID)
        nowPlaying = snapshot
        playing.update(snapshot)
        updateBookActivity()
        if ends, let bookID = snapshot.book?.bookID {
            listeningStop = ListeningStop(bookID: bookID, id: (listeningStop?.id ?? 0) &+ 1, isEnd: true)
        }
    }
}

// The book's Live Activity (decision 151).
extension AppModel {
    /// Brings the activity to what plays and to the switch.
    ///
    /// - Parameter canStart: iOS lets the app start one now; nil: while it is in the
    ///   foreground.
    func updateBookActivity(canStart: Bool? = nil) {
        guard hasReceivedSettings else { return }
        bookActivity.update(
            isOn: settings.playsWithOtherApps, listening: Self.activityState(nowPlaying),
            canStart: canStart ?? !isInBackground)
    }

    /// The open book as its activity shows it; nil when there is nothing to play or pause: no
    /// book, one that was stopped or never listened to, or its end.
    static func activityState(_ snapshot: NowPlayingSnapshot) -> ListeningActivityAttributes.ContentState? {
        let isPlaying = isAudible(snapshot.state)
        guard let book = snapshot.book, snapshot.state != .ended, isPlaying || snapshot.hasListeningPosition
        else { return nil }
        return .init(title: book.title, chapter: snapshot.chapterTitle, isPlaying: isPlaying)
    }
}

/// One Stop in the app (`AppModel.listeningStop`): the book, a count so two Stops of the
/// same book are two changes, and whether it is the end of the book (decision 91), after
/// which the reader keeps no stopped sentence for its Play (`StoppedSentence`).
struct ListeningStop: Equatable {
    let bookID: String
    let id: Int
    let isEnd: Bool
}

extension AppModel {
    /// Assigns `bookImports` when a book's import changed, so a cover reloads only then.
    private func noteImports(of books: [BookRecord]) {
        let imports = Dictionary(
            books.map { ($0.id, BookImport($0)) }, uniquingKeysWith: { $0.importedAt >= $1.importedAt ? $0 : $1 })
        if imports != bookImports { bookImports = imports }
    }
}

// The reader's settings as the app holds them (PLAN 4.5 "Appearance").
extension AppModel {
    /// Shows `appearance` at once and saves it. A save that fails is in the diagnostics log,
    /// and the mirror goes back to what is stored, unless the appearance was set again
    /// meanwhile.
    ///
    /// The saves go one after another with the user themes' writes (`themeWrites`): two
    /// saves made in one go (a draft saved, then the theme tapped selected) are stored in
    /// the order they were made, not in the order their tasks happen to run (seen).
    func setReaderAppearance(_ appearance: ReaderAppearance) {
        setShownAppearance(appearance)
        appearanceChanges += 1
        unechoedAppearances.append(appearance)
        let change = appearanceChanges
        let services = services
        themeWrites.enqueue { [weak self] in
            guard await !services.setReaderAppearance(appearance), let self, change == appearanceChanges,
                  let stored = await services.currentReaderAppearance(), change == appearanceChanges else { return }
            // The save failed: what is stored is shown, and no echo of the saves is coming.
            unechoedAppearances = []
            setShownAppearance(stored)
        }
    }

    /// Shows an appearance without saving it: a user theme's in-place edit before its
    /// coalesced write, or a change the facade stores by itself (`AppModel+Themes`).
    func showReaderAppearance(_ appearance: ReaderAppearance) {
        setShownAppearance(appearance)
    }

    /// The reader shows `appearance`; its font's family is kept for the next launch, which
    /// makes it usable first (decision 79).
    private func setShownAppearance(_ appearance: ReaderAppearance) {
        readerAppearance = appearance
        let family: String? = if case .family(let family) = appearance.font { family } else { nil }
        fontDownloads.noteReaderFamily(family)
    }

    /// An appearance this model wrote by another way than `setReaderAppearance` (a user
    /// theme's write, which writes the selected theme's copy in the appearance too): its
    /// echo from the database is not shown over a newer value.
    func expectEcho(of appearance: ReaderAppearance) {
        appearanceChanges += 1
        unechoedAppearances.append(appearance)
    }

    /// The database's appearance changed: an echo of a save made here (shown already), an
    /// older save's late echo (not shown over the newer value), or a change of the facade's
    /// own (an imported font removed), which is shown.
    private func storedAppearanceChanged(to appearance: ReaderAppearance) {
        if let index = unechoedAppearances.firstIndex(of: appearance) {
            unechoedAppearances.removeFirst(index + 1)
            return
        }
        setShownAppearance(appearance)
    }

    /// The imported fonts changed (an import or a removal): read the list again, and set the
    /// page again (`fontGeneration`).
    func fontsChanged() async {
        importedFonts = await services.importedFonts()
        fontGeneration += 1
    }
}

/// The root's tabs (PLAN 10: 书架 / 听书 / 设置).
enum AppTab: String, Hashable, CaseIterable {
    case library, listen, settings
}

/// A screen 听书's navigation stack pushes over its list (`AppModel.listenPath`).
enum ListenDestination: Hashable {
    /// Every download (design-3 §8.3): All Downloads, and a tapped download notification
    /// (decision 99).
    case downloads
    /// 服务器语音, from the voice row.
    case serverVoices
}

/// The book the reader shows.
struct ReaderRoute: Identifiable, Hashable {
    let bookID: String
    /// The cover's identity: a book opened in the reader on screen takes its cover's, and
    /// replaces its book there; with another, that reader closes and a new one comes up.
    let id: String

    init(bookID: String, replacing current: ReaderRoute? = nil) {
        self.bookID = bookID
        id = current?.id ?? bookID
    }
}
