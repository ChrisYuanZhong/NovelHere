import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl
import TTSPlanning

/// Where the reader showing a book would start its own Play while the book has no listening
/// position (decision 118: the sentence on the follow line of the scrolling text, the first
/// that starts on the page in the pages), asked by the coordinator at every play of that book
/// and wherever the book sits (`PlaybackCoordinator.setReaderPlayStart`). `stoppedAt` is the
/// start of the sentence the app's Stop being carried out stopped at (nil otherwise), which
/// the reader keeps for its next Play. Nil when the reader cannot say yet (no text shown): the
/// coordinator then uses the reader's place (`setReadingPlace`). It runs inside the
/// coordinator's gate, so it must never call a coordinator command. Both positions are in the
/// book's STORED text (decision 121): the reader converts with the map of the chapter it shows.
public typealias ReaderPlayStartProvider = @MainActor @Sendable (_ stoppedAt: TextPosition?) async -> TextPosition?

/// The single entry point for every playback command (PLAN 6.12): the app's buttons, the
/// remote commands, App Intents (PLAN 8: they call this and nothing else). It turns stored
/// and arriving pieces into render items, follows the renderer to highlight and persist the
/// current sentence, waits for the network and hands off to the on-device voice and back
/// (PLAN 6.7), and runs the pause/resume lifecycle of PLAN 7.
///
/// One per process, on the main actor, made by the `Listening` facade at launch (not in a
/// view, so it exists on a background launch). Its timers run on the injected
/// `ListeningClock`.
///
/// **Assembling audio** (PLAN 6.4, 6.9, 6.11). For the sentences from the playhead on, in
/// listening order (`BookOutline.chapterToListen(after:skippingFrontMatter:)`), the source
/// of each is `ChapterAudio.source(forSentence:)` of the scheduler's latest `ChapterAudio`:
/// - stored or arriving cloud audio: one `RenderItem` per run of sentences one piece
///   serves (`CoverageMap.Location.runLength`), its source an `MP3PCMSource` over
///   `PieceAudioSource.bytes(for:)` (arriving: `ArrivingPiece.bytes`) started at the entry
///   sentence's offset. Audio is entered at a detected silence
///   (`StoredPiece.SentenceOffset.isEntryPoint`, the piece start always qualifies) and, in a
///   stored piece on a fresh start (a seek, a tap, a step, a resume of an item cut off) or
///   after a fallback's audio, at the aligner's estimate where no unit would otherwise last
///   more than two sentences (`PieceLayout.boundedUnits`, decision 81), with
///   `JoinPolicy.entryFadeInSeconds` of fade-in. After a hand-off or the on-device voice it
///   is entered only at the piece's start or a detected silence (the hand-back rule,
///   decision 83; `entry(for:after:)`). At a join of two pieces inside a paragraph
///   the lead of the later one, and after a sentence without sentence-final punctuation
///   the trailing padding of the earlier one, are trimmed to `JoinPolicy`'s figures
///   (`PieceRecord.speechStart`, `.speechEnd`);
/// - the chapter title (`PreparedChapter.titleSentences`, when spoken) is followed by
///   `JoinPolicy.titlePauseSeconds` of silence, an item of its own;
/// - `localOnly`, and `missing` once the grace has run out (or at once while the cloud
///   can't play, decision 84): the on-device voice, one sentence per item, rendered ahead
///   in memory but at most one queued in the renderer (PLAN 6.7 hand-off step 2),
///   gain-matched to the last cloud piece played, or before any, to the cloud voice's
///   stored piece nearest to it (`SpeechLevelMeter.gain(from:to:)` with
///   `PieceRecord.speechLevelDBFS`), and, when it ends with sentence-final punctuation,
///   followed by a fixed gap (`JoinPolicy.localSentenceGapSeconds`);
/// - `skipped`: nothing.
/// At most `JoinPolicy.itemsQueuedAhead` items are queued beyond the one playing.
///
/// **Following the renderer.** `AudioRenderer.position()` is read when the next sentence
/// boundary is due by the item's offsets (a timer on the clock, re-armed at every boundary
/// and change of the playing item's offsets; no faster polling), and on every renderer
/// event. The renderer always plays at 1x: the speed is a synthesis setting (design-2
/// §1.7), so audio seconds are listening seconds. The item and sample give the sentence:
/// stored offsets, or `ArrivingPiece.provisionalOffsets` while the response arrives. In a
/// stored piece, sentences with no detected silence between them are one skip and
/// highlight unit (PLAN 6.4 rule 3): the playhead is the unit's first sentence and seeks
/// land on unit starts (forward ones on the next unit's). At every boundary: publish the
/// highlight, tell the scheduler (`update`), and hand the position to the position writer,
/// a task that is never canceled and writes the latest position of each book through
/// `ListeningPositionStore`. When an item starts, its pieces are marked played
/// (`PieceAudioSource.markPlayed`).
///
/// **Waiting and the on-device voice** (PLAN 6.7 "When the buffer does run out"). The next
/// sentence `missing` with nothing queued: `PlayState.waitingForNetwork`, the demand says
/// `.waitingForNetwork(since:)`, and `LocalFallbackPolicy.decision` with the wait that
/// applies (a command's until its first audio, else the buffer's: decision 84) decides when
/// the on-device voice speaks (at once for `localOnly`, for `CloudOutlook.unavailable`, and
/// while the cloud can't play, unless the wait is "never") and when the pause path runs
/// (60 s of silence with "never" or a wait of a minute or more). While the on-device voice speaks the demand carries its
/// `LocalVoicePlayhead`, sent again every second so its time left stays current; playback
/// switches back at the first sentence boundary whose sentence is stored or arriving cloud
/// audio at the piece's start or a detected silence (hand-off steps 3 and 4, the hand-back
/// rule).
///
/// **Serialized work.** Commands, renderer and scheduler events, due timers and finished
/// on-device renders enter one at a time through a gate (`CommandGate`) and keep it across
/// their awaits, so nothing resumes into state another one changed halfway. Commands run
/// under a cancellation shield (`shielded`): a caller's cancellation never cuts one short,
/// so a storage read inside it does not fail for it. The two kinds of work that resume
/// outside the gate check that they still count: an on-device render is canceled with the
/// queue it was made for (a seek, a reset, a hand-off) and its result is then dropped; a
/// timer that woke for a deadline since re-armed does nothing.
///
/// **Invariants** (each has a test):
/// - Every command returns after the renderer and the session reflect it; none traps; the
///   caller's cancellation does not reach it.
/// - An open that fails changes nothing: the book that was open plays on.
/// - The position written is always a sentence start the listener has reached; the last
///   write of a pause or stop is the sentence playing at that moment.
/// - No item is played twice after a seek, an engine reset or a hand-off (`stop()` before
///   enqueueing again; ids of removed items are forgotten).
/// - The session is deactivated only by `stop()`, `stopListening` and `closeBook()`, and by
///   `releaseSessionAfterSample()` while no book holds it; Now
///   Playing is cleared only by the first three and by an open of a book with no listening position
///   (decision 68: such a book shows none).
/// - A book with no listening position (never listened to, or stopped in the app) writes
///   none until a play's audio starts or the playhead is moved (decision 68).
/// - Opening the app never starts audio: `open` leaves playback paused.
@MainActor
public final class PlaybackCoordinator {
    /// Everything the coordinator is built from, injected so tests run it against a
    /// scripted renderer, a scripted scheduler, fake app adapters and a manual clock.
    public struct Dependencies: Sendable {
        public var scheduler: any SynthesisScheduling
        public var bookText: any BookTextSource
        public var pieces: any PieceAudioSource
        public var renderer: any AudioRenderer
        public var localVoices: any LocalVoiceProvider
        public var positions: any ListeningPositionStore
        public var session: any AudioSessionControlling
        public var nowPlaying: any NowPlayingPublishing
        public var remoteCommands: any RemoteCommandConfiguring
        public var backgroundTasks: any BackgroundTaskRunning
        public var diagnostics: any DiagnosticsSink
        public var clock: any ListeningClock

        public init(
            scheduler: any SynthesisScheduling, bookText: any BookTextSource, pieces: any PieceAudioSource,
            renderer: any AudioRenderer, localVoices: any LocalVoiceProvider, positions: any ListeningPositionStore,
            session: any AudioSessionControlling, nowPlaying: any NowPlayingPublishing,
            remoteCommands: any RemoteCommandConfiguring, backgroundTasks: any BackgroundTaskRunning,
            diagnostics: any DiagnosticsSink, clock: any ListeningClock
        ) {
            self.scheduler = scheduler
            self.bookText = bookText
            self.pieces = pieces
            self.renderer = renderer
            self.localVoices = localVoices
            self.positions = positions
            self.session = session
            self.nowPlaying = nowPlaying
            self.remoteCommands = remoteCommands
            self.backgroundTasks = backgroundTasks
            self.diagnostics = diagnostics
            self.clock = clock
        }
    }

    let dependencies: Dependencies
    var preferences: ListeningPreferences

    // MARK: State. Changed only by work inside `gate`, with these exceptions, each changed
    // on the main actor at the moment it is given, whatever holds the gate then:
    // `listenerCommands` (a command counts from when it is given, `waitedForByTheListener`),
    // `playsGiven`, `playsOfBooksGiven`, `pausesGiven` and `takeovers` (counted when a command
    // is given, `command`),
    // the sign of `readUnderWay` (started for a command given while the read is under way)
    // and the end of a read that is only for the reader (`setReaderBook`) or for nobody
    // (after its grace, `readChapter`), and what the reader hands in (`readingPlace`, `readerBookID`, `readerPlayStart`).

    let gate = CommandGate()
    /// How long a chapter read inside the gate lasts before it gives way to a command
    /// (`readChapter`): as long as the reader waits before it says that replacements are
    /// being applied.
    var chapterReadGrace = Duration.seconds(1)
    /// How long a chapter read lasts before the snapshot says that a command waits for it
    /// (`ChapterWait`): a chapter comes in milliseconds unless its replacements take long,
    /// and one that does is not worth a word on the screen.
    var chapterWaitShownAfter = Duration.milliseconds(200)
    /// How long it lasts before the snapshot says the wait is a long one
    /// (`ChapterWait.isLong`): as long as the reader waits before it says that replacements
    /// are being applied.
    var chapterWaitLongAfter = Duration.seconds(1)
    /// The chapter the listener waits for, as the snapshot says it.
    var chapterWait: ChapterWait?
    /// The commands of the listener that lead to something heard or to another place (an
    /// open, a play, a seek, a track step; `command`, `handle`) given and not yet carried
    /// out, counted from the moment they are given and not from their turn at the gate: the
    /// listener waits for every chapter of the command's book read until then
    /// (`listenerWaits(forBook:)`), also for one that work ahead of the command reads. Each
    /// is the book it is about: the book an open names, nil for the book that is open when
    /// the chapter is read (a play, a seek, a track step).
    var listenerCommands: [String?] = []
    /// The commands taken out of `listenerCommands` before their work returned
    /// (`endListenerCommand`), until it does.
    var listenerCommandsEnded: [String?] = []
    /// The plays given and not yet carried out (`play`, a toggle that plays, the lock
    /// screen's): a play given meanwhile joins the wait of the one before it instead of
    /// taking its place (`command(joining:)`). While one waits for a chapter whose sign
    /// shows, the snapshot says so (`NowPlayingSnapshot.isPlayWaiting`), and the app's play
    /// buttons offer Pause.
    var playsGiven = 0
    /// The books of those among `playsGiven` that name their book and open it first if it
    /// is not open (`play(bookID:at:)`): the chapter such a play waits for may be of a book
    /// that is not the open one yet.
    var playsOfBooksGiven: [String] = []
    /// The Pauses given (the app's, Siri's, the lock screen's) that wait for their turn. A
    /// play that is being carried out meanwhile gives way to them before it starts the
    /// audio (`giveWayToPause`): work enters the gate in the order it is given, so they were
    /// given after it.
    var pausesGiven = 0
    /// How long playback loads or waits for the network before the snapshot says so in
    /// words (`NowPlayingSnapshot.isWaitWorded`). A design choice, as the delay of a
    /// spinner is: a second, after which the reader too says what it waits for
    /// (`chapterWaitLongAfter`). A play or a jump whose audio comes at its usual pace is
    /// heard before that, and a word that came and went with it would only flash.
    var waitWordShownAfter = Duration.seconds(1)
    /// Says the wait under way in words once it has lasted `waitWordShownAfter`; nil while
    /// playback neither loads nor waits.
    var waitWord: Task<Void, Never>?
    /// It has.
    var isWaitWorded = false
    /// Raised with every command of the listener's that takes the place of what waits
    /// (`CommandGate.Urgency.listenerCommand`): a play that joined a wait knows by it that
    /// a later command ended that wait (`command(joining:)`).
    var takeovers: UInt64 = 0
    /// The last chapter read gave way to a command of the listener's given after the work
    /// that waited for it (`readChapter`): the command whose read it was ends with
    /// `PlaybackError.gaveWay`, and nothing sets `lastError` for it (`gaveWayToListener`).
    var lastReadGaveWayToListener = false
    /// The chapter read that work inside the gate waits for now, with the task that
    /// publishes its wait once it has one (`readChapter`, `showWaitForReadUnderWay`).
    var readUnderWay: ChapterReadUnderWay?
    /// What the screens were last shown of the playhead's chapter, for as long as the
    /// playhead stays there and the chapter is not held (`ShownPlace`).
    var shownPlace: ShownPlace?
    /// The books a chapter of which did not come the last time work of playback waited for
    /// it (`ChapterReadWaiter.work`: the read gave way to a command), under the rules still
    /// in effect: until a chapter of the book comes or its rules change, nothing reads one
    /// that nobody waits to hear anything from (`placeUnheard`, the sleep timer's look
    /// ahead). It is what tells a rule that does not end from a chapter that is merely not
    /// held, without a time limit of the coordinator's own. Not a read that was only for
    /// the reader showing the book (`.reader`: the next rest, or the reader closing, ends
    /// such a read of a chapter that is merely slow, and the place must go on following
    /// the reader), nor one for nobody (`.nobody`, let go after its grace).
    var booksHeldUp: Set<String> = []
    let positionWriter: PositionWriter
    let snapshotBroadcaster = StreamBroadcaster<NowPlayingSnapshot>(replay: .latest, buffering: .newest)
    var currentSnapshot = NowPlayingSnapshot.idle
    var lifecycle = LifecycleMachine()
    var book: BookSession?
    /// The sentence playback is in, or will start at: in a stored piece, the first sentence
    /// of the skip and highlight unit playing (PLAN 6.4 rule 3).
    var playhead = SentencePosition(chapterIndex: 0, sentenceIndex: 0)
    /// The last sentence of that unit, in the playhead's chapter (the playhead's own index
    /// for a unit of one sentence).
    var unitLastSentence = 0
    /// Audio seconds at 1x of the playhead's unit already heard, at the last reading.
    var playedSecondsInSentence: TimeInterval = 0
    var assembly = AssemblyCursor()
    /// Items handed to the renderer and not yet ended, in play order.
    var queue: [QueuedItem] = []
    /// Why the last `fillQueue` stopped.
    var fillOutcome = FillOutcome.notPlaying
    var speech = LocalSpeechState()
    /// The on-device voice speaks what the cloud has not delivered, until the first sentence
    /// cloud audio can be entered at (PLAN 6.7 hand-off). A command of the listener with
    /// nothing to resume (a Play after the queue was let go, any move) ends it: the cloud
    /// voice gets the command's wait again (decision 84).
    var isHandedOff = false
    /// The buffer ran out, or a command left nothing to play: since when (listening clock).
    var waitingSince: TimeInterval?
    /// A command of the listener moved or restarted playback and none of its audio has been
    /// heard yet (cloud or on-device; a title pause is not audio): a wait now is the
    /// command's (`ListeningPreferences.playStartGrace`, When You Play or Jump), any other
    /// the buffer's (`localVoiceGrace`), decision 84. Set by a Play (`resumeAudio(isPlay:)`,
    /// false when it resumes an item cut off by the pause: heard at once), by every move of
    /// the playhead (`move`: a seek, Play from Here, a step, a chapter jump, Previous / Next)
    /// and by a change of speed or voice (`restartAtCurrentSentence`); cleared only by the
    /// first audio heard (`itemStarted`). Playing on (the next chapter, a stall, a resume at
    /// an interruption's end) never sets it.
    var commandAwaitsFirstAudio = false
    /// An item stalled for want of samples: since when.
    var stallSince: TimeInterval?
    var link = LinkStatus.initial
    var buffer = BufferLevel.empty
    var voicePreference = VoicePreference.automatic
    /// `ListeningDemand.voiceSwitch`: raised with every change of `voicePreference`.
    var voiceSwitch: UInt64 = 0
    var seekGeneration: UInt64 = 0
    var previousSentenceRequested = false
    var stayed = StayedTime()
    var sleepTimer: SleepTimer?
    var fade: Fade?
    var hasEnded = false
    /// The stored place of the playhead when a change of the book's text replacements could
    /// not put it back on exactly (decision 121, `HeldTextAnchor`); read through
    /// `textAnchor`, which lets it count only while the playhead is the one it stands for.
    var heldTextAnchor: HeldTextAnchor?
    /// The book whose listening is the active listening progress (decision 91,
    /// `PlaybackCoordinator+ActiveProgress`): the open book, or none; another book only after
    /// a launch that could not open it, or an open of another book whose play failed.
    var activeBookID: String?
    /// The reader's reading progress, and in which book (`setReadingPlace`): where it last
    /// came to rest (its top line, or the place it keeps), what Stop and the end write as the
    /// reading progress while it shows the book, and where a book with no listening position
    /// sits and plays when the reader gives no start of its own (`readerPlayStart`).
    var readingPlace: (bookID: String, position: TextPosition)?
    /// The book the reader shows, nil while it is closed (`setReaderBook`).
    public private(set) var readerBookID: String?
    /// Where the reader showing a book would start its own Play (`setReaderPlayStart`,
    /// decision 118), and for which book.
    var readerPlayStart: (bookID: String, start: ReaderPlayStartProvider)?
    var lastError: PlaybackError?
    /// The level the on-device voice is gain-matched to: the last cloud piece heard, or
    /// before one is, a stored piece of the cloud voice near the on-device sentence.
    var lastCloudLevel: CloudLevel?
    /// Which voice was last audible, for the diagnostics of a hand-off.
    var lastAudibleWasLocal = false

    // MARK: Timers and tasks

    /// The playing item's next sentence boundary, or the next lyric line's start if that
    /// comes first (`follow`).
    var boundaryDeadline: TimeInterval?
    /// When the demand is sent again to tell the scheduler the time stayed (see
    /// `stayRampRefreshSeconds`).
    var stayRefreshDeadline: TimeInterval?
    var graceDeadline: TimeInterval?
    var keepReadyDeadline: TimeInterval?
    var timerTask: Task<Void, Never>?
    var armedDeadline: TimeInterval?
    /// Raised at every re-arm: a timer that woke for an older deadline does nothing.
    var timerGeneration: UInt64 = 0
    /// Work started outside the gate that comes back through it (the renderer's prepare,
    /// on-device renders, the voice list), kept for `settle`, the tests' seam.
    var trackedWork: [UInt64: Task<Void, Never>] = [:]
    var lastTrackedID: UInt64 = 0
    var hasStarted = false

    // MARK: App adapters

    var heldBackgroundTask: BackgroundTaskID?
    /// When the interruption under way began, if playback was playing then (listening clock).
    var interruptedSince: TimeInterval?
    /// A resume or a play the system refused with `'!pla'`, being tried again.
    var activationRetry: ActivationRetry?
    /// The background task `activationRetry` holds while it lasts (apart from the pause's,
    /// `heldBackgroundTask`); nil when the system granted none.
    var activationRetryTask: BackgroundTaskID?
    /// The last `ActivationRetry.token` given out.
    var activationRetryTokens: UInt64 = 0
    /// A play the system refused whose retries the interruption under way ended: reported
    /// failed if playback does not start when it ends (`ActivationRetry`).
    var interruptedPlay: InterruptedPlay?
    /// Which try the next session activation is, for the diagnostics log: 0 the first, n the
    /// n-th retry.
    var activationAttempt = 0
    /// The session plays together with other apps' (Play with Other Apps, `SessionSharing`),
    /// as last activated.
    var isMixing = false
    /// Updated only while active. An interruption may already have changed the route.
    var wasPlayingOnSpeaker = false
    /// Retained after the check finishes, for the system's later resumption notification.
    var mayResumeOnSpeaker = false
    /// Playback another app interrupted, about to go on together with it.
    var rejoin: Rejoin?
    /// The background task `rejoin` holds while it lasts; nil when the system granted none.
    var rejoinTask: BackgroundTaskID?
    /// The last `Rejoin.token` given out.
    var rejoinTokens: UInt64 = 0
    /// When a book that mixes takes the output for itself, unless another app is heard then.
    var claimDeadline: TimeInterval?
    /// An existing item gets no second started event. Confirm that its samples advance.
    var positionBeforeResume: RenderPosition?
    var isInBackground = false
    /// The app went quiet in the background: the next event is the first after a suspension.
    var mayHaveBeenSuspended = false
    var showsNowPlaying = false
    var publishedNowPlaying: NowPlayingInfo?
    var lastDemand: ListeningDemand?

    // MARK: Speed, restarts and the startup trace (design-2 §2.3, §2.4; requests-6 §3.3)

    /// The request ramp the demand carries (`ListeningDemand.ramp`): set by a play, a seek,
    /// a hand-off and a restart; cleared by an open, a stop, and when its chapter is left.
    var ramp: Ramp?
    /// The facade's config revision this coordinator has heard of last (design-2 §8.3).
    var configRevision: UInt64 = 0
    /// The last restart of the current sentence (requests-6 decision 50): another one for
    /// the same sentence and the same audio settings, with nothing moved since, restarts
    /// nothing (the demand still goes out when it changed).
    var lastRestart: RestartMark?
    /// A voice switch the listener asked for whose effect the scheduler has not shown yet
    /// (requests-6 §3.3): decided at the next `.link` that names another voice, or dropped
    /// at its deadline.
    var pendingVoiceChange: PendingVoiceChange?
    /// The on-device voice was chosen or given up while paused: the next play starts the
    /// paused sentence again with the voice now chosen (a cloud switch is compared by
    /// fingerprint instead, `queueHoldsStaleAudio`).
    var onDeviceChoiceChangedWhilePaused = false
    /// The startup trace open now, if any, and when it gives up.
    var trace: OpenTrace?
    var traceDeadline: TimeInterval?
    /// The last trace id given out: the first is the launch's wall-clock milliseconds, so
    /// the ids of two launches in one log do not meet.
    var lastTraceID = UInt64(max(Date().timeIntervalSince1970 * 1_000, 0))
    #if DEBUG
    /// `-NHFakeActiveVoice`: what `speedSupport` says instead of the voice's own.
    var speedSupportOverride: SpeedSupport?
    #endif

    // MARK: Play First (requests-6 decision 51; design-3 §7.3, §7.4, §8.9)

    /// The notice after a change, while it shows; `noticeDeadline` clears it.
    var notice: SourceNotice?
    var noticeDeadline: TimeInterval?
    /// The notice whose time ran out while what it says is still true (`expireNotice`).
    var expiredNoticeID: UInt64?
    var lastNoticeID: UInt64 = 0
    /// `cloudCanPlay` as last seen: when it flips, what is queued is chosen again by Play
    /// First (a wait goes on to a fallback below Current at once, with no grace).
    var lastCloudCanPlay = false
    /// Whether playback keeps the process running, for the download runner.
    let keepAliveBroadcaster = StreamBroadcaster<PlaybackKeepAlive>(replay: .latest, buffering: .newest)
    var publishedKeepAlive = PlaybackKeepAlive.none

    public init(_ dependencies: Dependencies, preferences: ListeningPreferences = ListeningPreferences()) {
        self.dependencies = dependencies
        self.preferences = preferences
        positionWriter = PositionWriter(store: dependencies.positions, diagnostics: dependencies.diagnostics)
        snapshotBroadcaster.yield(currentSnapshot)
        keepAliveBroadcaster.yield(publishedKeepAlive)
    }

    /// Subscribes to the renderer's and the scheduler's events, configures the remote
    /// commands and starts preparing the renderer (returning before the graph is built).
    /// Call once at launch.
    public func start() async {
        await shielded { await self.performStart() }
    }

    // MARK: - Observation

    /// The latest snapshot, for a reader on the main actor.
    public var snapshot: NowPlayingSnapshot {
        currentSnapshot
    }

    /// Every snapshot from now on, the current one first (`StreamBroadcaster`, newest only).
    public func snapshots() -> AsyncStream<NowPlayingSnapshot> {
        snapshotBroadcaster.subscribe()
    }

    /// Every snapshot from now on in order, the current one first, none merged away: the
    /// tests' seam for what the screens were shown in between (`snapshots()` keeps only the
    /// newest for a reader that is behind).
    func everySnapshot() -> AsyncStream<NowPlayingSnapshot> {
        snapshotBroadcaster.subscribe(buffering: .unbounded)
    }

    /// Whether playback keeps the process running now (design-3 §5.2).
    public var keepAlive: PlaybackKeepAlive {
        publishedKeepAlive
    }

    /// `keepAlive` now and at every change (newest only): the download runner stops a
    /// download in the background at the pause-grace end, a change from `.pauseGrace` to
    /// `.none`.
    public func keepAliveChanges() -> AsyncStream<PlaybackKeepAlive> {
        keepAliveBroadcaster.subscribe()
    }

    // MARK: - Commands

    /// Opens a book paused at `start` (PLAN 7: opening never autoplays). Replaces the book
    /// that was open, after saving its position.
    public func open(bookID: String, at start: OpenPosition = .resume) async throws(PlaybackError) {
        try await command(about: bookID) { () async throws(PlaybackError) in
            try await self.performOpen(bookID: bookID, at: start)
        }
    }

    /// Where the reader is in a book: its reading progress (requests-5 decision 38,
    /// decision 68), the top line it came to rest at (or the place it keeps), never where its
    /// Play would start. While that book is open with no listening position
    /// (`NowPlayingSnapshot.hasListeningPosition`) and the reader gives no start of its own
    /// (`setReaderPlayStart`, decision 118), every play starts at the sentence that holds it
    /// rather than at the book's start, and the open book sits there (`placeAtReadingPlace`);
    /// once the book has one, the place is not used, so reading elsewhere never moves where
    /// listening resumes (decision 39). The players' Stop over the reader and the end write
    /// it as the reading progress (`readingPlace(of:)`). Kept until the next place; a place in
    /// another book is not used. Nothing is read or bought for it.
    ///
    /// `position` is in the book's STORED text (decision 121: every position that crosses
    /// into or out of the coordinator is): the reader converts its place with the map of the
    /// chapter it displays, so the place stays right when the text replacements change.
    public func setReadingPlace(_ position: TextPosition, bookID: String) {
        readingPlace = (bookID, position)
    }

    /// The reader showing `bookID` hands in where its own Play would start (decision 118):
    /// while that book is open with no listening position (never listened to, stopped, or
    /// ended) and the reader shows it (`setReaderBook`), every play of it starts there (the
    /// players, Siri, Play Book, the Continue actions, the reader's own), asked at the play in
    /// the gate, and the open book sits there (`placeAtReadingPlace`, and after the app's
    /// Stop). Dropped when the reader shows another book or closes; nil removes it. Taken
    /// only for the book the reader shows now: a reader that is going cannot replace its
    /// successor's.
    public func setReaderPlayStart(_ start: ReaderPlayStartProvider?, bookID: String) {
        guard bookID == readerBookID else { return }
        readerPlayStart = start.map { (bookID, $0) }
    }

    /// The book the reader shows, nil once it closes (`AppModel.reader`). While it shows the
    /// book that ends, the end writes the reader's place as the reading progress, as the
    /// players' Stop over the reader does (decision 91); with no reader on it, the reading
    /// progress written at the end replaces a place left from before the reader closed. The
    /// reader's Play start of another book goes (`setReaderPlayStart`).
    ///
    /// A chapter read under way only to put the open book where that reader's Play would
    /// start (`placeUnheard`) ends with the reader: nobody waits for it any more.
    public func setReaderBook(_ bookID: String?) {
        readerBookID = bookID
        if readerPlayStart?.bookID != bookID { readerPlayStart = nil }
        if let read = readUnderWay, read.waiter == .reader, read.bookID != bookID { read.cancel() }
    }

    /// The reader's last place in `bookID` (`setReadingPlace`), nil for another book. In the
    /// stored text, as it was handed in.
    public func readingPlace(of bookID: String) -> TextPosition? {
        guard let readingPlace, readingPlace.bookID == bookID else { return nil }
        return readingPlace.position
    }

    /// The open book with no listening position follows the reader (decision 68): when it is
    /// not audible and where a play would start (the reader's own Play start while it shows
    /// the book, decision 118, else its place) is in another sentence than the playhead, the
    /// playhead moves there, so the players show where Play will start. Nothing is written.
    /// The reader calls it at each rest, as its band settles, and at its opening and
    /// headphones; Where Am I and Get Current Sentence before they read.
    ///
    /// A read nobody waits to hear anything from gives way to it (the read of the rest
    /// before, for a place the reader has left); a read the listener waits for does not
    /// (`CommandGate.Urgency.overUnwaitedReads`): a play that waits for its chapter is not
    /// given up because the text came to rest. Such a wait has no time limit (decision
    /// 121), and the reader's button that opens the player and Siri's answers await this,
    /// so behind it this returns after the read's grace with nothing placed
    /// (`unlessListenerWaits`): the command that waits places the book itself (a play
    /// starts where the reader's would, `unheardStart`), and the next rest asks again.
    public func placeAtReadingPlace() async {
        await unlessListenerWaits {
            await self.performPlaceAtReadingPlace()
            await self.refreshOutputs()
        }
    }

    /// Stop in the app (requests-10b/10c, decision 68): when `bookID` is the open book, it
    /// stops (the renderer, the session, Now Playing and the sleep timer go) and stays open
    /// with no listening position, its playhead at the reading progress (`placeUnheard`
    /// says when that needs a chapter nobody waits for); in any case the
    /// book's listening position is deleted and its reading position written as
    /// `StopReadingPlace` decides (`readerPlace`: the reader's reading progress when a reader
    /// shows the book, in the stored text, decision 121), in one transaction. Everything is read and decided inside the gate,
    /// so a command given meanwhile runs after it. The remote stop and `stop()` keep the
    /// listening position.
    public func stopListening(bookID: String, readerPlace: TextPosition?, from place: ListeningStopPlace) async {
        await infallibleCommand(takesOver: true) {
            await self.performStopListening(bookID: bookID, readerPlace: readerPlace, from: place)
        }
    }

    /// Returns once every listening position (and Stop's clear) handed to the writer so far
    /// is written.
    public func positionsWritten() async {
        await positionWriter.flushed()
    }

    /// Stop cleared the book's listening position in this process, and nothing was saved
    /// since: a pending or failed clear is not read back from the store.
    public func isListeningCleared(bookID: String) -> Bool {
        positionWriter.latest(bookID: bookID) == .cleared
    }

    /// Plays from the playhead: activates the session, starts the renderer, checks it runs,
    /// queues audio. Returns once committed (see `PlayStart`), within 5 s. A play command
    /// for the scheduler (`.playbackCommand(startsPlayback: true)`). A book with no listening
    /// position starts where the reader showing it would start its own Play
    /// (`setReaderPlayStart`, decision 118), else at the reader's place (`setReadingPlace`),
    /// else where it sits, and has one once audio starts (decision 68): a play that fails
    /// makes none.
    ///
    /// Committed means queued: nothing here waits for audio to arrive or for an on-device
    /// render to finish, only for the session and the renderer to answer. When the system
    /// refuses to activate the session with `'!pla'`, the activation is tried again 0.5 and
    /// 1.5 s later before the failure is reported (`ActivationRetry`); during the retries of
    /// a refused resume, this play takes them over and waits for them (at most 15 s from
    /// that resume's refusal, or 3 s from this play's). A command given in the meantime, or
    /// a new interruption, ends the wait, and this play then returns as committed.
    ///
    /// - Parameter retryingRefusal: false to have a `'!pla'` refusal thrown at once rather
    ///   than waited out: an App Intent that can come to the foreground and play there
    ///   (`startingAudio`), whose 5 s deadline also covers the launch. A resume's retries
    ///   under way go on.
    ///
    /// A play given while another play is given and not yet carried out (it waits for its
    /// chapter, and the button still shows Play) joins that wait: it does not take the
    /// first one's place, which would end its read and start the wait over, and returns
    /// once the first has played (`playing`).
    ///
    /// - Throws: `.gaveWay` when it waited for a chapter and a later command of the
    ///   listener's took its place, or a Pause was given before its audio started: not a
    ///   failure, nothing to show.
    @discardableResult
    public func play(retryingRefusal: Bool = true) async throws(PlaybackError) -> PlayStart {
        let (start, pending) = try await playing {
            () async throws(PlaybackError) -> (PlayStart, PlayOutcome?) in
            (try await self.performPlay(retryingRefusal: retryingRefusal), self.pendingPlayOutcome)
        }
        guard let pending else { return start }
        return try await pending.value()
    }

    /// Plays `bookID`, opening it first at `start` when it is not the open book (or when
    /// `start` names a place: any start but `.resume`), as one command: `open` and then
    /// `play`, carried out in one piece. For a play the listener gives in a book that may
    /// not be open for listening yet (the reader's Play and Read from Here).
    ///
    /// The chapter the open reads has no time limit (decision 121), and as two commands
    /// that wait was an open's: the snapshot did not say that a play waits, so no play
    /// button offered Pause, and a second Play gave another open, which ended the first
    /// one's read and started the wait over (release review). As one command it is a play
    /// from the moment it is given: `NowPlayingSnapshot.isPlayWaiting` holds while it waits
    /// for the chapter of the book it opens, Pause ends the wait with nothing opened and
    /// nothing written, and a second play of the book joins it.
    ///
    /// - Throws: as `open` and `play`; `.gaveWay` as `play` does.
    @discardableResult
    public func play(
        bookID: String, at start: OpenPosition = .resume, retryingRefusal: Bool = true
    ) async throws(PlaybackError) -> PlayStart {
        let (playStart, pending) = try await playing(about: bookID) {
            () async throws(PlaybackError) -> (PlayStart, PlayOutcome?) in
            if self.book?.bookID != bookID || start != .resume {
                try await self.performOpen(bookID: bookID, at: start)
            }
            return (try await self.performPlay(retryingRefusal: retryingRefusal), self.pendingPlayOutcome)
        }
        guard let pending else { return playStart }
        return try await pending.value()
    }

    /// Given while a play is being carried out, it ends that play before its audio starts
    /// (`giveWayToPause`): the play ends with `.gaveWay`.
    public func pause() async {
        pauseGiven()
        await infallibleCommand(takesOver: true) {
            self.pausesGiven -= 1
            await self.performPause()
        }
    }

    /// A control can send the same target twice or be behind a change made elsewhere.
    public func setPlaying(_ desired: Bool, retryingRefusal: Bool = true) async throws(PlaybackError) {
        if desired {
            try await play(retryingRefusal: retryingRefusal)
        } else {
            // Also cancel a pending start or automatic resume.
            await pause()
        }
    }

    private func pauseGiven() {
        pausesGiven += 1
        publishPlayStarting()
    }

    /// Ends a play that is being carried out when a Pause waits behind it: the listener
    /// asked for silence meanwhile, so no audio starts, nothing is bought for it, and a book
    /// with no listening position gets none.
    func giveWayToPause() throws(PlaybackError) {
        if pausesGiven > 0 { throw .gaveWay }
    }

    /// Pauses, or plays as `play(retryingRefusal:)` does (and waits as it does for a
    /// refused activation). Given while a play waits (the play state has not changed), it
    /// is a play, and joins that wait as `play` does: a headset's button, Siri's toggle, a
    /// second tap before the wait shows. Once the wait shows, the app's own play buttons
    /// offer Pause and give `pause` (`NowPlayingSnapshot.isPlayWaiting`).
    ///
    /// While playing it is a Pause, also while the play that started the audio is still
    /// being carried out (`toggleJoinsAPlay`).
    public func togglePlayPause(retryingRefusal: Bool = true) async throws(PlaybackError) {
        let joins = toggleJoinsAPlay
        let body = { () async throws(PlaybackError) -> PlayOutcome? in
            if joins {
                _ = try await self.performPlay(retryingRefusal: retryingRefusal)
            } else {
                try await self.performToggle(retryingRefusal: retryingRefusal)
            }
            return self.pendingPlayOutcome
        }
        let pending: PlayOutcome?
        if joins || lifecycle.phase != .playing {
            pending = try await playing(body)
        } else {
            pending = try await command(endsActivationRetry: false, body)
        }
        if let pending { _ = try await pending.value() }
    }

    /// Whether a toggle given now is a play that joins the play given before it: one is
    /// given and not yet carried out, and nothing plays. Once the phase is playing, the
    /// toggle is a Pause, whatever is still under way. A play command is still inside the
    /// gate after its audio has started when it goes on to read the next chapter for the
    /// queue (`fillQueue`, the last sentences of a chapter), with no time limit (decision
    /// 121); a toggle that joined it then waited for that chapter without making the read
    /// give way, and was a play that changed nothing at its turn: the headset's press to
    /// pause was lost while the audio played on (release review).
    var toggleJoinsAPlay: Bool {
        playsGiven > 0 && lifecycle.phase != .playing
    }

    /// `command` for a play: counted while it is given and not carried out (`playsGiven`),
    /// and joining the play of the same book given before it, if one still is.
    ///
    /// `bookID`: the book a play names and opens first (`play(bookID:at:)`); nil for a
    /// play of the open book. A play that names another book than the plays given joins
    /// nobody: it takes their place, as an open of that book does.
    func playing<Value>(
        about bookID: String? = nil, _ body: () async throws(PlaybackError) -> Value
    ) async throws(PlaybackError) -> Value {
        let joins: Bool
        if let bookID {
            let playsOfTheOpenBook = playsGiven - playsOfBooksGiven.count
            joins = playsOfBooksGiven.contains(bookID) || (playsOfTheOpenBook > 0 && book?.bookID == bookID)
        } else {
            joins = playsGiven > 0
        }
        playsGiven += 1
        if let bookID { playsOfBooksGiven.append(bookID) }
        publishPlayStarting()
        defer { playGivenEnded(about: bookID) }
        return try await command(about: bookID, endsActivationRetry: false, joining: joins, body)
    }

    /// Stops playback: saves the position, stops the renderer, deactivates the session and
    /// clears Now Playing (PLAN 7: with `stopListening` and `closeBook`, the only commands
    /// that do). The book stays open and keeps its listening position: the remote stop and
    /// Audiobook Stop (only the app's Stop removes it, `stopListening`, decision 68).
    public func stop() async {
        await infallibleCommand(takesOver: true) { await self.performStop() }
    }

    /// Stops and closes the book; the coordinator is idle afterward.
    public func closeBook() async {
        await infallibleCommand(takesOver: true) { await self.performClose() }
    }

    /// A sample or a voice's preview has ended or was stopped: it activated the shared
    /// audio session, which paused the audio of another app, and that app hears that it may
    /// go on only when the session is deactivated. Does nothing while the session is the
    /// book's: heard, paused, interrupted, being retried, or about to be (a play given
    /// before this one's turn). Nobody waits for it, so it ends no play that waits for its
    /// chapter, and is left out behind one.
    public func releaseSessionAfterSample() async {
        await unlessListenerWaits {
            switch self.lifecycle.phase {
            case .idle, .stopped: break
            case .playing, .pausedReady, .pausedCold, .interrupted: return
            }
            guard self.activationRetry == nil, self.playsGiven == 0 else { return }
            await self.deactivateSession()
        }
    }

    /// The session for a sample or a voice's preview, as the book's own Play would have it:
    /// together with the other apps when Play with Other Apps says so (decision 151). The
    /// caller has paused a book that is heard.
    public func activateSessionForSample() async throws(PlaybackError) {
        let activated: Result<Void, PlaybackError> = await shielded {
            do throws(PlaybackError) {
                try await self.activateSession()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        try activated.get()
    }

    /// The active listening progress as stored (decision 91), before the launch reopens it:
    /// nothing is written.
    public func restoreActiveProgress(bookID: String?) async {
        await shielded {
            self.activeBookID = bookID
            await self.refreshOutputs()
        }
    }

    /// A book was deleted (decision 91): when its listening was the active progress, there
    /// is none. Its rows went with the book. Called once the deletion succeeded, also when
    /// the book was not open (`.bookRemoved` reaches only an open book's coordinator late).
    public func forgetActiveProgress(bookID: String) async {
        await shielded {
            self.endActiveProgress(of: bookID)
            await self.refreshOutputs()
        }
    }

    /// Seeks by a unit (PLAN 6.11, 8 `Seek` / `Navigate`): `SeekUnits` at the current speed,
    /// landing on a sentence start; `.sentence` backward 1 also asks for back-fill
    /// (`ListeningDemand.previousSentenceRequested`). Keeps playing if it was.
    public func seek(_ request: SeekRequest) async throws(PlaybackError) {
        try await command { () async throws(PlaybackError) in try await self.performSeek(request) }
    }

    /// Seeks to the sentence that holds a place in the text ("从这里朗读"). `position` is in
    /// the STORED text (decision 121): the reader converts the place tapped with the map of
    /// the chapter it displays; the coordinator finds the sentence by
    /// `PreparedChapter.sentenceIndex(containingStored:)`.
    public func seek(to position: TextPosition) async throws(PlaybackError) {
        try await command { () async throws(PlaybackError) in try await self.performSeek(to: position) }
    }

    /// Previous / Next (PLAN 6.9; the lock screen, CarPlay, headphones and a steering wheel):
    /// the buttons' Go Back / Go Forward step (`StepSettings.skip`, requests-9).
    public func nextTrack() async throws(PlaybackError) {
        try await command { () async throws(PlaybackError) in try await self.performTrack(forward: true) }
    }

    public func previousTrack() async throws(PlaybackError) {
        try await command { () async throws(PlaybackError) in try await self.performTrack(forward: false) }
    }

    /// Commits a speed for one voice (requests-6 decisions 49, 50): the release of the speed
    /// slider (`voice`: the voice it opened on), a remote `changePlaybackRate`, Siri and the
    /// DEBUG `-NHSetRateAfter` (`voice` nil: the current voice, `NowPlayingSnapshot.speedVoice`).
    /// When it is the voice playing, playback stops at once and the current sentence starts
    /// again from its beginning at the new speed, with the ladder 20 characters × the speed,
    /// then the voice's first request size after 3 s heard, then the grow-with-time ramp
    /// (decision 85); audio already stored at the new
    /// speed plays instead of being bought (going back to an earlier speed reuses its
    /// buffer). Nothing is deleted. Paused, the next play starts the paused sentence again;
    /// another voice's speed changes only what that voice is asked at, and posts no notice.
    public func setRate(_ rate: Double, for voice: SpeedVoice? = nil) async {
        await infallibleCommand {
            let before = self.noticeContext()
            let isCurrentVoice = (voice ?? self.speedVoice) == self.speedVoice
            if await self.performSetRate(rate, for: voice), isCurrentVoice {
                self.noticeAfterChange(.speed, before: before)
            }
        }
    }

    /// An audio-affecting change made outside the player (design-2 §8.3): the facade calls
    /// it after it wrote an edited voice and pushed the configs with the same revision.
    /// When the edited voice is the voice playing (by fingerprint, requests-6 decision 52),
    /// the current sentence starts again with the new settings, as a speed commit does;
    /// paused on it, the next play does; otherwise only the revision is noted. Either way
    /// the demand carries the revision.
    public func retune(_ reason: RetuneReason) async {
        await infallibleCommand {
            let before = self.noticeContext()
            if await self.performRetune(reason) {
                self.noticeAfterChange(.voice, before: before)
            }
        }
    }

    /// The pieces of stored audio playback has queued now (requests-6 decision 50: the
    /// clear question never removes them).
    public var queuedPieceIDs: Set<UUID> {
        Set(queue.compactMap { $0.cloudRun?.pieceID })
    }

    /// Starts, replaces or (nil) cancels the sleep timer. When the minutes run out: fade out
    /// over `JoinPolicy.fadeOutSeconds`, then pause (the lifecycle's pause path); at the
    /// chapter end it names: pause. With `ListeningPreferences.sleepTimerCountsListeningOnly`
    /// the minutes count down only while audio plays out (decision 119): set while nothing
    /// is heard, they wait at their full length for the first audio.
    public func setSleepTimer(_ setting: SleepTimerSetting?) async {
        await infallibleCommand { await self.performSetSleepTimer(setting) }
    }

    /// Count Only Listening Time as the coordinator follows it now (decision 119): Siri's
    /// reply to a minutes timer then says they are minutes of listening.
    public var sleepTimerCountsListeningOnly: Bool {
        preferences.sleepTimerCountsListeningOnly
    }

    #if DEBUG
    /// `-NHFakeActiveVoice` (DEBUG): `speedSupport` says `support` whatever voice plays;
    /// nil goes back to the voice's own. Published at once.
    public func overrideSpeedSupport(_ support: SpeedSupport?) async {
        await shielded {
            self.speedSupportOverride = support
            self.publishSnapshot()
        }
    }
    #endif

    /// PLAN 8 `SwitchVoice`: passed on to the scheduler in the demand.
    public func setVoicePreference(_ preference: VoicePreference) async {
        await infallibleCommand { await self.performSetVoicePreference(preference) }
    }

    /// New settings; take effect at the next sentence. A new speed of the voice playing is
    /// committed as by `setRate`.
    public func apply(_ preferences: ListeningPreferences) async {
        await shielded {
            await self.performApply(preferences)
            await self.refreshOutputs()
        }
    }

    /// A system event or remote command from the app (PLAN 7).
    public func handle(_ event: SystemEvent) async {
        // A play or a step from the lock screen is waited for as the app's own is
        // (`command`); Pause, Stop and a speed read nothing the listener waits for. A
        // command that will be ignored (`RemoteGate`) takes nobody's place (`handleIgnored`).
        var isWaitedFor = false
        var urgency = event.overtakesChapterReads ? CommandGate.Urgency.urgent : .none
        // A play (or a toggle that plays) given while a play waits joins it, as the app's
        // own does (`play`, `togglePlayPause`).
        var playJoins: Bool?
        var event = event
        if case .remoteCommand(let remote) = event {
            let isAccepted = RemoteGate.accepts(remote, isPlaceholder: book != nil && !isOpenBookActive)
            guard isAccepted else {
                await handleIgnored(remote)
                return
            }
            isWaitedFor = remote.readsWhatTheListenerWaitsFor
            if remote.takesOverWhatWaits { urgency = .listenerCommand }
            // A toggle is a play only while nothing plays (`toggleJoinsAPlay`): while audio
            // is heard it is a Pause, and takes the place of what waits.
            if remote == .play || (remote == .togglePlayPause && lifecycle.phase != .playing) {
                playJoins = playsGiven > 0
                // The toggle is a play, whatever the phase is at its turn (the play it
                // joined may be playing by then).
                if playJoins == true { event = .remoteCommand(.play) }
            }
        }
        if playJoins == true { urgency = .none }
        if urgency == .listenerCommand { takeovers &+= 1 }
        let given = takeovers
        if playJoins != nil {
            playsGiven += 1
            publishPlayStarting()
        }
        let isPause = event == .remoteCommand(.pause)
        if isPause { pauseGiven() }
        defer { if playJoins != nil { playGivenEnded() } }
        let handled = event
        let handle = {
            await self.shielded(urgency: urgency) {
                if isPause { self.pausesGiven -= 1 }
                await self.noteActivity()
                self.lastReadGaveWayToListener = false
                // A play that joined a wait which a later command ended: that command
                // decides (`command(joining:)`).
                let wasOvertaken = playJoins == true && self.takeovers != given
                if !wasOvertaken { await self.performHandle(handled) }
                // Given way to a later command about the same book: its wait goes on, and
                // so does the sign (`command`).
                let gaveWay = wasOvertaken || self.lastReadGaveWayToListener
                if isWaitedFor, gaveWay { self.endListenerCommand(about: nil) }
                await self.refreshOutputs(endingListenerCommand: isWaitedFor && !gaveWay)
            }
        }
        if isWaitedFor {
            await waitedForByTheListener(about: nil, handle)
        } else {
            await handle()
        }
    }

    /// A remote command that is ignored as things stand (`RemoteGate`: a play, a toggle or
    /// a step for a book that is not the active listening progress). It does nothing, so
    /// it takes nobody's place: a read the listener waits for does not give way to it (a
    /// car that connects and sends Play, or a tap on a headset, ended the app's Play of a
    /// stopped book that waited for its chapter, with the failure shown; release review),
    /// and it does not wait behind that read either, which has no time limit (decision
    /// 121): turned away at the gate, it is recorded as ignored here. At its turn
    /// otherwise, it is judged again by what is true then (`performRemote`).
    private func handleIgnored(_ remote: RemoteCommand) async {
        let entered: Void? = await unlessListenerWaits {
            await self.noteActivity()
            self.lastReadGaveWayToListener = false
            await self.performHandle(.remoteCommand(remote))
            await self.refreshOutputs()
        }
        guard entered == nil else { return }
        record(.remoteCommand, code: remote.diagnosticCode, route: await dependencies.session.route())
        record(.remoteCommandIgnored, code: remote.diagnosticCode)
    }

    /// Does what is due at `clock.now()`: sentence boundaries, the stay refresh, the grace,
    /// the sleep timer, the keep-ready window. The coordinator's timer task calls it; tests
    /// call it after moving a `ManualListeningClock`.
    public func runDueWork() async {
        await gate.run {
            await self.performDueWork()
            await self.refreshOutputs()
        }
    }

    // MARK: - Command plumbing

    /// Runs `work` inside the gate, out of reach of the caller's cancellation: a command is
    /// carried out whole once it is given. In a canceled task (a SwiftUI `.task` that ended,
    /// a second tap) every storage read would fail halfway through it, and the open of a
    /// book would start where it could not read the position from.
    ///
    /// `urgency`: what a chapter read that some work inside the gate waits for does while
    /// this waits for its turn (`CommandGate.Urgency`, `readChapter`). By default it gives
    /// way: a chapter waits for its book's replacements without a time limit (decision
    /// 121), and work the listener asked for, or that must reach the audio now, must not
    /// wait with it.
    func shielded<Value, Failure: Error>(
        urgency: CommandGate.Urgency = .urgent, _ work: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        try await cancellationShield { () async throws(Failure) -> Value in
            try await gate.run(urgency: urgency, work)
        }
    }

    private func cancellationShield<Value, Failure: Error>(
        _ work: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        // The work runs in a task of its own, which the caller's cancellation does not reach,
        // and the caller waits for it. The task gives the closure back before it ends
        // (`pending`), so `work` does not escape this call. Not `withTaskCancellationShield`
        // behind `#available`: it is inlined into this module with a strong reference to the
        // iOS 27 runtime's `swift_task_cancellationShieldPop`, so an app using it does not
        // launch on iOS 26 or earlier (seen on iOS 26.2, decision 126).
        return try await withoutActuallyEscaping(work) { work async throws(Failure) -> Value in
            var pending: (() async throws(Failure) -> Value)? = work
            var result: Result<Value, Failure>?
            await Task { @MainActor in
                let run = pending.take()!
                do throws(Failure) {
                    result = .success(try await run())
                } catch {
                    result = .failure(error)
                }
            }.value
            return try result!.get()
        }
    }

    /// `shielded` for work nobody asked for by a command, which only overtakes the reads
    /// nobody waits to hear anything from (`CommandGate.runUnlessListenerWaits`): nil, with
    /// `work` not run, when a read the listener waits for was in its way for that read's
    /// grace. Never waits for a chapter without a bound, and never ends a play that does.
    @discardableResult
    func unlessListenerWaits<Value>(_ work: () async -> Value) async -> Value? {
        await cancellationShield { await gate.runUnlessListenerWaits(work) }
    }

    /// What `read` says of the coordinator's state, for a question that is no command
    /// (Where Am I, Get Current Sentence): inside the gate, so a command halfway through
    /// does not show, unless a read the listener waits for holds the gate (a play that
    /// waits for its chapter, which has no time limit). Then the state is read as it
    /// stands, which is the place of before the command while it waits at its read (in
    /// the rare case that the chapter came this very moment, a place the command is
    /// halfway to): the question neither ends the play nor waits with it.
    func known<Value>(_ read: () -> Value) async -> Value {
        if let value = await unlessListenerWaits({ read() }) { return value }
        return read()
    }

    /// A chapter of `BookTextSource` for work inside the gate. It is waited for as long as
    /// it takes while the listener asks for nothing else: a slow rule is waited for, not
    /// left out (decision 121). When a command waits at the gate and the read has lasted
    /// `chapterReadGrace`, the read is canceled and throws `.replacementsUnfinished`: every
    /// caller treats that as a chapter it cannot read now (an open fails and leaves
    /// playback as it was; playback with nothing left to play pauses with the reason), and
    /// the command is carried out. Read in a task of its own: the command's shield keeps
    /// cancellation from this one, and it is that task the gate cancels.
    ///
    /// When what the read gave way to is a later command of the listener's that takes its
    /// place (`CommandGate.Urgency.listenerCommand`), nothing failed that anybody is to be
    /// told about: `lastReadGaveWayToListener` says so, the command that waited ends with
    /// `PlaybackError.gaveWay`, and no `lastError` is set (`gaveWayToListener`).
    ///
    /// A wait that can be noticed is published (`NowPlayingSnapshot.chapterWait`) when the
    /// listener waits to hear something because of this read (`listenerWaits(forBook:)`). A
    /// read nobody waits for stays silent, or a paused player would say "Loading" for a
    /// chapter read again after a change of the text. It gets its sign when somebody starts
    /// to wait for it: a Play given while it is under way waits at the gate for this read to
    /// end or give way (`waitedForByTheListener`).
    ///
    /// When the read ends while a command of the listener is given and not yet done, the
    /// sign is not taken back by itself: between the read and the command's result the
    /// snapshot would say that nothing is waited for, with the state and the error from
    /// before the command. The command's own snapshot takes it back (`publishSnapshot`).
    ///
    /// `waiter`: who the read is for when the listener does not wait to hear something
    /// because of it (`ChapterReadWaiter`): one only for the reader showing the book ends
    /// when it goes, and one for nobody ends once it has lasted `chapterReadGrace` (nothing
    /// the listener asked for is given up with it: the place of a book just stopped). A
    /// command of the listener given meanwhile makes either a read that is waited for.
    func readChapter(
        bookID: String, index: Int, for waiter: ChapterReadWaiter = .work
    ) async throws(BookTextError) -> PreparedChapter {
        let source = dependencies.bookText
        let read = Task { () -> Result<PreparedChapter, BookTextError> in
            do throws(BookTextError) {
                // The listener waits for this chapter now: a download's chapter that a
                // rule holds up gives its slot to it.
                return .success(try await source.chapter(bookID: bookID, index: index, urgency: .interactive))
            } catch {
                return .failure(error)
            }
        }
        let waited = listenerWaits(forBook: bookID)
        lastReadGaveWayToListener = false
        readUnderWay = ChapterReadUnderWay(
            bookID: bookID, index: index, waiter: waited ? .work : waiter, cancel: { read.cancel() })
        if waited { showWaitForReadUnderWay() }
        var lettingGo: Task<Void, Never>?
        if readUnderWay?.waiter == .nobody {
            let grace = chapterReadGrace
            lettingGo = Task { [weak self] in
                do { try await Task.sleep(for: grace) } catch { return }
                // Still for nobody: no command of the listener was given meanwhile.
                guard !Task.isCancelled, let self, self.readUnderWay?.waiter == .nobody else { return }
                read.cancel()
            }
        }
        defer {
            lettingGo?.cancel()
            readUnderWay?.sign?.cancel()
            readUnderWay = nil
            if listenerCommands.isEmpty {
                publishChapterWait(nil)
            } else {
                chapterWait = nil
            }
        }
        let result = await gate.value(of: read, givingWayAfter: chapterReadGrace, isWaitedFor: waited)
        switch result {
        case .success: booksHeldUp.remove(bookID)
        case .failure(.replacementsUnfinished):
            lastReadGaveWayToListener = gate.readGaveWayToListener
            // Only a read that work of playback waited for says that the book is held up.
            // One for the reader alone ends with the next rest or with the reader, and one
            // for nobody after its grace: a chapter that is merely slow ends them too, and
            // the reader's next rest must still read its chapter.
            if readUnderWay?.waiter == .work { booksHeldUp.insert(bookID) }
        case .failure: break
        }
        return try result.get()
    }

    /// Starts the sign of the chapter read under way, unless it has one. The play state
    /// stays as it was until the chapter comes, so the snapshot says that a chapter is
    /// waited for, and after a while that the wait is long: no limit on the wait, only a
    /// sign of it. The delays count from here: from when somebody began to wait. A read
    /// somebody waits to hear something from is no longer the reader's alone, or nobody's.
    func showWaitForReadUnderWay() {
        guard let read = readUnderWay, read.sign == nil else { return }
        readUnderWay?.waiter = .work
        gate.readBecameWaitedFor()
        let shownAfter = chapterWaitShownAfter
        let longAfter = chapterWaitLongAfter
        var steps = [(shownAfter, false), (longAfter - shownAfter, true)]
        // The sign of this chapter is still shown from a read that ended for the command
        // that reads it now (`publishSnapshot`): to the listener it is one wait, and it
        // goes on as it stands instead of starting over as a short one.
        if chapterWait == nil, let shown = currentSnapshot.chapterWait, shown.bookID == read.bookID,
           shown.chapterIndex == read.index {
            chapterWait = shown
            steps = shown.isLong ? [] : [(longAfter - shownAfter, true)]
        }
        readUnderWay?.sign = Task { [weak self] in
            for (delay, isLong) in steps {
                do { try await Task.sleep(for: delay) } catch { return }
                // The chapter may have come as the sleep ended: its sign must not outlive it.
                guard !Task.isCancelled else { return }
                self?.publishChapterWait(ChapterWait(bookID: read.bookID, chapterIndex: read.index, isLong: isLong))
            }
        }
    }

    /// Whether the listener waits to hear something because of a read of a chapter of
    /// `bookID` now, so that the read is made without a limit and its wait is worth a sign
    /// (`readChapter`): while a command that opens, plays or moves in that book is given and
    /// not yet done, and while that book plays, where a chapter that does not come is
    /// silence soon, whatever reads it then (the queue, or a rule saved while listening,
    /// whose read holds the queue's work up until it ends). Not while paused or stopped with
    /// no such command, and not for a command about another book: the open of another book
    /// does not wait for a chapter of this one.
    func listenerWaits(forBook bookID: String) -> Bool {
        let openBook = book?.bookID
        if lifecycle.phase == .playing, openBook == bookID { return true }
        return listenerCommands.contains { ($0 ?? openBook) == bookID }
    }

    /// `listenerWaits(forBook:)` for the open book.
    var listenerWaitsForChapters: Bool {
        guard let bookID = book?.bookID else { return false }
        return listenerWaits(forBook: bookID)
    }

    /// Runs `work` as a command the listener waits for the chapters of (`listenerCommands`),
    /// from before its turn at the gate. A chapter of its book read under way then, which
    /// nobody waited for (read again after a change of the text while paused, read for the
    /// sleep timer), is in this command's way for as long as it takes to give way
    /// (`CommandGate`): it shows its wait from now on, or the tap would look as if it did
    /// nothing. A read of another book's chapter is not what this command waits for: it
    /// gets no sign (the open of a book during a read of the one open before).
    ///
    /// `bookID`: the book the command is about; nil for the open book.
    ///
    /// However the command ends, no wait is left shown that is not there (`readChapter`
    /// leaves taking the sign back to the command's snapshot).
    ///
    /// A command that gave way takes itself out before its last snapshot
    /// (`endListenerCommand`); any other counts until `work` returns.
    func waitedForByTheListener<Value, Failure: Error>(
        about bookID: String?, _ work: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        listenerCommands.append(bookID)
        defer {
            if let index = listenerCommandsEnded.firstIndex(of: bookID) {
                listenerCommandsEnded.remove(at: index)
            } else if let index = listenerCommands.firstIndex(of: bookID) {
                listenerCommands.remove(at: index)
            }
            if listenerCommands.isEmpty, currentSnapshot.chapterWait != chapterWait { publishChapterWait(chapterWait) }
        }
        if let read = readUnderWay, read.bookID == bookID ?? book?.bookID { showWaitForReadUnderWay() }
        return try await work()
    }

    /// Takes a command about `bookID` out of `listenerCommands` before `waitedForByTheListener`
    /// does, for the last snapshot of a command that gave way to a later one: that snapshot
    /// then keeps the sign of the wait only for another command about the book that is
    /// still given (`publishSnapshot`), the one that took its place.
    func endListenerCommand(about bookID: String?) {
        guard let index = listenerCommands.firstIndex(of: bookID) else { return }
        listenerCommands.remove(at: index)
        listenerCommandsEnded.append(bookID)
    }

    /// Whether `error` is of a command, or of work, whose chapter read gave way to a later
    /// command of the listener's (`readChapter`): then nothing failed that anybody is to
    /// be told about, and it is not kept as `lastError`.
    func gaveWayToListener(_ error: PlaybackError) -> Bool {
        error == .gaveWay || (lastReadGaveWayToListener && error == .bookUnavailable(.replacementsUnfinished))
    }

    /// Keeps `error` for the snapshot (`lastError`), unless it only says that a chapter
    /// read gave way to the listener's later command (`gaveWayToListener`).
    func keepError(_ error: PlaybackError) {
        if !gaveWayToListener(error) { lastError = error }
    }

    /// Runs a command inside the gate (`shielded`): the first event after a suspension is
    /// noted, a refused resume or play still being retried is let go (the listener's latest
    /// command decides; `endsActivationRetry` false: a play, which decides in
    /// `performPlay`), the error (if any) is kept for the snapshot until the next command
    /// succeeds, and the demand, Now Playing and the snapshot are brought up to date.
    ///
    /// These are the commands that can fail, and the ones the listener waits to hear or
    /// see the result of: an open, a play, a seek, a track step. A chapter one of them reads
    /// is waited for with a sign, and so is one read ahead of them while they wait for
    /// their turn (`waitedForByTheListener`). The others (`infallibleCommand`: Pause, Stop,
    /// a speed, the sleep timer) put no sign over a paused player.
    ///
    /// `bookID`: the book the command is about (an open's); nil for the open book.
    ///
    /// Each of them takes the place of what waits for a chapter (`CommandGate.Urgency
    /// .listenerCommand`): the read gives way, and the command that waited for it throws
    /// `.gaveWay`, with no error kept and, when this command is about the same book, the
    /// sign of the wait left standing for it (`publishSnapshot`): to the listener it is
    /// one wait. `joining` (a play given while a play waits, `playing`): it takes nobody's
    /// place and waits for its turn; when a later command ended the wait it joined, that
    /// command decides, and this one gives way too, without reading anything.
    func command<Value>(
        about bookID: String? = nil, endsActivationRetry: Bool = true, joining: Bool = false,
        _ body: () async throws(PlaybackError) -> Value
    ) async throws(PlaybackError) -> Value {
        if !joining { takeovers &+= 1 }
        let given = takeovers
        return try await waitedForByTheListener(about: bookID) { () async throws(PlaybackError) -> Value in
            try await shielded(urgency: joining ? .none : .listenerCommand) { () async throws(PlaybackError) -> Value in
                await noteActivity()
                lastReadGaveWayToListener = false
                do throws(PlaybackError) {
                    if joining, takeovers != given { throw PlaybackError.gaveWay }
                    if endsActivationRetry { await cancelActivationRetry() }
                    let value = try await body()
                    lastError = nil
                    await refreshOutputs(endingListenerCommand: true)
                    return value
                } catch {
                    guard !gaveWayToListener(error) else {
                        // Its own entry goes first: the snapshot keeps the sign only for
                        // the command that took this one's place, if it is about this book.
                        endListenerCommand(about: bookID)
                        await refreshOutputs()
                        throw .gaveWay
                    }
                    lastError = error
                    await refreshOutputs(endingListenerCommand: true)
                    throw error
                }
            }
        }
    }

    /// `command` for the commands that cannot fail. `takesOver`: it takes the place of
    /// what waits for a chapter (Pause, Stop, Close; `CommandGate.Urgency.listenerCommand`),
    /// which then ends without an error; a speed, a voice or the sleep timer does not,
    /// and a play their turn ended says why it did not start.
    func infallibleCommand(takesOver: Bool = false, _ body: () async -> Void) async {
        if takesOver { takeovers &+= 1 }
        await shielded(urgency: takesOver ? .listenerCommand : .urgent) {
            await noteActivity()
            await cancelActivationRetry()
            await body()
            lastError = nil
            await refreshOutputs()
        }
    }

    /// Starts `work` outside the gate; `settle` waits for it.
    @discardableResult
    func track(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        lastTrackedID += 1
        let id = lastTrackedID
        let task = Task { @MainActor [weak self] in
            await work()
            self?.trackedWork[id] = nil
        }
        trackedWork[id] = task
        return task
    }

    /// The tests' seam, not used by the app: returns once nothing is inside or waiting for
    /// the gate and (with `waitingForRenders`) no work `track` started is still running.
    /// Timers that sleep are not waited for. Tests call it after each step.
    func settle(waitingForRenders: Bool = true) async {
        while true {
            if waitingForRenders, let task = trackedWork.values.first {
                await task.value
                continue
            }
            if !gate.isIdle {
                await gate.run {}
                continue
            }
            return
        }
    }

    var now: TimeInterval { dependencies.clock.now() }

    /// The item the renderer plays (or is paused in): the first queued item that started.
    var playingItem: QueuedItem? {
        queue.first(where: \.hasStarted)
    }

    func record(
        _ event: LifecycleDiagnostic.Event, code: Int? = nil, seconds: Double? = nil, route: AudioRoute? = nil,
        previousRoute: AudioRoute? = nil, source: Int? = nil, attempt: Int? = nil, mixes: Bool = false
    ) {
        dependencies.diagnostics.record(.lifecycle(LifecycleDiagnostic(
            event, code: code, seconds: seconds, route: route?.ports, previousRoute: previousRoute?.ports, source: source,
            attempt: attempt, mixes: mixes ? true : nil)))
    }

    func record(_ event: PlaybackDiagnostic.Event, value: Double? = nil) {
        dependencies.diagnostics.record(.playback(PlaybackDiagnostic(event, value: value)))
    }
}

// MARK: - Small state values

/// Where assembly goes on: the next sentence to queue, whether a title pause comes first,
/// and what the next item follows.
struct AssemblyCursor: Equatable {
    /// What the next item follows.
    enum Previous: Equatable {
        /// Nothing: a fresh start (`lastSource`), or (`previous`) nothing it joins.
        case none
        /// A cloud item: a join of two pieces (`CloudItemPlanner.Input.followsCloudPiece`).
        case cloud
        /// A Short-term Buffer's item (Play First): a join of two pieces too, and a source
        /// the current audio takes over from only at an entry point.
        case buffer
        /// A download's item (Play First): as `buffer`.
        case download
        /// An on-device sentence.
        case local
    }

    var next = SentencePosition(chapterIndex: 0, sentenceIndex: 0)
    var titlePauseDue = false
    /// The item the next one is queued right behind, for the join of two pieces
    /// (`followsCloudPiece`): `.none` at a fresh start, after a title pause and after the
    /// wait of a hand-off, where nothing is joined.
    var previous = Previous.none
    /// What spoke the last sentence before `next` in continuous listening: `previous`, kept
    /// across a title pause and the wait of a hand-off, so that what comes after them is
    /// entered as what follows heard audio (the hand-back rule, `CloudItemPlanner.Entry`).
    /// `.none` only at a fresh start (`fresh(at:)`: an open, a seek, a tap, a step, a
    /// restart, a resume that says the interrupted sentence again).
    var lastSource = Previous.none

    /// `lastSource` nil: the same as `previous`.
    init(
        next: SentencePosition = SentencePosition(chapterIndex: 0, sentenceIndex: 0), titlePauseDue: Bool = false,
        previous: Previous = .none, lastSource: Previous? = nil
    ) {
        self.next = next
        self.titlePauseDue = titlePauseDue
        self.previous = previous
        self.lastSource = lastSource ?? previous
    }

    /// Nothing was heard before `next` since the listener's command that put assembly
    /// there: the item may begin at the start of its sentence's unit.
    var isFreshStart: Bool { lastSource == .none }

    /// What played before the next sentence, for Play First's no-re-wait rule; nil at a
    /// fresh start.
    var playedSource: PlayedSource? {
        Self.playedSource(after: lastSource)
    }

    /// What played before an item that follows `previous`.
    static func playedSource(after previous: Previous) -> PlayedSource? {
        switch previous {
        case .none: nil
        case .cloud: .current
        case .buffer: .buffer
        case .download: .download
        case .local: .onDevice
        }
    }

    /// The next item follows audio of a piece (current or a fallback's): a join whose
    /// padding `JoinPolicy` trims.
    var followsCloudPiece: Bool {
        previous == .cloud || previous == .buffer || previous == .download
    }

    /// The next item follows another source than current audio (a fallback or the
    /// on-device voice), a title pause between them or not: audio is entered only at an
    /// entry point, never backing up into what was heard.
    var followsLowerSource: Bool {
        lastSource == .buffer || lastSource == .download || lastSource == .local
    }

    /// What an item of a fallback with `label` is.
    static func previous(fallback label: FallbackAudioLabel?) -> Previous {
        guard let label else { return .cloud }
        return label.isBuffer ? .buffer : .download
    }

    static func fresh(at position: SentencePosition) -> AssemblyCursor {
        AssemblyCursor(next: position)
    }

    /// What an item queued behind `item` follows.
    static func previous(_ item: QueuedItem?) -> Previous {
        switch item?.content {
        case .cloud(let run)?: previous(fallback: run.layout.fallback)
        case .local?: .local
        case .titlePause?, nil: .none
        }
    }
}

/// Why assembly stopped.
enum FillOutcome: Equatable {
    case notPlaying
    case queueFull
    /// The next sentence has no audio yet.
    case missing
    /// An on-device render is under way.
    case localPending
    /// The sleep timer ends playback at this chapter's end.
    case chapterEndForSleep
    case bookEnd
    /// The book's text cannot be served: why (`loadChapter`), as `lastError` says it.
    case textUnavailable(PlaybackError)
}

/// What the snapshot and Now Playing last showed of the playhead's chapter while it was
/// held: the sentence, its text and the chapter's times (`PlaybackCoordinator.shownPlace`).
///
/// A change of the book's text lets go of the chapters prepared under the old rules, and
/// the chapter may not come again for as long as a rule takes (decision 121: no limit).
/// Nothing of the old chapter is played, but the listener is still at the same place: the
/// players go on showing it, as PLAN 6.10 says (only the wait changes while a chapter is
/// waited for), until the chapter is held again or the playhead moves. After a change of
/// pronunciations the chapter's copy says more, wherever the playhead is in it
/// (`BookSession.shownOnly`); this is what is left when the text itself changed.
struct ShownPlace {
    var bookID: String
    var playhead: SentencePosition
    /// Nil once the shown text changed: its ranges were places in the text shown before.
    var sentence: HighlightedSentence?
    var text: String?
    /// In book time (`PlaybackCoordinator.bookTiming`), which does not depend on the speed:
    /// a speed set while the chapter is not held leaves the place and the chapter's length
    /// as they were shown, and the listening time left follows the new speed
    /// (`chapterTiming`).
    var bookElapsed: TimeInterval
    var bookDuration: TimeInterval?
    /// How far into the playhead's unit the voice was, and the unit's length, in the
    /// listening seconds of then (`playedSecondsInSentence`, `playheadUnitSeconds`): the
    /// lyric line shown goes by their ratio (`lyricLine`).
    var playedSeconds: TimeInterval
    var unitSeconds: TimeInterval
}

/// Listening seconds played since the last seek, cold start or voice switch
/// (`ListeningDemand.stayedSeconds`).
struct StayedTime {
    private var accumulated: TimeInterval = 0
    private var audibleSince: TimeInterval?

    /// To the millisecond: a refresh timed to reach a mark of the planner's
    /// (`PlaybackCoordinator.stayRefreshDelay`) then reads the mark itself, not a hair
    /// under it as the clock's arithmetic can leave it, and a time short of a mark is short
    /// of it by a millisecond at least.
    func seconds(now: TimeInterval) -> TimeInterval {
        let seconds = accumulated + (audibleSince.map { max(now - $0, 0) } ?? 0)
        return (seconds * 1000).rounded() / 1000
    }

    mutating func reset(now: TimeInterval) {
        accumulated = 0
        audibleSince = audibleSince == nil ? nil : now
    }

    mutating func setAudible(_ isAudible: Bool, now: TimeInterval) {
        if isAudible {
            if audibleSince == nil { audibleSince = now }
        } else if let since = audibleSince {
            accumulated += max(now - since, 0)
            audibleSince = nil
        }
    }
}

struct SleepTimer {
    var setting: SleepTimerSetting
    /// `.minutes`: its time, counting or held (decision 119); nil for the chapter settings.
    var clock: MinutesClock?
    /// The chapter settings: chapter ends still to come, the current one included.
    var chapterEndsLeft: Int?

    /// `.minutes` counting: when it fires (listening clock). Nil while held: nothing is
    /// armed for it and nothing fires it, a suspension included.
    var deadline: TimeInterval? {
        if case .counting(let deadline)? = clock { deadline } else { nil }
    }

    /// False only for minutes held.
    var isCounting: Bool {
        if case .held? = clock { false } else { true }
    }

    /// `.minutes`: the seconds left at `now`, standing still while held; nil for the chapter
    /// settings.
    func secondsLeft(now: TimeInterval) -> TimeInterval? {
        switch clock {
        case .counting(let deadline)?: max(deadline - now, 0)
        case .held(let left)?: left
        case nil: nil
        }
    }

    /// Minutes counting from `now` with the time left, or holding it, as `counts` says.
    /// Returns whether anything changed: the chapter settings and minutes already so don't.
    mutating func setCounting(_ counts: Bool, now: TimeInterval) -> Bool {
        switch (clock, counts) {
        case (.counting(let deadline)?, false):
            clock = .held(secondsLeft: max(deadline - now, 0))
        case (.held(let left)?, true):
            clock = .counting(deadline: now + left)
        default:
            return false
        }
        return true
    }
}

/// A minutes sleep timer's time (decision 119): a deadline while it counts down, the seconds
/// left while it stands still (Count Only Listening Time, while nothing is heard).
enum MinutesClock: Equatable {
    case counting(deadline: TimeInterval)
    case held(secondsLeft: TimeInterval)
}

/// The sleep timer's fade-out under way (PLAN 6.9): the pause follows at `deadline`.
struct Fade {
    var deadline: TimeInterval
}

/// The sentence and the audio settings of the last restart (`PlaybackCoordinator.lastRestart`).
struct RestartMark: Equatable {
    var playhead: SentencePosition
    /// The current voice's fingerprint the restart played with (nil: none).
    var fingerprint: VoiceFingerprint?
    var localRate: Double
    var voicePreference: VoicePreference
}

/// A voice switch waiting for the scheduler (`PlaybackCoordinator.pendingVoiceChange`).
struct PendingVoiceChange {
    /// The notice's view of the settings before the switch.
    var before: PlaybackCoordinator.NoticeContext?
    /// The current voice before the switch (`LinkStatus.activeVoice`).
    var fingerprint: VoiceFingerprint?
    /// The switch's `ListeningDemand.voiceSwitch`: the first `.link` stamped with it decides.
    var voiceSwitch: UInt64
}

struct CloudLevel {
    var pieceID: UUID
    var levelDBFS: Double?
}
