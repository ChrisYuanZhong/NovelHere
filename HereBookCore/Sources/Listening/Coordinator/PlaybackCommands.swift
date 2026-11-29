import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl
import TTSPlanning

/// Where `PlaybackCoordinator.open` starts a book (PLAN 8 `PlayBook`: from 继续 / 本章开头 /
/// 全书开头).
public enum OpenPosition: Sendable, Equatable {
    /// The stored listening position (the book's start when there is none, or when its
    /// chapter's text hash no longer matches: then the start of that chapter).
    case resume
    /// The start of the chapter of the stored listening position.
    case chapterStart
    /// The start of the book: the first chapter to listen to
    /// (`BookOutline.firstChapterToListen(skippingFrontMatter:)`).
    case bookStart
    /// A chapter (TOC, `GoToChapter`).
    case chapter(Int)
    /// A place in the display text (tap a sentence: "从这里朗读"); playback starts at the
    /// sentence that holds it.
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

/// Why a command could not be carried out. Typed; the app localises.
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
}

/// What headphone and steering-wheel next / previous do (PLAN 8, 跳转步长; default 段).
public enum TrackStep: String, Sendable, Hashable, Codable, CaseIterable {
    case sentence
    case paragraph
    case chapter
    /// The 后退 / 前进 step (`ListeningPreferences.stepSeconds`).
    case seekStep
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
    /// "等待云端，多久后改用本地语音" (PLAN 6.7).
    public var localVoiceGrace: LocalVoiceGrace
    /// Playback speed, `PlaybackRate.range`.
    public var rate: Double
    /// The on-device voice the user picked; nil = chosen automatically (PLAN 6.8).
    public var localVoiceID: String?
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    public var trackStep: TrackStep
    /// The 后退 / 前进 step in listening seconds (PLAN 8 default 30 s; M5 makes it a setting).
    public var stepSeconds: TimeInterval
    /// "向后保留": with `.keepAll` what was heard is pinned (`PieceAudioSource.markPlayed`).
    public var behind: BufferSettings.Behind
    /// "暂停后保持就绪" (PLAN 7, default 20 s): the grace window after a pause.
    public var keepReadySeconds: TimeInterval

    public init(
        localVoiceGrace: LocalVoiceGrace = .default, rate: Double = PlaybackRate.normal, localVoiceID: String? = nil,
        speaksChapterTitles: Bool = true, skipsFrontMatter: Bool = true, trackStep: TrackStep = .paragraph,
        stepSeconds: TimeInterval = 30, behind: BufferSettings.Behind = .audioMinutes(15), keepReadySeconds: TimeInterval = 20
    ) {
        self.localVoiceGrace = localVoiceGrace
        self.rate = PlaybackRate.clamped(rate)
        self.localVoiceID = localVoiceID
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.trackStep = trackStep
        self.stepSeconds = stepSeconds
        self.behind = behind
        self.keepReadySeconds = keepReadySeconds
    }
}
