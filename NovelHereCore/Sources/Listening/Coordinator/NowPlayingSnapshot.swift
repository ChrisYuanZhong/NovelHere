import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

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
    /// The end of the book was reached; the playhead stays on the last sentence while the book
    /// stays open, with no listening position: the end counts as a Stop (PLAN 6.11, decision 91).
    case ended
}

/// The voice that is heard (or will be, on play).
public enum VoiceInUse: Sendable, Equatable {
    case cloud(configID: String, voice: String)
    case onDevice(voiceID: String, name: String)
}

/// What speeds the voice in use can make (design-2 §1.1): the playing voice, or when
/// nothing plays the one that would play next (the cloud voice in use, else the on-device
/// voice). The speed control's range follows it through a hand-off, an edit or a reorder;
/// an open popover keeps the range of the voice it opened on while another voice plays
/// (its commits set that voice's speed).
public enum SpeedSupport: Sendable, Hashable {
    /// The voice makes any speed in the range (`PlaybackRate.range(of:)`: 0.5–2, 0.25–4 for
    /// an OpenAI-compatible voice, or less for an on-device voice whose fastest rate is
    /// slower).
    case adjustable(ClosedRange<Double>)
    /// A Fixed Speed voice (an Azure voice with a `:` in its name: MAI, Dragon): it always
    /// speaks at 1x. The stored speed stays the speed of every other voice.
    case fixed

    /// 0.5–2 (`PlaybackRate.range`), which every voice that can change its speed covers.
    public static let full = SpeedSupport.adjustable(PlaybackRate.range)

    /// A cloud voice by its name (`VoiceFingerprint.voice`): Fixed Speed when the name has a
    /// `:`. The same rule as `AzureVoiceConfig.supportsProsody`, which decides whether the
    /// request carries the speed at all (the coordinator does not see `TTSConfig`).
    public static func cloudVoice(named voice: String) -> SpeedSupport {
        voice.contains(":") ? .fixed : .full
    }

    /// A cloud voice by its fingerprint (`VoiceFingerprint.isFixedSpeed`): every provider's
    /// rule, an OpenAI-compatible server that doesn't take `speed` included (decision 96),
    /// over the provider's own range (`PlaybackRate.range(of:)`).
    public static func cloudVoice(_ fingerprint: VoiceFingerprint) -> SpeedSupport {
        fingerprint.isFixedSpeed ? .fixed : .adjustable(PlaybackRate.range(of: fingerprint))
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
        case .adjustable(let range): PlaybackRate.normalized(rate, in: range)
        }
    }
}

/// The sentence to highlight (PLAN 6.11): its place in the chapter's display text.
/// Sentences a stored piece has no detected silence between are one unit (PLAN 6.4 rule 3)
/// and are highlighted together: `sentenceIndex` is the unit's first, `utf16Range` spans
/// the unit.
///
/// `utf16Range` is in the SHOWN text the coordinator holds (the stored text with the book's
/// text replacements applied, decision 121): right for a reader that shows the same text,
/// and made anew in the snapshot after every change of it. `storedRange` is the same unit
/// in the STORED text, which no replacement moves: a reader converts it with the map of the
/// chapter it displays, so its mark is right also while it still shows the text of before a
/// change, and it is what compares with stored places (a paused mark, a bookmark, a page's
/// stored range).
public struct HighlightedSentence: Sendable, Equatable {
    public var chapterIndex: Int
    public var sentenceIndex: Int
    public var utf16Range: Range<Int>
    public var storedRange: Range<Int>

    /// `storedRange` nil: the same as `utf16Range`, as in a chapter shown as stored.
    public init(chapterIndex: Int, sentenceIndex: Int, utf16Range: Range<Int>, storedRange: Range<Int>? = nil) {
        self.chapterIndex = chapterIndex
        self.sentenceIndex = sentenceIndex
        self.utf16Range = utf16Range
        self.storedRange = storedRange ?? utf16Range
    }
}

/// A sentence as the players and Now Playing show it under the chapter, like a song's
/// lyric line (decision 75): every run of white space (line breaks, the ideographic space
/// that indents a Chinese paragraph) one space, none at the ends; nil when nothing is left.
public enum NowPlayingLine {
    public static func make(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }
}

/// A long `NowPlayingLine` cut into lines shown one after another as the voice reads on
/// (decision 75), each about what one line of the lock screen, a car's display or the
/// compact player's header shows: by default 18 Chinese characters, or the 40 Latin
/// characters as wide (a Chinese character is 2.2 Latin ones wide, the system font's
/// average over English prose), set in Settings → Reading Aloud. Each line is filled: it ends after
/// the word that crosses the width, kept whole even when its end will not show (owner:
/// "it is ok for it to be a bit longer"), or (CJK) at the width, with punctuation and
/// closing quotes kept on the line they follow; at an earlier clause's end only when that
/// leaves the line nearly full.
public enum LyricLines {
    /// A Latin character's width, the unit of a line's width.
    public static let latinWidth = 5
    /// A CJK or fullwidth character's width: 2.2 Latin ones.
    public static let wideWidth = 11
    /// The line width Settings starts with: 18 Chinese characters (owner, measured on
    /// their phone), 40 Latin ones.
    public static let defaultWidth = 18 * wideWidth
    /// The widths Settings offers: 10 to 30 Chinese characters.
    public static let widths = (10 * wideWidth)...(30 * wideWidth)

    /// `line` as lines `width` wide (in `latinWidth` units).
    public static func split(_ line: String, width: Int = defaultWidth) -> [String] {
        let characters = Array(line)
        var lines: [String] = []
        var start = 0
        while start < characters.count {
            while start < characters.count, characters[start] == " " { start += 1 }
            guard start < characters.count else { break }
            let end = lineEnd(from: start, width: width, in: characters)
            lines.append(String(characters[start..<end]).trimmingCharacters(in: .whitespaces))
            start = end
        }
        return lines.filter { !$0.isEmpty }
    }

    /// Where the line that starts at `start` ends.
    private static func lineEnd(from start: Int, width maxWidth: Int, in characters: [Character]) -> Int {
        // The first character past the width, and the last clause end before it.
        var filled = 0
        var index = start
        var clause: (end: Int, filled: Int)?
        while index < characters.count {
            let next = filled + width(of: characters[index])
            if next > maxWidth, index > start { break }
            filled = next
            index += 1
            if index < characters.count, endsClause(before: index, in: characters) { clause = (index, filled) }
        }
        guard index < characters.count else { return index }
        var end = index
        if !isWide(characters[end]), characters[end] != " ", characters[end - 1] != " ", !isWide(characters[end - 1]) {
            // The word that crosses the width stays whole.
            while end < characters.count, characters[end] != " ", !isWide(characters[end]) { end += 1 }
        }
        // No line starts with punctuation or a closing quote.
        while end < characters.count, clauseEnds.contains(characters[end]) || closers.contains(characters[end]) { end += 1 }
        if end == characters.count || endsClause(before: end, in: characters) { return end }
        // A clause's end in the line's last part: its last 40% where a cut would split a
        // Chinese word, its last 20% where it falls between words.
        let share = isWide(characters[index]) ? 0.6 : 0.8
        if let clause, Double(clause.filled) >= Double(maxWidth) * share { return clause.end }
        return end
    }

    /// A clause ends just before `index`: after CJK punctuation, or Latin punctuation
    /// before a space, with any closing quotes after it.
    private static func endsClause(before index: Int, in characters: [Character]) -> Bool {
        var last = index - 1
        while last > 0, closers.contains(characters[last]) { last -= 1 }
        guard clauseEnds.contains(characters[last]) else { return false }
        if clauseEnds.contains(characters[index]) || closers.contains(characters[index]) { return false }
        return isWide(characters[last]) || characters[index] == " "
    }

    private static func width(of character: Character) -> Int {
        isWide(character) ? wideWidth : latinWidth
    }

    static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x1100...0x115F).contains(value) || (0x2E80...0xA4CF).contains(value)
            || (0xAC00...0xD7A3).contains(value) || (0xF900...0xFAFF).contains(value)
            || (0xFE30...0xFE4F).contains(value) || (0xFF00...0xFF60).contains(value)
            || (0xFFE0...0xFFE6).contains(value) || (0x20000...0x3FFFD).contains(value)
    }

    private static let clauseEnds: Set<Character> = ["，", "、", "；", "：", "。", "！", "？", "…", ",", ";", ":", ".", "!", "?"]
    private static let closers: Set<Character> = ["”", "’", "」", "』", "）", "》", "】", ")", "]", "\"", "'"]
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
    /// `.minutes`: listening-clock seconds left, standing still while held (`isCounting`
    /// false); nil for the chapter settings.
    public var secondsLeft: TimeInterval?
    /// `.endOfChapter`, `.chapters`: chapter ends still to come, the current one included.
    public var chapterEndsLeft: Int?
    /// False only while `.minutes` are held: Count Only Listening Time is on and nothing is
    /// heard (decision 119). The countdown stands still at `secondsLeft` then.
    public var isCounting: Bool

    public init(
        setting: SleepTimerSetting, secondsLeft: TimeInterval? = nil, chapterEndsLeft: Int? = nil, isCounting: Bool = true
    ) {
        self.setting = setting
        self.secondsLeft = secondsLeft
        self.chapterEndsLeft = chapterEndsLeft
        self.isCounting = isCounting
    }
}

/// A chapter the listener waits to hear something from (an open, a play, a move to another
/// chapter, the next chapter while listening): the chapter is being made under the book's
/// replacements and pronunciations, which have no time limit (decision 121). The screens say
/// so, because the play state does not change until the chapter comes: a Play that waits
/// would else look like a tap that did nothing. A chapter read while nobody waits to hear
/// it (again after a change of the text while paused, by the sleep timer once it has
/// paused) is not one, until a command of the listener's about that book waits for that
/// read to get out of its way.
public struct ChapterWait: Sendable, Equatable {
    /// The book the chapter is of: the open book, or the one being opened.
    public var bookID: String
    public var chapterIndex: Int
    /// The wait has lasted about a second (as long as the reader waits before it says
    /// "Applying replacements…"): the screens say in words what it waits for.
    public var isLong: Bool

    public init(bookID: String, chapterIndex: Int, isLong: Bool) {
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.isLong = isLong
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
    /// `sentence`'s text on one line (`NowPlayingLine`): the fake lyric the players and Now
    /// Playing show under the chapter (decision 75). Nil while no book is open or the
    /// chapter's text is not loaded.
    public var sentenceText: String?
    /// The line of `sentenceText` being read (`LyricLines`): what Now Playing and the
    /// compact player show of it, one line at a time.
    public var sentenceLine: String?
    public var state: PlayState
    public var voice: VoiceInUse?
    /// The speed the user set for the voice playing now, or the current voice while paused
    /// (`speedVoice`; requests-6 decision 49), within the voice's own range
    /// (`VoiceSpeeds.range(of:)`: 0.5–2, 0.25–4 for an OpenAI-compatible voice), whatever
    /// that voice can make (`speedSupport`).
    public var rate: Double
    /// Whose speed `rate` is: what the player's speed control shows and sets. Nil while no
    /// book is open and no voice is known.
    public var speedVoice: SpeedVoice?
    /// Every voice's own speed, as the coordinator plays with it (for the facade, which
    /// keeps a speed a command set).
    public var speeds: VoiceSpeeds
    /// What speeds the voice in use can make (design-2 §1.1).
    public var speedSupport: SpeedSupport
    /// Book time of the current chapter, played and in all: seconds of audio at 1x (real
    /// listening seconds times the speed of the audio that plays), so that `elapsed` moves
    /// on at `audibleSpeed` as the lock screen's does (design-2 §1.7). Published at
    /// sentence boundaries: between them a clock moves it on by itself.
    public var chapterElapsedSeconds: TimeInterval
    public var chapterDurationSeconds: TimeInterval?
    /// The speed of the audio heard (a download's or the buffer's own speed, the on-device
    /// rate, 1x for a Fixed Speed voice), or of the voice in use while nothing plays: how
    /// fast book time moves on while audio plays, the rate Now Playing publishes.
    public var audibleSpeed: Double
    /// The buffer bar: `SchedulerEvent.buffer` as last received.
    public var buffer: BufferLevel
    /// The cloud side: `SchedulerEvent.link` as last received.
    public var link: LinkStatus
    public var sleepTimer: SleepTimerStatus?
    /// The last command that failed, until the next command succeeds.
    public var lastError: PlaybackError?
    /// Where the audio heard comes from when it is not the current voice and speed: a
    /// download or the Short-term Buffer (requests-6 decision 51; design-3 §8.9's status
    /// line, "From download · Xiaoxiao 1.2×"). Nil while current audio, the on-device voice
    /// or nothing plays.
    public var source: PlayingSource?
    /// The notice after a voice or speed change that will not be heard at once (design-3
    /// §7.4, §8.9 as C7 adapts them). Cleared after `SourceNotice.displaySeconds`, or at once
    /// when the new settings are heard.
    public var notice: SourceNotice?
    /// The id of the last notice whose `SourceNotice.displaySeconds` ran out while what it
    /// says is still true; nil once the new settings are heard, playback stops, another
    /// book opens or a new notice comes. The app keeps that notice up under VoiceOver or
    /// Switch Control until it is dismissed (WCAG 2.2.1), and only that one.
    public var expiredNoticeID: UInt64?
    /// The open book has a listening position (requests-5 decisions 38–41): `sentence` is
    /// where listening resumes, which the reader marks while paused. False for a book opened
    /// to resume that was never listened to (its `sentence` is only where the book starts),
    /// and while no book is open.
    public var hasListeningPosition: Bool
    /// The book whose listening is the active listening progress (decision 91): the one the
    /// Continue actions play and the reader's Play, Pause and Stop act on, in whichever book
    /// the reader shows. The open book, or none; another book only after a launch that could
    /// not open it, or an open of another book whose play failed. Nil when none is: nothing
    /// listened to yet, or stopped, or ended.
    public var activeBookID: String?
    /// The chapter the listener waits to hear something from, once the wait can be noticed
    /// (`ChapterWait`): the chapter an open, a play, a seek or a track step reads, or the
    /// one playback reads while playing (the next chapter, or its chapters again after a
    /// rule change); nil otherwise, also while a chapter is read that nobody waits for
    /// (paused: after a change of the text, for the sleep timer), unless such a command
    /// about its book was given meanwhile. A screen shows it as it is, with no check of its
    /// own. Everything else in the snapshot is as it was before the read: a command has not
    /// been carried out yet. It goes with the snapshot that says the command's result.
    public var chapterWait: ChapterWait?
    /// A play of the book `chapterWait` names is given and not yet carried out: the play
    /// waits for that chapter (decision 121: with no time limit). The book is the open
    /// one, or the one a play names and opens first (`PlaybackCoordinator.play(bookID:at:)`,
    /// the reader's Play), which is not `book` until its chapter has come. The play
    /// state is still the one of before, so by this the app's play buttons offer Pause,
    /// which ends the wait and the read behind it and leaves the book where it was, its
    /// listening position kept (`PlaybackCoordinator.pause`); Stop would end them too, and
    /// take the position with it. False for the wait of a move or an open, which play
    /// nothing by themselves. While audio is heard the state says Pause already (it is
    /// also true then, for a play that goes on to read the next chapter for the queue).
    public var isPlayWaiting = false
    /// A play of the open book is given and not yet carried out, or the system refused it
    /// and it is being tried again: `state` says so only once the audio session and the
    /// engine run, so by this the app's play buttons offer Pause from the tap on. Pause
    /// then ends that play (`PlaybackCoordinator.pause`). False again from the moment such
    /// a Pause is given, and when the play fails. Only the buttons go by it: it is no sign
    /// of a wait, and says nothing of what is listened to.
    public var isPlayStarting = false
    /// While the first mixed restart check is pending, a paused snapshot is
    /// provisional. External controls can keep their last confirmed value.
    public var isCheckingForMix = false
    /// `state` has been `.loading` or `.waitingForNetwork` for long enough to be worth a
    /// word (`PlaybackCoordinator.waitWordShownAfter`); false in any other state.
    public var isWaitWorded = false

    public init(
        book: OpenBook? = nil, chapterIndex: Int? = nil, chapterTitle: String? = nil,
        sentence: HighlightedSentence? = nil, sentenceText: String? = nil, sentenceLine: String? = nil,
        state: PlayState = .idle,
        voice: VoiceInUse? = nil,
        rate: Double = PlaybackRate.normal, speedVoice: SpeedVoice? = nil, speeds: VoiceSpeeds = VoiceSpeeds(),
        speedSupport: SpeedSupport = .full, chapterElapsedSeconds: TimeInterval = 0,
        chapterDurationSeconds: TimeInterval? = nil, audibleSpeed: Double = PlaybackRate.normal,
        buffer: BufferLevel = .empty, link: LinkStatus = .initial,
        sleepTimer: SleepTimerStatus? = nil, lastError: PlaybackError? = nil, source: PlayingSource? = nil,
        notice: SourceNotice? = nil, expiredNoticeID: UInt64? = nil, hasListeningPosition: Bool = false,
        activeBookID: String? = nil, chapterWait: ChapterWait? = nil
    ) {
        self.chapterWait = chapterWait
        self.hasListeningPosition = hasListeningPosition
        self.activeBookID = activeBookID
        self.book = book
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.sentence = sentence
        self.sentenceText = sentenceText
        self.sentenceLine = sentenceLine
        self.state = state
        self.voice = voice
        self.rate = rate
        self.speedVoice = speedVoice
        self.speeds = speeds
        self.speedSupport = speedSupport
        self.chapterElapsedSeconds = chapterElapsedSeconds
        self.chapterDurationSeconds = chapterDurationSeconds
        self.audibleSpeed = audibleSpeed
        self.buffer = buffer
        self.link = link
        self.sleepTimer = sleepTimer
        self.lastError = lastError
        self.source = source
        self.notice = notice
        self.expiredNoticeID = expiredNoticeID
    }

    /// Nothing open: what the coordinator starts with.
    public static let idle = NowPlayingSnapshot()
}

// MARK: - Play First: the status line and the notice (decision 51; design-3 §7.4, §8.9; C7)

/// A fallback as the status line and the notices name it (requests-6 decision 51): a
/// download, by the voice's display name as the download recorded it (its config may be
/// gone), or the Short-term Buffer, by its voice; and the speed the audio was made at.
public struct FallbackAudioLabel: Sendable, Hashable {
    /// A download's or the buffer's.
    public var origin: SourcedCoverage.Origin
    /// "Xiaoxiao": `SourcedCoverage.voiceName`.
    public var voiceName: String
    /// The speed the audio was made at (1 for a Fixed Speed voice).
    public var speed: Double

    public init(origin: SourcedCoverage.Origin, voiceName: String, speed: Double) {
        self.origin = origin
        self.voiceName = voiceName
        self.speed = speed
    }

    /// A download's label.
    public init(downloadID: DownloadID, voiceName: String, speed: Double) {
        self.init(origin: .download(downloadID), voiceName: voiceName, speed: speed)
    }

    /// The download it names; nil for the buffer.
    public var downloadID: DownloadID? {
        if case .download(let id) = origin { return id }
        return nil
    }

    /// It names the Short-term Buffer.
    public var isBuffer: Bool { origin == .buffer }
}

/// Where the audio heard comes from when it is not the current voice and speed.
public enum PlayingSource: Sendable, Hashable {
    /// "From download · Xiaoxiao 1.2×" / "来自离线下载 · Xiaoxiao 1.2×".
    case download(FallbackAudioLabel)
    /// "From short-term buffer · Xiaoxiao 1×" / "来自短期缓冲 · Xiaoxiao 1×".
    case buffer(FallbackAudioLabel)

    /// The source of a fallback with `label`.
    public init(_ label: FallbackAudioLabel) {
        self = label.isBuffer ? .buffer(label) : .download(label)
    }

    public var label: FallbackAudioLabel {
        switch self {
        case .download(let label), .buffer(let label): label
        }
    }
}

/// A brief, non-blocking notice after a voice or speed change whose effect is not heard at
/// once (design-3 §7.4 as C7 adapts it to Play First, requests-6 decision 51). Its button
/// opens Play First.
public struct SourceNotice: Sendable, Hashable, Identifiable {
    /// What changed.
    public enum Change: String, Sendable, Hashable, CaseIterable {
        case speed, voice
    }

    /// Why the cloud can't play while a download plays.
    public enum CannotPlayReason: String, Sendable, Hashable, CaseIterable {
        /// No network path (or only a satellite one).
        case offline
        /// Every cloud voice is out of quota (or its key is refused).
        case outOfQuota
    }

    public enum Kind: Sendable, Hashable {
        /// Downloads rank above Current and a download covers what is next: "Your new speed
        /// starts after the downloaded part." / "新语速将在已下载部分之后生效。" (voice: "Your
        /// new voice starts after the downloaded part." / "新语音将在已下载部分之后生效。").
        case startsAfterDownload(Change)
        /// The Short-term Buffer ranks above Current and covers what is next: "Your new speed
        /// starts after the short-term buffer." (voice: "Your new voice starts after the
        /// short-term buffer.").
        case startsAfterBuffer(Change)
        /// Play First = Current, the cloud can play, and a download made with the settings
        /// before the change covers what is next, so online now buys the new settings and
        /// the download plays only offline: "Your download (%@ %@) plays only offline now.
        /// Online uses your new speed." (voice: "… Online uses your new voice.").
        case downloadBypassed(Change)
        /// The cloud can't play and a download covers what is next: "Offline: playing your
        /// download (%@ %@)." / "Out of quota: playing your download (%@ %@)."
        case playingDownload(CannotPlayReason)
        /// The cloud can't play and the Short-term Buffer covers what is next: "Offline:
        /// playing the short-term buffer (%@ %@)." / "Out of quota: playing the
        /// short-term buffer (%@ %@)."
        case playingBuffer(CannotPlayReason)
    }

    /// One of the next sentences, as the notice decides from it.
    public struct Sentence: Sendable, Hashable {
        /// The fallback that would play it under the new settings when it plays: the first
        /// source other than Current in Play First's order that covers it, ranked within its
        /// source (`ChapterAudio.fallbackPlacement`); nil when none covers it.
        public var fallback: FallbackAudioLabel?
        /// That fallback was made with exactly the new settings (it is current audio then).
        public var fallbackMatchesNewSettings: Bool
        /// A download made with the settings before the change covers it.
        public var previousSettingsDownload: FallbackAudioLabel?

        public init(
            fallback: FallbackAudioLabel?, fallbackMatchesNewSettings: Bool = false,
            previousSettingsDownload: FallbackAudioLabel? = nil
        ) {
            self.fallback = fallback
            self.fallbackMatchesNewSettings = fallbackMatchesNewSettings
            self.previousSettingsDownload = previousSettingsDownload
        }
    }

    /// How long the notice stays in the snapshot. The app keeps it up while VoiceOver or
    /// Switch Control is on (a timed control fails WCAG 2.2.1) until dismissed.
    public static let displaySeconds: TimeInterval = 6
    /// How many of the next spoken sentences decide (design-3 §8.9: "the next three").
    public static let lookahead = 3

    public var kind: Kind
    /// The download or Short-term Buffer named in the text (and heard instead of the new
    /// settings).
    public var fallback: FallbackAudioLabel
    /// Raised for every new notice, so the app tells one notice from the next.
    public var id: UInt64

    public init(kind: Kind, fallback: FallbackAudioLabel, id: UInt64 = 0) {
        self.kind = kind
        self.fallback = fallback
        self.id = id
    }

    /// The notice after `change`, or nil (design-3 §8.9, C7, requests-6 decision 51).
    /// `nextSentences` are the next spoken sentences from the playhead on (at most
    /// `lookahead` are read); the notice shows only when every one of them will not use the
    /// new setting:
    /// 1. A fallback that is not of the new settings covers them, of a source ranked above
    ///    Current: `startsAfterDownload` or `startsAfterBuffer`.
    /// 2. The cloud can't play and such a fallback covers them: `playingDownload` or
    ///    `playingBuffer`, when the reason is known (offline, out of quota); no
    ///    notice for other reasons (the status line still names the fallback).
    /// 3. Downloads rank below Current, the cloud can play, and a download of the settings
    ///    before the change covers them: `downloadBypassed` ("plays only offline now").
    /// Nil when nothing covers them, or when nothing is next.
    public static func after(
        change: Change, order: PlayFirstOrder, cloudCanPlay: Bool, nextSentences: [Sentence],
        cannotPlayReason: CannotPlayReason? = nil, id: UInt64 = 0
    ) -> SourceNotice? {
        let next = Array(nextSentences.prefix(lookahead))
        guard let first = next.first else { return nil }
        let playing = next.map { $0.fallbackMatchesNewSettings ? nil : $0.fallback }
        if let label = playing.first ?? nil, playing.allSatisfy({ $0 != nil }) {
            if order.ranks(label.origin.source, above: .current) {
                return SourceNotice(
                    kind: label.isBuffer ? .startsAfterBuffer(change) : .startsAfterDownload(change), fallback: label, id: id)
            }
            if !cloudCanPlay {
                guard let cannotPlayReason else { return nil }
                return SourceNotice(
                    kind: label.isBuffer ? .playingBuffer(cannotPlayReason) : .playingDownload(cannotPlayReason),
                    fallback: label, id: id)
            }
        }
        if !order.playsDownloadsFirst, cloudCanPlay, let label = first.previousSettingsDownload,
           next.allSatisfy({ $0.previousSettingsDownload != nil }) {
            return SourceNotice(kind: .downloadBypassed(change), fallback: label, id: id)
        }
        return nil
    }
}
