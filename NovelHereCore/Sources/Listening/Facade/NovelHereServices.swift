import AudioStore
import AzureTTS
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import ReaderFonts
import Storage
import TTSConfig
import TTSControl
import TTSPlanning

/// The one object the app talks to (PLAN 6.12, 10, 11). Made once at launch, before any
/// window, with the app's adapters; it builds Storage, AudioStore, the library, the Azure
/// provider and probe, the scheduler and the coordinator, wires them, and keeps them in
/// step with the database (settings, configs, rules, positions).
///
/// On the main actor, like the app's model: every property and stream it hands out is a
/// `Sendable` value the model assigns as it comes; the work runs on the actors behind it.
///
/// **Launch, in order** (`launch`):
/// 1. `StorageDatabase(fileURL: <Application Support>/NovelHere.sqlite)`; on failure throw
///    `LaunchError.database` and build nothing else (never an empty database: see
///    `LaunchError`).
/// 2. `AudioStore(root: .../Audio)` and `AudioStore.reconcile()`, before anything can be
///    planned; then the stored configs (each row's key fingerprint matched to the key the
///    `SecretStore` holds, `matchingStoredKeys`), settings, rules and recent listening
///    positions, and retention once (`AudioStore.applyRetention`, PLAN 6.3), also before
///    anything is planned, so that no reader holds audio it removes.
/// 3. `BookLibrary(root: .../Books)`, `removeOrphanedDirectories()`.
/// 4. The provider and probe (`AzureSpeechClient(secrets:clock:)` unless the environment
///    brings one), the scheduler with the configs (none without the cloud consent),
///    settings and resume positions,
///    `start()`. The reconciliation's leftovers go to `SynthesisScheduler.discardLeftovers`
///    in a task of their own (cold start does not wait for it, PLAN 8).
/// 5. The coordinator with the preferences from the database, `start()` (which builds the
///    renderer's graph in the background: play builds it if it is not ready, so neither the
///    launch nor an App Intent that only asks waits for it, PLAN 8), and the most recently
///    listened book opened paused at its position (PLAN 7: never autoplays).
/// 6. Observation of settings, configs, rules and recent positions, pushed to the
///    scheduler, the coordinator and the library as they change (the cloud consent is pushed
///    by the two calls that change it). An observation that a read failure
///    ends is recorded and taken up again at the next return to the foreground
///    (`StorageWatch`, `storageState`).
/// 7. The imported fonts registered for the process (`FontLibrary.registerAll`), in a task of
///    its own that the launch does not wait for (`importedFonts()` does).
///
/// Once the app's own launch work is done it starts the restyle of books imported before
/// the book's own formatting was kept (`restyleBooksInBackground`, decision 70), at
/// background priority, which nothing waits for; it runs only while the app is in the
/// foreground.
///
/// Measured in the simulator with the 576-chapter test book on the shelf: the launch took
/// 327-352 ms while it waited for the renderer's graph (about 220 ms of it) and 111-129 ms
/// since; retention, the Keychain and directory clean-up take 1-4 ms each and stay in it.
///
/// Every write the facade makes (a config, a setting, a rule) is pushed to whoever it steers
/// before the call returns; the observations catch the writes made elsewhere (a config's
/// first success, recorded by the scheduler). A change that makes stored audio unusable (a
/// rule, a config's voice) can be priced first (`previewRuleChange`, `audioSize(ofVoices:)`,
/// PLAN 6.2).
///
/// **Consent** (PLAN 10, 14: App Review 5.1.2(i)). Until the user agrees
/// (`giveCloudConsent`) the scheduler is given no cloud config at all: no text request, no
/// reachability check, nothing else of the cloud, whatever configs are stored and enabled.
/// Configs can still be added, listed and edited, and playback uses stored audio and the
/// on-device voice. `withdrawCloudConsent` takes the configs from the scheduler before it
/// returns; a response already arriving may finish. The calls outside the scheduler (the
/// Azure setup's voice list, Refresh, Play Sample, the region check) refuse without the
/// consent before any request is built (`oneOffCloudCall`, design-2 §7.4).
@MainActor
public final class NovelHereServices {
    /// What the app hands over at launch.
    public struct Environment: Sendable {
        /// The app's Application Support directory: the database, `Audio/` and `Books/`
        /// live under it (PLAN 11).
        public var applicationSupport: URL
        /// The Keychain in the app (PLAN 5.1).
        public var secrets: any SecretStore
        /// `AzureTTS.SystemNetworkPathMonitor` in the app.
        public var pathMonitor: any NetworkPathMonitoring
        /// `Playback.EngineAudioRenderer` in the app; called once.
        public var makeRenderer: @Sendable (any DiagnosticsSink) -> any AudioRenderer
        /// `Playback.SystemVoiceProvider` in the app.
        public var localVoices: any LocalVoiceProvider
        public var session: any AudioSessionControlling
        public var nowPlaying: any NowPlayingPublishing
        public var remoteCommands: any RemoteCommandConfiguring
        public var backgroundTasks: any BackgroundTaskRunning
        public var clock: any ListeningClock
        public var dates: any DateSource
        /// The cloud voice and its reachability check; nil builds `AzureSpeechClient`.
        /// End-to-end tests pass a scripted one.
        public var cloud: (any CloudSpeechProvider & ReachabilityProbing)?
        /// Simulator builds: the simulator's path monitor can stick on "no path" (PLAN 6.7
        /// rule 1, `CloudGate.Policy.treatNoPathAsDegraded`).
        public var treatsNoPathAsDegraded: Bool
        /// The calls of the setup and the editor (design-2 §7.4), given the secret store they
        /// read keys from (the Keychain with the setup's unsaved key laid over it,
        /// `TransientSecretStore`); nil builds `AzureOneOffClient`. Tests pass a scripted one.
        public var makeOneOffClient: (@Sendable (any SecretStore) -> any OneOffCloudCalling)?
        /// `BGContinuedProcessingTask`, asked for only after a person's tap (design-3 §5.3):
        /// `SystemContinuedProcessing` in the app; the default has none (`unavailable`).
        public var continuedProcessing: any ContinuedProcessingRunning
        /// The free space a download checks before it writes (design-3 §6.7).
        public var freeSpace: any FreeSpaceReading
        /// Low Power Mode and Background App Refresh, read before a download starts.
        public var backgroundAvailability: any BackgroundAvailabilityReading
        /// The local notifications of downloads (design-3 §5.7); the default posts nothing.
        public var notifier: any DownloadNotifying
        /// One per process: raised by every ordered stop and by the background task's
        /// expiration handler; the scheduler starts no download request while it is up.
        public var stopFlag: DownloadStopFlag
        /// For tests: how many chapters the library replaces and prepares at once
        /// (`BookLibrary.init`); nil is what the device's cores give.
        var chapterSlots: (replacements: Int, preparations: Int?)?

        public init(
            applicationSupport: URL, secrets: any SecretStore, pathMonitor: any NetworkPathMonitoring,
            makeRenderer: @escaping @Sendable (any DiagnosticsSink) -> any AudioRenderer, localVoices: any LocalVoiceProvider,
            session: any AudioSessionControlling, nowPlaying: any NowPlayingPublishing,
            remoteCommands: any RemoteCommandConfiguring, backgroundTasks: any BackgroundTaskRunning,
            clock: any ListeningClock = SystemListeningClock(), dates: any DateSource = SystemDateSource(),
            cloud: (any CloudSpeechProvider & ReachabilityProbing)? = nil, treatsNoPathAsDegraded: Bool = false,
            makeOneOffClient: (@Sendable (any SecretStore) -> any OneOffCloudCalling)? = nil,
            continuedProcessing: any ContinuedProcessingRunning = NoContinuedProcessing(),
            freeSpace: any FreeSpaceReading = UnknownFreeSpace(),
            backgroundAvailability: any BackgroundAvailabilityReading = FixedBackgroundAvailability(),
            notifier: any DownloadNotifying = NoDownloadNotifications(), stopFlag: DownloadStopFlag = DownloadStopFlag()
        ) {
            self.applicationSupport = applicationSupport
            self.secrets = secrets
            self.pathMonitor = pathMonitor
            self.makeRenderer = makeRenderer
            self.localVoices = localVoices
            self.session = session
            self.nowPlaying = nowPlaying
            self.remoteCommands = remoteCommands
            self.backgroundTasks = backgroundTasks
            self.clock = clock
            self.dates = dates
            self.cloud = cloud
            self.treatsNoPathAsDegraded = treatsNoPathAsDegraded
            self.makeOneOffClient = makeOneOffClient
            self.continuedProcessing = continuedProcessing
            self.freeSpace = freeSpace
            self.backgroundAvailability = backgroundAvailability
            self.notifier = notifier
            self.stopFlag = stopFlag
        }
    }

    /// The single entry point for playback commands (App Intents call it directly). Every
    /// position it takes or returns (`seek(to:)`, `open(bookID:at:)`, `setReadingPlace`,
    /// `readingPlace(of:)`, `stopListening`) is a stored one, as every position of this
    /// object is (decision 121); a snapshot's `HighlightedSentence` carries both ranges.
    public let coordinator: PlaybackCoordinator
    /// Import, re-import, the reader's chapters and resources, covers. `shownChapter` gives
    /// the reader a chapter's text as shown with the map to its stored text (decision 121).
    public let library: BookLibrary
    let scheduler: SynthesisScheduler
    let database: StorageDatabase
    let audioStore: AudioStore
    let environment: Environment
    /// The ending of what a killed process left (launch step 4); tests wait for it.
    let leftoverEnding: Task<LeftoverReport, Never>
    /// The fonts the user imported (PLAN 4.5), registered for the process after launch
    /// (`fontRegistration`).
    let fonts: FontLibrary
    /// `FontLibrary.registerAll` of launch step 7; `importedFonts()` waits for it.
    let fontRegistration: Task<Void, Never>
    /// The reader's theme pictures.
    let themeImages: ThemeImageStore

    /// Every observation of the database goes through it (`storageState`).
    let storage: StorageWatch
    /// Pushes to the scheduler, the coordinator and the library, in the order they were made.
    let pushes = InOrderQueue()
    /// The configs as last pushed (`push`): what the facade reads of them without asking
    /// the database (speeds, downloads, the editor, the warm-up).
    var storedConfigs: [StoredCloudConfig]
    var pushedConfigs: [SchedulerConfig]?
    /// The config revision of design-2 §8.3: raised by an audio-affecting voice edit, which
    /// the coordinator's demand then carries too; every config push is tagged with it. In
    /// memory only: it and the coordinator's start at 0 at every launch.
    var configRevision: UInt64 = 0
    /// The revision the configs were last pushed with.
    var pushedRevision: UInt64 = 0
    var pushedSettings: ListeningSettingsValues?
    /// The speeds the coordinator has had and is getting from those pushes (`keepSpeeds`).
    var appliedSpeeds: AppliedSpeeds
    /// The preferences the coordinator was given last: the settings pushed with the
    /// configs' speeds (`pushPreferences`).
    var pushedPreferences: ListeningPreferences
    /// The replacement rules as the library was last told about them (`push(_:)`).
    var pushedRules: [ReplacementRule]
    /// `PrivacySettings.cloudConsent` is set: the scheduler gets the configs (`push(_:)`),
    /// and the one-off calls may send (`oneOffCloudCall`).
    var hasCloudConsent: Bool
    /// The Keychain with the setup's unsaved key laid over it for one call (design-2 §7.3).
    let transientSecrets: TransientSecretStore
    /// The calls of the setup and the editor (design-2 §7.4), reading keys from
    /// `transientSecrets`.
    let oneOffClient: any OneOffCloudCalling
    #if DEBUG
        /// Requests the one-off client has handed to the network (`oneOffRequestsSent`).
        var oneOffSent = 0
        /// `-NHVoiceListStub`: answers every one-off call (`installOneOffStub`).
        var oneOffStub: OneOffStub?
    #endif
    /// The reader's positions on their way to the database (`saveReadingPosition`).
    let readingPositions: ReadingPositionWriter
    /// The observations of launch step 6; they end with the object.
    var observers: [Task<Void, Never>] = []
    /// The latest run of the restyle of books imported before the book's own formatting was
    /// kept (`restyleBooksInBackground`, decision 70), under way or ended; it ends with the
    /// object.
    var restyle: Task<BookLibrary.RestyleSummary, Never>?
    /// Where that restyle stands this launch.
    var restyleState = RestyleState.notAsked
    /// Runs of the restyle started this launch: tells a run's end from an older one's.
    var restyleRuns = 0
    /// The scene is in the background, as the last `handle(_:)` said: the restyle waits.
    var isInBackground = false
    /// Every listening setting as last read: one observation of the rows (launch step 6)
    /// for every reader of `settings()`.
    let settingsValues = StreamBroadcaster<ListeningSettingsValues>(replay: .latest, buffering: .newest)
    /// The settings as last read or saved here: what a save (`update`) changes one member of.
    var latestSettings: ListeningSettingsValues
    /// Every book's reading and listening positions, newest first, as last read: one
    /// observation of both kinds in one read (launch step 6, decision 68) for every reader
    /// (`positions()`, `latestActivity()`, the resume reserve), not one per reader; the
    /// listening position is saved at every sentence. A Stop's delete and write reach every
    /// reader as one value.
    let positionRows = StreamBroadcaster<PositionRows>(replay: .latest, buffering: .newest)
    /// Downloads for offline listening (design-3 §4–§7): the state machine, the queue, the
    /// background task and the notifications.
    let downloadRunner: DownloadRunner
    /// The runner's way back to the facade (its hooks), set once the facade exists.
    let downloadLink: FacadeLink

    init(
        environment: Environment, database: StorageDatabase, audioStore: AudioStore, library: BookLibrary,
        scheduler: SynthesisScheduler, coordinator: PlaybackCoordinator, leftoverEnding: Task<LeftoverReport, Never>,
        fonts: FontLibrary, fontRegistration: Task<Void, Never>, themeImages: ThemeImageStore,
        storedConfigs: [StoredCloudConfig], settings: ListeningSettingsValues, rules: [ReplacementRule],
        hasCloudConsent: Bool, downloads: [StoredDownload]?
    ) {
        self.environment = environment
        let link = FacadeLink()
        downloadLink = link
        downloadRunner = DownloadRunner(
            DownloadRunner.Dependencies(
                store: database.downloads, scheduler: scheduler, audioStore: audioStore,
                continuedProcessing: environment.continuedProcessing, backgroundTasks: environment.backgroundTasks,
                notifier: environment.notifier, stopFlag: environment.stopFlag, clock: environment.clock,
                hooks: Self.downloadHooks(link)),
            rows: downloads, notificationsOn: settings.downloadNotifications)
        self.fonts = fonts
        self.fontRegistration = fontRegistration
        self.themeImages = themeImages
        storage = StorageWatch(diagnostics: database.diagnostics)
        self.database = database
        self.audioStore = audioStore
        self.library = library
        self.scheduler = scheduler
        self.coordinator = coordinator
        self.leftoverEnding = leftoverEnding
        self.storedConfigs = storedConfigs
        self.hasCloudConsent = hasCloudConsent
        let transientSecrets = TransientSecretStore(over: environment.secrets)
        self.transientSecrets = transientSecrets
        oneOffClient = environment.makeOneOffClient?(transientSecrets)
            ?? AzureOneOffCalls(AzureOneOffClient(secrets: transientSecrets))
        pushedConfigs = Self.schedulerConfigs(storedConfigs, hasCloudConsent: hasCloudConsent)
        pushedSettings = settings
        latestSettings = settings
        let preferences = settings.preferences(configs: storedConfigs)
        pushedPreferences = preferences
        appliedSpeeds = AppliedSpeeds(settled: preferences.speeds)
        pushedRules = rules
        readingPositions = ReadingPositionWriter(
            store: StorageReadingPositions(books: database.books, positions: database.positions),
            diagnostics: database.diagnostics)
        link.services = self
    }

    isolated deinit {
        for observer in observers { observer.cancel() }
        restyle?.cancel()
        let runner = downloadRunner
        Task { await runner.stop() }
    }
}
