import CoreModel
import Foundation
import ListeningContracts
import ListeningShared

/// What playback is doing, as the UI shows it (PLAN 10 听书, mini player).
public enum PlayState: Sendable, Equatable {
    /// No book is open.
    case idle
    /// A book is open and audio is being prepared after a command.
    case loading
    case paused
    /// Cloud audio is playing.
    case playing
    /// The buffer ran out and playback waits for cloud audio (not a user pause).
    case waitingForNetwork
    /// The on-device voice is speaking (the app says "On-device voice", 本地语音).
    case onDeviceVoice
    /// The end of the book was reached; the position stays at the end (PLAN 6.11).
    case ended
}

/// The voice that is heard (or will be, on play).
public enum VoiceInUse: Sendable, Equatable {
    case cloud(configID: String, voice: String)
    case onDevice(voiceID: String, name: String)
}

/// What speeds the voice in use can make (design-2 §1.1): the playing voice, or when
/// nothing plays the one that would play next (the cloud voice in use, else the on-device
/// voice). The speed control's range follows it, so an open popover follows a hand-off,
/// an edit or a reorder.
public enum SpeedSupport: Sendable, Hashable {
    /// The voice makes any speed in the range (`PlaybackRate.range`, or less for an
    /// on-device voice whose fastest rate is slower).
    case adjustable(ClosedRange<Double>)
    /// A Fixed Speed voice (an Azure voice with a `:` in its name: MAI, Dragon): it always
    /// speaks at 1x. The stored speed stays the speed of every other voice.
    case fixed

    /// The whole range, which every voice that can change its speed covers.
    public static let full = SpeedSupport.adjustable(PlaybackRate.range)

    /// A cloud voice by its name (`VoiceFingerprint.voice`): Fixed Speed when the name has a
    /// `:`. The same rule as `AzureVoiceConfig.supportsProsody`, which decides whether the
    /// request carries the speed at all (the coordinator does not see `TTSConfig`).
    public static func cloudVoice(named voice: String) -> SpeedSupport {
        voice.contains(":") ? .fixed : .full
    }

    /// The on-device voices, which reach `maximumRate` at most (`LocalVoiceProvider`).
    public static func onDevice(maximumRate: Double) -> SpeedSupport {
        let range = PlaybackRate.range
        let top = maximumRate.isFinite ? min(max(maximumRate, range.lowerBound), range.upperBound) : range.upperBound
        return .adjustable(range.lowerBound...top)
    }

    /// The speed the voice speaks at for a listening speed `rate`: 1 for a Fixed Speed
    /// voice, else `rate` within the range.
    public func speaks(at rate: Double) -> Double {
        switch self {
        case .fixed: PlaybackRate.normal
        case .adjustable(let range): min(max(PlaybackRate.normalized(rate), range.lowerBound), range.upperBound)
        }
    }
}

/// The sentence to highlight (PLAN 6.11): its place in the chapter's display text.
/// Sentences a stored piece has no detected silence between are one unit (PLAN 6.4 rule 3)
/// and are highlighted together: `sentenceIndex` is the unit's first, `utf16Range` spans
/// the unit.
public struct HighlightedSentence: Sendable, Equatable {
    public var chapterIndex: Int
    public var sentenceIndex: Int
    public var utf16Range: Range<Int>

    public init(chapterIndex: Int, sentenceIndex: Int, utf16Range: Range<Int>) {
        self.chapterIndex = chapterIndex
        self.sentenceIndex = sentenceIndex
        self.utf16Range = utf16Range
    }
}

/// The book that is open, as the player shows it.
public struct OpenBook: Sendable, Equatable {
    public var bookID: String
    public var title: String
    public var author: String?
    public var chapterCount: Int

    public init(bookID: String, title: String, author: String?, chapterCount: Int) {
        self.bookID = bookID
        self.title = title
        self.author = author
        self.chapterCount = chapterCount
    }
}

/// The sleep timer while it runs.
public struct SleepTimerStatus: Sendable, Equatable {
    public var setting: SleepTimerSetting
    /// `.minutes`: listening-clock seconds left; nil for the chapter settings.
    public var secondsLeft: TimeInterval?
    /// `.endOfChapter`, `.chapters`: chapter ends still to come, the current one included.
    public var chapterEndsLeft: Int?

    public init(setting: SleepTimerSetting, secondsLeft: TimeInterval? = nil, chapterEndsLeft: Int? = nil) {
        self.setting = setting
        self.secondsLeft = secondsLeft
        self.chapterEndsLeft = chapterEndsLeft
    }
}

/// Everything the player screens observe, in one value (PLAN 10: now playing, sentence for
/// highlight, play state including waiting-for-network and the on-device voice, buffer bar,
/// current voice and health). Published by `PlaybackCoordinator.snapshots()` after every
/// change; the app's `@Observable` model on the main actor assigns it as it comes.
public struct NowPlayingSnapshot: Sendable, Equatable {
    public var book: OpenBook?
    public var chapterIndex: Int?
    public var chapterTitle: String?
    public var sentence: HighlightedSentence?
    public var state: PlayState
    public var voice: VoiceInUse?
    /// The listening speed the user set (`PlaybackRate.range`), whatever the voice in use
    /// can make (`speedSupport`).
    public var rate: Double
    /// What speeds the voice in use can make (design-2 §1.1).
    public var speedSupport: SpeedSupport
    /// Book time of the current chapter, played and in all: seconds of audio at 1x (real
    /// listening seconds times the speed of the audio that plays), so that `elapsed` moves
    /// on at `rate` as the lock screen's does (design-2 §1.7).
    public var chapterElapsedSeconds: TimeInterval
    public var chapterDurationSeconds: TimeInterval?
    /// The buffer bar: `SchedulerEvent.buffer` as last received.
    public var buffer: BufferLevel
    /// The cloud side: `SchedulerEvent.link` as last received.
    public var link: LinkStatus
    public var sleepTimer: SleepTimerStatus?
    /// The last command that failed, until the next command succeeds.
    public var lastError: PlaybackError?

    public init(
        book: OpenBook? = nil, chapterIndex: Int? = nil, chapterTitle: String? = nil,
        sentence: HighlightedSentence? = nil, state: PlayState = .idle, voice: VoiceInUse? = nil,
        rate: Double = PlaybackRate.normal, speedSupport: SpeedSupport = .full, chapterElapsedSeconds: TimeInterval = 0,
        chapterDurationSeconds: TimeInterval? = nil, buffer: BufferLevel = .empty, link: LinkStatus = .initial,
        sleepTimer: SleepTimerStatus? = nil, lastError: PlaybackError? = nil
    ) {
        self.book = book
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.sentence = sentence
        self.state = state
        self.voice = voice
        self.rate = rate
        self.speedSupport = speedSupport
        self.chapterElapsedSeconds = chapterElapsedSeconds
        self.chapterDurationSeconds = chapterDurationSeconds
        self.buffer = buffer
        self.link = link
        self.sleepTimer = sleepTimer
        self.lastError = lastError
    }

    /// Nothing open: what the coordinator starts with.
    public static let idle = NowPlayingSnapshot()
}
