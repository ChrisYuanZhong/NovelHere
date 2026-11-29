import CoreModel
import Foundation
import TTSPlanning

/// A sentence of a book: an index into `PreparedChapter.sentences` of one chapter.
public struct SentencePosition: Sendable, Hashable, Comparable, Codable {
    public var chapterIndex: Int
    public var sentenceIndex: Int

    public init(chapterIndex: Int, sentenceIndex: Int) {
        self.chapterIndex = chapterIndex
        self.sentenceIndex = sentenceIndex
    }

    public static func < (lhs: SentencePosition, rhs: SentencePosition) -> Bool {
        (lhs.chapterIndex, lhs.sentenceIndex) < (rhs.chapterIndex, rhs.sentenceIndex)
    }
}

/// Where the on-device voice is while it speaks (PLAN 6.7 hand-off), in the terms of
/// `HandoffPlanner.LocalPlayhead`.
public struct LocalVoicePlayhead: Sendable, Equatable {
    /// The sentence being spoken.
    public var sentence: SentencePosition
    /// Wall-clock seconds until the on-device voice finishes it, at the current speed.
    public var remainingSeconds: TimeInterval
    /// Wall-clock seconds the on-device voice needs per character at the current speed,
    /// measured on the sentences it has rendered (an estimate before the first).
    public var secondsPerCharacter: TimeInterval

    public init(sentence: SentencePosition, remainingSeconds: TimeInterval, secondsPerCharacter: TimeInterval) {
        self.sentence = sentence
        self.remainingSeconds = max(remainingSeconds, 0)
        self.secondsPerCharacter = max(secondsPerCharacter, 0)
    }

    /// The planner's form, for the chapter of `sentence`.
    public var handoffPlayhead: HandoffPlanner.LocalPlayhead {
        HandoffPlanner.LocalPlayhead(
            sentence: sentence.sentenceIndex, remainingSeconds: remainingSeconds, secondsPerCharacter: secondsPerCharacter)
    }
}

/// What playback is doing, as the coordinator tells the scheduler. It decides whether any
/// cloud audio is needed at all (PLAN 6.7 rule 2 "When checks run at all").
public enum ListeningActivity: Sendable, Equatable {
    /// No book is open, or playback was stopped.
    case idle
    /// Paused by the user, an interruption or the sleep timer: nothing is needed.
    case paused
    /// Cloud audio is audible.
    case playing
    /// The buffer ran out and playback waits for cloud audio (PLAN 6.7: not a user pause;
    /// checks keep running). `since` is on the `ListeningClock`.
    case waitingForNetwork(since: TimeInterval)
    /// The on-device voice is audible, for a range the cloud has not delivered.
    case localVoice(LocalVoicePlayhead)

    /// Audio is audible (`AudioDemand.isPlaying`).
    public var isAudible: Bool {
        switch self {
        case .playing, .localVoice: true
        case .idle, .paused, .waitingForNetwork: false
        }
    }

    public var isWaitingForNetwork: Bool {
        if case .waitingForNetwork = self { return true }
        return false
    }

    /// The on-device voice's playhead while it speaks.
    public var localVoice: LocalVoicePlayhead? {
        if case .localVoice(let playhead) = self { return playhead }
        return nil
    }

    /// Playback wants audio at all: audible or waiting for it.
    public var wantsAudio: Bool { isAudible || isWaitingForNetwork }
}

/// The voice the listener asked for (PLAN 8 `SwitchVoice`).
public enum VoicePreference: String, Sendable, Hashable, Codable, CaseIterable {
    /// The online list as the user ordered it, walked by the rules of PLAN 5.4.
    case automatic
    /// Back to the top of the online list now, as far as its configs are usable.
    case primaryCloud
    /// One step down the online list from the config in use, held until another choice.
    case nextCloud
    /// The on-device voice for everything; no cloud request for playback.
    case onDevice
}

/// The coordinator's view of playback, as the scheduler takes it (`SynthesisScheduling.update`).
/// Sent whenever one of its fields changes; at least at every sentence boundary, every
/// command and every change of activity. A value, so nothing is shared.
public struct ListeningDemand: Sendable, Equatable {
    /// The open book; nil when none is (then `activity` is `.idle` and nothing is planned).
    public var bookID: String?
    /// The sentence playback is in, or will start at.
    public var playhead: SentencePosition
    /// Audio seconds at 1x already heard from the start of the playhead sentence
    /// (`AheadPlanner.Demand.playheadAudioOffset`). The coordinator highlights a unit of a
    /// stored piece (sentences the aligner could not part) from its first sentence, so the
    /// figure may pass that sentence's own length.
    public var playedSecondsInSentence: TimeInterval
    public var activity: ListeningActivity
    /// Playback speed, `PlaybackRate.range`.
    public var rate: Double
    /// Listening seconds played since the last seek, cold start or voice switch; 0 until
    /// audio starts (`AheadPlanner.Demand.stayedSeconds`).
    public var stayedSeconds: TimeInterval
    /// Raised by one for every seek, skip, chapter change, sentence tap and cold start: the
    /// scheduler hands the new playhead to its `SeekDebouncer` when this changes, and only
    /// then. Ordinary progress from sentence to sentence keeps it.
    public var seekGeneration: UInt64
    /// "上一句" was pressed at the current seek target (PLAN 6.2 back-fill on demand).
    public var previousSentenceRequested: Bool
    public var voice: VoicePreference
    /// "Chapter titles are spoken" (PLAN 6.11): both sides read sentences through
    /// `PreparedChapter.sentences(speakingTitle:)` with it.
    public var speaksChapterTitles: Bool
    /// "Front matter is skipped" (PLAN 6.11): both sides go on through
    /// `BookOutline.chapterToListen(after:skippingFrontMatter:)` with it.
    public var skipsFrontMatter: Bool

    public init(
        bookID: String?, playhead: SentencePosition, playedSecondsInSentence: TimeInterval = 0,
        activity: ListeningActivity, rate: Double = 1, stayedSeconds: TimeInterval = 0, seekGeneration: UInt64 = 0,
        previousSentenceRequested: Bool = false, voice: VoicePreference = .automatic,
        speaksChapterTitles: Bool = true, skipsFrontMatter: Bool = true
    ) {
        self.bookID = bookID
        self.playhead = playhead
        self.playedSecondsInSentence = max(playedSecondsInSentence, 0)
        self.activity = activity
        self.rate = rate
        self.stayedSeconds = max(stayedSeconds, 0)
        self.seekGeneration = seekGeneration
        self.previousSentenceRequested = previousSentenceRequested
        self.voice = voice
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
    }

    /// Nothing open, nothing wanted: what the scheduler starts with.
    public static let idle = ListeningDemand(
        bookID: nil, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), activity: .idle)
}
