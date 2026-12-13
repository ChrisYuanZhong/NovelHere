import CoreModel
import Foundation
import ListeningCoordinator
import ListeningShared
import TTSConfig
import TTSPlanning

// The public types of the downloads API (design-3 §9), which `NovelHereServices+Downloads`
// returns and takes.
//
// Defined below the facade, where the pure code and the database rows need them too:
// - `DownloadID`, `DownloadState`, `DownloadPauseReason`, `DownloadVoiceReason`,
//   `DownloadHold`, `StoredAudioKind`, `StoredAudioTotal`, `DownloadPace`, `DownloadBook`,
//   `DownloadRange`, `DownloadEstimate`: `TTSPlanning`;
// - `DownloadWait`, `DownloadShortReason`, `DownloadVoice`, `DownloadMachine` (its
//   `Activity` and `TaskState`), `DownloadBar`, `DownloadFailover`: `ListeningShared`;
// - `BackgroundAvailability`, `NotificationAuthorization`: `ListeningCoordinator`.

/// Why the Download sheet has nothing to offer for a book.
public enum DownloadUnavailable: Sendable, Hashable {
    /// No cloud voice is set up: "No Server Voice", with a button to Server Voices.
    case noCloudVoice
    /// Cloud voices are off (no consent): "Server Voices Are Off", with a button to Privacy.
    case noConsent
    /// The start is at the end of the book: "Nothing Left to Download".
    case nothingLeft
    /// The book is gone, or its text can't be read.
    case bookUnavailable
}

/// Everything the Download sheet shows and computes from, read once when it opens
/// (design-3 §3, §9). The estimate is recomputed from it as the value changes
/// (`DownloadEstimate`, `DownloadRange`) with no read of the book or the volume: the fast
/// path is the walk alone.
public struct DownloadPlan: Sendable, Equatable {
    /// Where a download may start (design-3 §3.3).
    public struct Start: Sendable, Hashable {
        public enum Kind: String, Sendable, Hashable, CaseIterable {
            /// "From where you're listening".
            case listening
            /// "From where you're reading".
            case reading
            /// "From the beginning" (front matter skipped per the setting).
            case beginning
        }

        public var kind: Kind
        /// The start of the sentence containing the position, in the stored text (decision
        /// 118).
        public var position: TextPosition
        public var chapterTitle: String
        /// `SavedPosition.updatedAt`; nil for the beginning.
        public var updatedAt: Date?
        /// Estimated TTS characters from here to the end of the book.
        public var restOfBookCharacters: Double
        /// Listening seconds from here to the end of the book at the job speed.
        public var restOfBookSeconds: Double

        public init(
            kind: Kind, position: TextPosition, chapterTitle: String, updatedAt: Date?, restOfBookCharacters: Double,
            restOfBookSeconds: Double
        ) {
            self.kind = kind
            self.position = position
            self.chapterTitle = chapterTitle
            self.updatedAt = updatedAt
            self.restOfBookCharacters = restOfBookCharacters
            self.restOfBookSeconds = restOfBookSeconds
        }
    }

    /// The voice the download starts with, frozen (design-3 §3.4).
    public struct Voice: Sendable, Equatable {
        public var configID: String
        public var displayName: String
        /// The config's audio settings (no key) with `serverRate` set for the job speed.
        public var synthesis: CloudVoiceConfig
        /// The fingerprint every piece of this voice gets.
        public var fingerprint: VoiceFingerprint
        /// A Fixed Speed voice: made and estimated at 1x.
        public var isFixedSpeed: Bool
        /// Every config was in a quota, key or config state, so this one was taken anyway:
        /// the sheet warns it "may be out of quota".
        public var mayBeOutOfQuota: Bool

        public init(
            configID: String, displayName: String, synthesis: CloudVoiceConfig, fingerprint: VoiceFingerprint,
            isFixedSpeed: Bool, mayBeOutOfQuota: Bool = false
        ) {
            self.configID = configID
            self.displayName = displayName
            self.synthesis = synthesis
            self.fingerprint = fingerprint
            self.isFixedSpeed = isFixedSpeed
            self.mayBeOutOfQuota = mayBeOutOfQuota
        }
    }

    public var bookID: String
    public var bookTitle: String
    /// One start, or two when the listening and reading positions differ (a menu).
    public var starts: [Start]
    /// The start used unless the person picks the other: the later `updatedAt`.
    public var defaultStart: Start.Kind
    public var voice: Voice
    /// The voices a quota failover would use, in order (`DownloadFailover.candidates`).
    public var failoverCandidates: [DownloadFailover.Candidate]
    /// The job speed: the voice's own speed (requests-6 decision 49) on the 0.05 grid, 1 for
    /// a Fixed Speed voice.
    public var speed: Double
    /// The book as the walk sees it, with the sampled TTS-to-display ratio.
    public var book: DownloadBook
    public var pace: DownloadPace
    /// Counted characters per TTS character, sampled from the start chapter.
    public var countedRatio: Double
    /// Counted markup per request for this voice at this speed (`SSMLBuilder` wrappers).
    public var markupPerRequest: Int
    /// The voice's later request size.
    public var requestSize: Int
    /// The key's allowance; nil for a key with none (S0).
    public var monthlyAllowance: Int?
    /// The service turns the key away when that allowance runs out (Azure); false for an
    /// OpenAI-compatible voice's, which only NovelHere counts
    /// (`DownloadEstimate.Inputs.serviceEnforcesAllowance`).
    public var serviceEnforcesAllowance: Bool
    /// Committed + lost + pending this month on the key.
    public var usedThisMonth: Int
    /// Of the voice's output format.
    public var bytesPerSecond: Int
    public var background: BackgroundAvailability
    /// Unfinished downloads before this one: "Starts after the downloads before it finish."
    public var downloadsAhead: Int
    /// The listener chose the on-device voice: the footer says when the download plays.
    public var isOnDeviceVoiceChosen: Bool
    /// Play First (requests-6 decision 51): the FROM footer says when the download plays.
    public var playFirstOrder: PlayFirstOrder
    /// The book's language tag, for the failover candidates' language filter.
    public var bookLanguage: String?
    /// Every chapter's title by index: the estimate names its end chapter.
    public var chapterTitles: [Int: String]
    /// Free space on the audio's volume when the sheet opened; nil when unknown.
    public var freeBytes: Int64?
    /// The download starts the voice's Requests per Minute leaves per minute, and its
    /// Requests at Once (nil: no cap): what the key's limiter allows the download.
    public var maxStartsPerMinute: Int
    public var maxRequestsAtOnce: Int?
    /// How long the voice takes to make a request (owner question 20): Azure's figure, or
    /// another service's voice's own measured time, unknown until it is measured.
    public var synthesisTime: DownloadEstimate.SynthesisTime

    public init(
        bookID: String, bookTitle: String, starts: [Start], defaultStart: Start.Kind, voice: Voice,
        failoverCandidates: [DownloadFailover.Candidate], speed: Double, book: DownloadBook, pace: DownloadPace,
        countedRatio: Double, markupPerRequest: Int, requestSize: Int, monthlyAllowance: Int?,
        serviceEnforcesAllowance: Bool = true, usedThisMonth: Int,
        bytesPerSecond: Int, background: BackgroundAvailability, downloadsAhead: Int, isOnDeviceVoiceChosen: Bool,
        playFirstOrder: PlayFirstOrder = .default, bookLanguage: String? = nil, chapterTitles: [Int: String] = [:],
        freeBytes: Int64? = nil, maxStartsPerMinute: Int = DownloadEstimate.maxStartsPerMinute, maxRequestsAtOnce: Int? = nil,
        synthesisTime: DownloadEstimate.SynthesisTime = .azure
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.starts = starts
        self.defaultStart = defaultStart
        self.voice = voice
        self.failoverCandidates = failoverCandidates
        self.speed = speed
        self.book = book
        self.pace = pace
        self.countedRatio = countedRatio
        self.markupPerRequest = markupPerRequest
        self.requestSize = requestSize
        self.monthlyAllowance = monthlyAllowance
        self.serviceEnforcesAllowance = serviceEnforcesAllowance
        self.usedThisMonth = usedThisMonth
        self.bytesPerSecond = bytesPerSecond
        self.background = background
        self.downloadsAhead = downloadsAhead
        self.isOnDeviceVoiceChosen = isOnDeviceVoiceChosen
        self.playFirstOrder = playFirstOrder
        self.bookLanguage = bookLanguage
        self.chapterTitles = chapterTitles
        self.freeBytes = freeBytes
        self.maxStartsPerMinute = maxStartsPerMinute
        self.maxRequestsAtOnce = maxRequestsAtOnce
        self.synthesisTime = synthesisTime
    }

    public func start(_ kind: Start.Kind) -> Start? {
        starts.first { $0.kind == kind }
    }

    /// The "While You're Away" footer's lines (design-3 §3.5), in this order.
    public var backgroundLines: [BackgroundLine] {
        background.downloadLines
    }

    /// One line of the "While You're Away" footer (design-3 §3.5), read when the sheet opens
    /// and when Low Power Mode or Background App Refresh changes.
    public enum BackgroundLine: String, Sendable, Hashable, CaseIterable {
        /// "Background App Refresh is off for NovelHere, so the download keeps going only while
        /// NovelHere is open.", with an Open Settings button.
        case refreshOff
        /// A submission returned `unavailable` for another reason (the simulator): "Keeps
        /// going while NovelHere is open."
        case keepsGoingWhileOpen
        /// "Low Power Mode is on, so the download may pause when you leave NovelHere."
        case lowPowerMode
        /// "Low Data Mode is on, so the download may pause when you leave NovelHere."
        case lowDataMode
    }
}

extension BackgroundAvailability {
    /// The Download sheet's background lines (design-3 §3.5): Background App Refresh off,
    /// else a task found unavailable in this process; then Low Power Mode and Low Data Mode.
    public var downloadLines: [DownloadPlan.BackgroundLine] {
        var lines: [DownloadPlan.BackgroundLine] = []
        if isRefreshOff {
            lines.append(.refreshOff)
        } else if isTaskUnavailable {
            lines.append(.keepsGoingWhileOpen)
        }
        if isLowPowerModeEnabled { lines.append(.lowPowerMode) }
        if isLowDataMode { lines.append(.lowDataMode) }
        return lines
    }
}

/// The estimate of one listening time from one start (design-3 §3.5): the range with the
/// chapter it ends in ("Ends Near"), and the figures and warnings. The fast path walks the
/// outline on every slider move; the exact path (300 ms after the value rests) prepares
/// only the end chapter, ends at a sentence end, and counts what is already stored.
public struct DownloadPlanEstimate: Sendable, Equatable {
    public var start: DownloadPlan.Start.Kind
    /// The listening time asked for; nil is "Rest of Book".
    public var hours: Double?
    public var range: DownloadRange
    /// "Ends Near": the title of the chapter the range ends in.
    public var endChapterTitle: String
    public var figures: DownloadEstimate
    /// Made by the exact path: the end is at a sentence end and "Already Downloaded" counts
    /// the stored pieces.
    public var isExact: Bool

    public init(
        start: DownloadPlan.Start.Kind, hours: Double?, range: DownloadRange, endChapterTitle: String,
        figures: DownloadEstimate, isExact: Bool
    ) {
        self.start = start
        self.hours = hours
        self.range = range
        self.endChapterTitle = endChapterTitle
        self.figures = figures
        self.isExact = isExact
    }
}

/// What `downloadPlan(bookID:)` gives.
public enum DownloadPlanResult: Sendable, Equatable {
    case ready(DownloadPlan)
    case unavailable(DownloadUnavailable)
}

/// One download with its live state, as the list, the detail, 听书 and the library cell
/// show it (design-3 §8, §9).
public struct DownloadRecord: Sendable, Equatable, Identifiable {
    /// One voice of the download.
    public struct Voice: Sendable, Equatable {
        public var configID: String
        public var displayName: String
        public var fingerprint: VoiceFingerprint
        /// Where it took over, in the stored text (decision 121).
        public var from: TextPosition
        public var reason: DownloadVoiceReason
        /// Listening seconds of its stored pieces in the range.
        public var listeningSeconds: TimeInterval
        /// The config's voice settings changed since it was frozen: "Made with earlier
        /// settings of this voice."
        public var isEditedSince: Bool
        /// The config still exists and is turned on.
        public var isConfigAvailable: Bool

        public init(
            configID: String, displayName: String, fingerprint: VoiceFingerprint, from: TextPosition,
            reason: DownloadVoiceReason, listeningSeconds: TimeInterval = 0, isEditedSince: Bool = false,
            isConfigAvailable: Bool = true
        ) {
            self.configID = configID
            self.displayName = displayName
            self.fingerprint = fingerprint
            self.from = from
            self.reason = reason
            self.listeningSeconds = listeningSeconds
            self.isEditedSince = isEditedSince
            self.isConfigAvailable = isConfigAvailable
        }
    }

    /// Why a finished download has holes (design-3 §4.5).
    public enum Holes: String, Sendable, Hashable, CaseIterable {
        /// A re-import changed the text of its start chapter: "Some parts changed."
        case changed
        /// Kept on cancel before its end, or pieces a rules change made unusable: "Some
        /// parts are missing."
        case missing
    }

    public var id: DownloadID
    public var bookID: String
    public var bookTitle: String
    public var state: DownloadState
    public var pauseReason: DownloadPauseReason?
    public var pauseDetail: DownloadWait?
    /// For an active download: running, queued, or waiting and why.
    public var activity: DownloadMachine.Activity?
    public var sortOrder: Int
    /// The listening time asked for; nil for the rest of the book.
    public var requestedSeconds: TimeInterval?
    /// The one speed of the download.
    public var speed: Double
    public var allowsCellular: Bool
    /// Where the download starts and ends, in the stored text (decision 121): text
    /// replacements made later do not move them.
    public var start: TextPosition
    public var end: TextPosition
    public var startChapterTitle: String
    public var endChapterTitle: String
    /// The starting voice first, then the voices it moved to.
    public var voices: [Voice]
    public var totalCharacters: Int
    /// Covered so far, recomputed from coverage.
    public var doneCharacters: Int
    /// What its requests reserved ("Characters Used").
    public var countedCharacters: Int
    /// Listening seconds stored in the range.
    public var listeningSeconds: TimeInterval
    /// Its own size: a piece another download shares counts in both records.
    public var byteCount: Int64
    public var holes: Holes?
    /// A few sentences are spoken by the on-device voice (excluded ranges).
    public var usesOnDeviceVoiceForSome: Bool
    /// The starting voice and the speed are the current ones: the record's note is left out.
    public var matchesCurrentSettings: Bool
    /// The record's one-line note by Play First; nil when it is left out
    /// (`matchesCurrentSettings`). `DownloadRecords` sets it.
    public var playbackNote: PlaybackNote?
    public var createdAt: Date
    public var finishedAt: Date?
    /// The queue's background task.
    public var taskState: DownloadMachine.TaskState
    /// Active, and Keep Downloading in Background is offered for it: it runs with no
    /// background task, none is being asked for, and the last request was not refused
    /// (`DownloadMachine.offersBackgroundTime`, decision 115).
    public var offersBackgroundTime: Bool
    /// Its config was removed or turned off: "Continue with %@" names this voice.
    public var continueCandidate: DownloadFailover.Candidate?

    public init(
        id: DownloadID, bookID: String, bookTitle: String, state: DownloadState, pauseReason: DownloadPauseReason? = nil,
        pauseDetail: DownloadWait? = nil, activity: DownloadMachine.Activity? = nil, sortOrder: Int,
        requestedSeconds: TimeInterval?, speed: Double, allowsCellular: Bool, start: TextPosition, end: TextPosition,
        startChapterTitle: String, endChapterTitle: String, voices: [Voice], totalCharacters: Int, doneCharacters: Int,
        countedCharacters: Int, listeningSeconds: TimeInterval, byteCount: Int64, holes: Holes? = nil,
        usesOnDeviceVoiceForSome: Bool = false, matchesCurrentSettings: Bool, createdAt: Date, finishedAt: Date? = nil,
        taskState: DownloadMachine.TaskState = .none, offersBackgroundTime: Bool = false,
        continueCandidate: DownloadFailover.Candidate? = nil, playbackNote: PlaybackNote? = nil
    ) {
        self.id = id
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.state = state
        self.pauseReason = pauseReason
        self.pauseDetail = pauseDetail
        self.activity = activity
        self.sortOrder = sortOrder
        self.requestedSeconds = requestedSeconds
        self.speed = speed
        self.allowsCellular = allowsCellular
        self.start = start
        self.end = end
        self.startChapterTitle = startChapterTitle
        self.endChapterTitle = endChapterTitle
        self.voices = voices
        self.totalCharacters = totalCharacters
        self.doneCharacters = doneCharacters
        self.countedCharacters = countedCharacters
        self.listeningSeconds = listeningSeconds
        self.byteCount = byteCount
        self.holes = holes
        self.usesOnDeviceVoiceForSome = usesOnDeviceVoiceForSome
        self.matchesCurrentSettings = matchesCurrentSettings
        self.playbackNote = playbackNote
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.taskState = taskState
        self.offersBackgroundTime = offersBackgroundTime
        self.continueCandidate = continueCandidate
    }

    /// Covered share of the range, 0...1.
    public var doneFraction: Double {
        guard totalCharacters > 0 else { return state == .finished ? 1 : 0 }
        return min(max(Double(doneCharacters) / Double(totalCharacters), 0), 1)
    }

    public var isUnfinished: Bool { state != .finished }

    /// Active with no background task attached or asked for (it continued on open, its task
    /// expired or was canceled, or iOS refused the request): it keeps going only while
    /// NovelHere is open and stops when NovelHere is left (decision 115).
    public var runsOnlyWhileOpen: Bool { state == .active && taskState == .none }

    /// When a download plays, as its record says under the voices (design-3 §7.3's note,
    /// by Play First's order, requests-6 decision 51). The voices and the speed come before
    /// it: "Made with Xiaoxiao at 1.2× (Yunxi after the quota ran out)."
    public enum PlaybackNote: String, Sendable, Hashable, CaseIterable {
        /// Current ranks above Downloads: "Plays when your voice and speed match, and
        /// whenever the server voice can't play." /
        /// "语音和语速一致时播放；服务器语音无法播放时也会播放。"
        case whenSettingsMatchOrCloudCannotPlay
        /// Downloads ranks above Current (`PlayFirstOrder.playsDownloadsFirst`): "Plays
        /// first, whatever voice and speed you use." / "无论当前语音和语速如何，都会优先播放。"
        case playsFirst
    }
}

/// Settings → Storage (design-3 §7.6): all of NovelHere's audio, so what iPhone Storage
/// shows as Documents & Data can be accounted for and reclaimed in the app.
public struct StorageSummary: Sendable, Equatable {
    /// Pieces any download holds; a piece two downloads share counts once.
    public var downloads: StoredAudioTotal
    /// Pinned by Keep Everything and held by no download.
    public var kept: StoredAudioTotal
    /// The short-term buffer and the audio Keep Behind keeps.
    public var other: StoredAudioTotal
    public var downloadCount: Int
    /// `volumeAvailableCapacityForImportantUsage`; nil when unknown.
    public var freeBytes: Int64?

    public init(
        downloads: StoredAudioTotal = .zero, kept: StoredAudioTotal = .zero, other: StoredAudioTotal = .zero,
        downloadCount: Int = 0, freeBytes: Int64? = nil
    ) {
        self.downloads = downloads
        self.kept = kept
        self.other = other
        self.downloadCount = downloadCount
        self.freeBytes = freeBytes
    }

    public func total(of kind: StoredAudioKind) -> StoredAudioTotal {
        switch kind {
        case .downloads: downloads
        case .kept: kept
        case .other: other
        }
    }

    /// Every stored byte of audio.
    public var byteCount: Int64 { downloads.byteCount + kept.byteCount + other.byteCount }
}
