import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl
import TTSPlanning

/// Where `PlaybackCoordinator.open` starts a book (PLAN 8 `PlayBook`: from 继续 / 本章开头 /
/// 全书开头).
public enum OpenPosition: Sendable, Equatable {
    /// The stored listening position (when its chapter's text hash no longer matches: the
    /// start of that chapter); the reading progress when there is none (the reader's place in
    /// the book, else its reading position), else the book's start (decision 68). Only this
    /// start and `readingProgress` open a book with no listening position; every other is
    /// one, written at once.
    case resume
    /// The reading progress (the reader's place in the book, else its reading position),
    /// else the book's start, whatever listening position the book has: opened as a book
    /// with none (decision 68), so nothing is written before a play, which writes one once
    /// audio starts. Audiobook Continue with no active listening progress (decision 91).
    case readingProgress
    /// The start of the chapter of the stored listening position, else of the reading
    /// progress.
    case chapterStart
    /// The start of the book: the first chapter to listen to
    /// (`BookOutline.firstChapterToListen(skippingFrontMatter:)`).
    case bookStart
    /// A chapter (TOC, `GoToChapter`).
    case chapter(Int)
    /// A place in the text (tap a sentence: "从这里朗读"), in STORED coordinates (decision
    /// 118: the reader converts with the map of the chapter it displays); playback starts at
    /// the sentence that holds it.
    case text(TextPosition)
}

/// What `play()` committed to (PLAN 8: `perform()` returns once playback is committed —
/// session active, engine running, first buffer scheduled — within 5 s). The source order
/// is stored cloud audio, then a cloud request under the grace setting, then the on-device
/// voice.
public enum PlayStart: Sendable, Equatable {
    /// Stored (or arriving) cloud audio is queued at the playhead.
    case cloudAudio
    /// Nothing is stored at the playhead; cloud audio is being asked for and playback
    /// waits for it (`PlayState.waitingForNetwork`), with the grace before the on-device
    /// voice running.
    case waitingForCloud
    /// The on-device voice speaks from the playhead.
    case onDeviceVoice
}

/// Why a command could not be carried out. Typed; the app localizes.
public enum PlaybackError: Error, Equatable, Sendable {
    /// The command needs an open book.
    case noBookOpen
    /// The book's text cannot be served (`BookTextError`).
    case bookUnavailable(BookTextError)
    /// The audio session could not be activated: playback stays paused (PLAN 7).
    case sessionActivationFailed(code: Int)
    /// The renderer could not build its graph or start: playback stays paused (PLAN 7).
    case renderer(RendererError)
    /// No cloud audio can come and no on-device voice is installed.
    case noVoiceAvailable
    /// The command waited for a chapter (decision 121: a chapter has no time limit), and a
    /// later command of the listener's took its place: Pause, Stop, Close, another play,
    /// open or move. Nothing failed, so nobody is told: no alert, no error text, no spoken
    /// failure. Only ever thrown to the command's caller; never a snapshot's `lastError`.
    case gaveWay
}

/// The options of PLAN 8's `Navigate` shortcut ("Audiobook go back", "听书上一章"): short
/// named moves, the step sizes coming from the settings (`StepSettings`), never from what
/// is said. The full player's go-back and go-forward buttons make the same moves with the
/// buttons' steps (requests-9).
public enum NavigateAction: String, Sendable, Hashable, CaseIterable {
    /// 后退 / 前进 (Go Back / Go Forward): the source's Go Back / Go Forward step
    /// (`StepSettings.goStep(_:)`).
    case goBack, goForward
    /// 跳回 / 跳过 (Jump Back / Jump Forward; the raw values keep the old "Big Step" name, so
    /// shortcuts saved earlier keep working): the source's Jump step
    /// (`StepSettings.jumpStep(_:)`).
    case bigStepBack, bigStepForward
    /// 上一句 / 下一句; 重听本句 is the start of the sentence playing.
    case lastSentence, nextSentence, repeatSentence
    case lastParagraph, nextParagraph
    case lastChapter, nextChapter

    /// The seek the action makes with `source`'s steps (the buttons' or Siri's); the moves
    /// by one sentence, paragraph or chapter are the same from every source.
    public func request(with steps: StepSettings, from source: StepSource) -> SeekRequest {
        switch self {
        case .goBack: steps.goStep(source).request(.backward)
        case .goForward: steps.goStep(source).request(.forward)
        case .bigStepBack: steps.jumpStep(source).request(.backward)
        case .bigStepForward: steps.jumpStep(source).request(.forward)
        case .lastSentence: SeekRequest(amount: 1, unit: .sentence, direction: .backward)
        case .nextSentence: SeekRequest(amount: 1, unit: .sentence, direction: .forward)
        case .repeatSentence: SeekRequest(amount: 0, unit: .sentence, direction: .backward)
        case .lastParagraph: SeekRequest(amount: 1, unit: .paragraph, direction: .backward)
        case .nextParagraph: SeekRequest(amount: 1, unit: .paragraph, direction: .forward)
        case .lastChapter: SeekRequest(amount: 1, unit: .chapter, direction: .backward)
        case .nextChapter: SeekRequest(amount: 1, unit: .chapter, direction: .forward)
        }
    }
}

/// An audio-affecting change made outside the player, for `PlaybackCoordinator.retune`
/// (design-2 §8.3).
public enum RetuneReason: Sendable, Equatable {
    /// A cloud voice was edited so that its fingerprint changes (voice, speed, pitch, style,
    /// style strength, role, speaking language, quality). `revision` is the facade's config
    /// revision, raised for this edit; the configs it pushes next carry the same.
    /// `previousFingerprint`: the edited config's fingerprint before the edit, at its speed
    /// before the edit. The current sentence restarts when that is the voice playing (the
    /// edited config, or another config with the same fingerprint: requests-6 decision 52);
    /// without it, when the config playing is `configID`.
    case voiceEdit(configID: String, revision: UInt64, previousFingerprint: VoiceFingerprint? = nil)
}

/// The sleep timer (PLAN 6.9: minutes, end of chapter, N chapters; short fade-out).
public enum SleepTimerSetting: Sendable, Equatable {
    case minutes(Int)
    case endOfChapter
    /// Stop at the end of the N-th chapter counted from the current one (1 = end of chapter).
    case chapters(Int)
}

/// The settings that steer playback. The facade reads them from `Storage.ListeningSettings`
/// and hands them over at launch and after every change (`PlaybackCoordinator.apply`).
public struct ListeningPreferences: Sendable, Equatable {
    /// "等待服务器语音，多久后改用本地语音" (PLAN 6.7) when the buffer runs out (缓冲用尽时): a wait
    /// while playing on (the buffer running out while listening, the next chapter, a resume
    /// at an interruption's end), not one after a command of the listener.
    public var localVoiceGrace: LocalVoiceGrace
    /// The same after a command of the listener (播放或跳转时, When You Play or Jump,
    /// decision 84): a Play, a move of the playhead (a seek, Play from Here, a step, a
    /// chapter jump, Previous / Next) or a change of speed or voice, with nothing stored
    /// where it starts, until the command's first audio is heard.
    public var playStartGrace: LocalVoiceGrace
    /// Fall Back to On-Device Voice (decision 97, default on). Off: while cloud audio is
    /// expected, both waits count as `never` (the on-device voice never stands in, a server
    /// that can't be reached is waited for); it still reads when no cloud voice can be used
    /// (`CloudOutlook.unavailable`).
    public var fallsBackToOnDeviceVoice: Bool
    /// Every voice's own speed (requests-6 decision 49), each on the 0.05 grid within the
    /// voice's own range (`VoiceSpeeds.range(of:)`: 0.5–2, 0.25–4 for an OpenAI-compatible
    /// voice).
    public var speeds: VoiceSpeeds
    /// The on-device voice the user picked; nil = chosen automatically (PLAN 6.8).
    public var localVoiceID: String?
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    /// 跳转步长 (PLAN 8): the buttons' and Siri's 后退 / 前进 and 跳回 / 跳过 (requests-9).
    public var steps: StepSettings
    /// Short Sentences (decision 92): the sentences and paragraphs steps back pass over.
    public var shortUnits: ShortUnitSkipping
    /// "暂停后保持就绪" (PLAN 7, default 20 s): the grace window after a pause.
    public var keepReadySeconds: TimeInterval
    /// Play First / 优先播放 (requests-6 decision 51): the order of Current, Short-term
    /// Buffer and Downloads. A source above Current plays first wherever it covers; one
    /// below it only after the grace or while the cloud can't play.
    public var playFirstOrder: PlayFirstOrder
    /// Resume After Short Interruptions (requests-8 decision 60, default off): an
    /// interruption of at most `PlaybackCoordinator.briefInterruptionSeconds` that ends
    /// without the system's recommendation resumes anyway, unless the audio would play from
    /// the phone itself.
    public var resumesAfterBriefInterruptions: Bool
    /// Show Sentence as Lyrics (decision 75, default on): Now Playing's artist line is the
    /// sentence read aloud, published again at each sentence; off, the author.
    public var showsSentenceLyrics: Bool
    /// Line Length (decision 75): a long sentence's lines are this wide (`LyricLines`).
    public var lyricLineWidth: Int
    /// Count Only Listening Time (decision 119, default off): a minutes sleep timer counts
    /// down only while audio plays out (`PlaybackCoordinator.isPlayingOut`) and holds its
    /// time left otherwise; off, it runs on the clock whether audio plays or not. Turning it
    /// while a timer runs keeps the time left.
    public var sleepTimerCountsListeningOnly: Bool
    /// Play with Other Apps (decision 151, default off): while another app plays music or a
    /// video the book plays together with it; alone, it has the output to itself.
    public var playsWithOtherApps: Bool
    /// Book Volume (decision 151), in decibels: how loud the book is beside the other app.
    /// It counts only with `playsWithOtherApps`.
    public var bookVolume: Double

    public init(
        localVoiceGrace: LocalVoiceGrace = .default, playStartGrace: LocalVoiceGrace = .playStartDefault,
        fallsBackToOnDeviceVoice: Bool = true, speeds: VoiceSpeeds = VoiceSpeeds(), localVoiceID: String? = nil,
        speaksChapterTitles: Bool = true, skipsFrontMatter: Bool = false, steps: StepSettings = StepSettings(),
        shortUnits: ShortUnitSkipping = .default,
        keepReadySeconds: TimeInterval = 20,
        playFirstOrder: PlayFirstOrder = .default, resumesAfterBriefInterruptions: Bool = false,
        showsSentenceLyrics: Bool = true, lyricLineWidth: Int = LyricLines.defaultWidth,
        sleepTimerCountsListeningOnly: Bool = false,
        playsWithOtherApps: Bool = false, bookVolume: Double = 0
    ) {
        self.localVoiceGrace = localVoiceGrace
        self.playStartGrace = playStartGrace
        self.fallsBackToOnDeviceVoice = fallsBackToOnDeviceVoice
        self.speeds = speeds
        self.localVoiceID = localVoiceID
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.steps = steps
        self.shortUnits = shortUnits
        self.keepReadySeconds = keepReadySeconds
        self.playFirstOrder = playFirstOrder
        self.resumesAfterBriefInterruptions = resumesAfterBriefInterruptions
        self.showsSentenceLyrics = showsSentenceLyrics
        self.lyricLineWidth = lyricLineWidth
        self.sleepTimerCountsListeningOnly = sleepTimerCountsListeningOnly
        self.playsWithOtherApps = playsWithOtherApps
        self.bookVolume = bookVolume
    }

    /// What the renderer adds to the book's level (`AudioRenderer.setBoost`).
    var boost: Double? { playsWithOtherApps ? bookVolume : nil }
}
