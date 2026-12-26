import Foundation
import ListeningContracts

// What the coordinator asks of the app (PLAN 6.9, 7). The audio session, Now Playing,
// remote commands and background tasks are UIKit / AVFAudio / MediaPlayer objects that
// belong to the app target; the coordinator reaches them only through these protocols, and
// tests through fakes that record the calls. The app creates its adapters at launch, not
// in a view, so they exist on a background launch with no window (PLAN 7).

public enum AudioSessionError: Error, Equatable, Sendable {
    /// `setCategory` or `setActive(true)` failed (`OSStatus` or the error's code).
    case activationFailed(code: Int)
}

/// Where the session's audio goes now (`AVAudioSession.currentRoute`'s outputs).
public struct AudioRoute: Sendable, Equatable {
    /// The outputs' kinds, as the diagnostics log records them.
    public var ports: [AudioPort]

    public init(ports: [AudioPort]) {
        self.ports = ports
    }

    /// Audio would be heard from the phone itself (its speaker or receiver), or there is no
    /// output at all.
    public var isPhoneSpeaker: Bool { ports.allSatisfy(\.isPhone) }

    /// The outputs of a conversation (the earpiece, a headset's call profile).
    public var isTwoWay: Bool { ports.contains { $0 == .receiver || $0 == .bluetoothHFP } }
}

/// What the other apps play now, as `AVAudioSession` tells it.
public enum OtherAudio: Int, Sendable, Equatable {
    case none = 0
    /// Only audio that mixes with any app's (a game's ambient sound, a navigation prompt):
    /// a session of the book's own plays beside it.
    case mixable = 1
    /// Audio that wants the output for itself (music, a video): a session of the book's own
    /// stops it, and it stops the book.
    case primary = 2
}

/// The shared audio session.
///
/// Invariants:
/// - `activate` sets category `.playback`, mode `.spokenAudio` and route sharing policy
///   `.default` (the output the listener chose; decision 61's `.longFormAudio` was tried in
///   test build 9 and reverted), and makes the session active; calling it while active with
///   the same `mixesWithOthers` does nothing. `mixesWithOthers` (Play with Other Apps,
///   decision 151): the book plays together with the other apps' audio; the system then
///   gives the Lock Screen and the headphones' buttons to the other app. Without it the
///   other apps' primary audio stops.
/// - `deactivate` is called only on an explicit stop, on closing the book (PLAN 7: never
///   on a pause) and after a sample played while no book holds the session, and lets other
///   apps resume.
/// - Neither traps; `activate` throws instead.
public protocol AudioSessionControlling: Sendable {
    func activate(mixesWithOthers: Bool, diagnostics: any DiagnosticsSink) async throws(AudioSessionError)
    /// Undo a refused automatic mix without activating the interrupted session.
    func restoreExclusiveConfiguration(diagnostics: any DiagnosticsSink) async
    func deactivate(diagnostics: any DiagnosticsSink) async
    /// The current output route.
    func route() async -> AudioRoute
    /// Whether automatic spoken playback should wait for a call or a voice interaction.
    func shouldDeferSpeech() async -> Bool
    /// What the other apps play now.
    func otherAudio() async -> OtherAudio
}

/// What the lock screen, Control Center, AirPods and CarPlay show (PLAN 6.9 Now Playing).
public enum NowPlayingState: String, Sendable, Hashable, CaseIterable {
    case playing
    case paused
    /// Waiting for cloud audio (the iOS 27 NowPlaying framework has an explicit state for it).
    case buffering
    case stopped
}

/// One publication of Now Playing. Times are audio seconds at 1x of the current chapter;
/// with `rate` the system extrapolates the elapsed time between publications.
public struct NowPlayingInfo: Sendable, Equatable {
    public var bookID: String
    public var bookTitle: String
    public var author: String?
    public var chapterTitle: String
    /// The sentence read aloud, or where play resumes, on one line (`NowPlayingLine`): the
    /// fake lyric shown in place of the author (decision 75). Nil while its text is unknown.
    public var sentence: String?
    public var chapterIndex: Int
    public var chapterCount: Int
    /// The book's stored cover (`BookLibrary.coverImageURL`); the adapter loads it once per
    /// book. Nil for a book without one, whose artwork the app's adapter draws from its
    /// title and author (decision 117).
    public var coverImageURL: URL?
    public var elapsedSeconds: TimeInterval
    /// Estimated length of the chapter at 1x; nil when unknown.
    public var durationSeconds: TimeInterval?
    /// The speed while playing, 0 otherwise.
    public var rate: Double
    public var state: NowPlayingState
    /// The on-device voice is speaking (PLAN 6.7 hand-off step 5). The app's players say
    /// so; Now Playing no longer does (decision 75: the artist line is the sentence, or the
    /// book and its author).
    public var isOnDeviceVoice: Bool

    public init(
        bookID: String, bookTitle: String, author: String? = nil, chapterTitle: String, sentence: String? = nil,
        chapterIndex: Int, chapterCount: Int, coverImageURL: URL? = nil, elapsedSeconds: TimeInterval,
        durationSeconds: TimeInterval? = nil, rate: Double, state: NowPlayingState, isOnDeviceVoice: Bool = false
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.author = author
        self.chapterTitle = chapterTitle
        self.sentence = sentence
        self.chapterIndex = chapterIndex
        self.chapterCount = chapterCount
        self.coverImageURL = coverImageURL
        self.elapsedSeconds = elapsedSeconds
        self.durationSeconds = durationSeconds
        self.rate = rate
        self.state = state
        self.isOnDeviceVoice = isOnDeviceVoice
    }
}

/// Now Playing, first on `MPNowPlayingInfoCenter` (PLAN 6.9).
///
/// Invariants: `publish` replaces everything shown; `clear` is called only on an explicit
/// stop and on closing the book (PLAN 7: never on a pause).
public protocol NowPlayingPublishing: Sendable {
    func publish(_ info: NowPlayingInfo) async
    func clear() async
}

/// The remote commands NovelHere handles (PLAN 6.9). The system's skip commands (±N s) are
/// not among them (decision 59): while they are enabled, the lock screen, Control Center,
/// CarPlay and the Dynamic Island draw them in place of previous / next track.
public enum RemoteCommandKind: String, Sendable, Hashable, CaseIterable {
    case play, pause, togglePlayPause, stop
    case nextTrack, previousTrack
    /// Fast-forward and rewind, which cars often send from their physical buttons.
    case seekForward, seekBackward
    case changePlaybackRate
}

/// Which commands are enabled and how they are presented.
public struct RemoteCommandConfiguration: Sendable, Equatable {
    public var enabled: Set<RemoteCommandKind>
    /// The speeds offered on the lock screen; by default the app's own steps, from the
    /// slowest to the fastest of `PlaybackRate.range` (0.5x–2x, which every voice that
    /// changes speed makes). A pick is held to the voice's own range by the coordinator.
    public var supportedRates: [Double]

    public init(
        enabled: Set<RemoteCommandKind> = Set(RemoteCommandKind.allCases),
        supportedRates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    ) {
        self.enabled = enabled
        self.supportedRates = supportedRates
    }
}

/// `MPRemoteCommandCenter`. The app registers its handlers once at launch and forwards
/// every command to `PlaybackCoordinator.handle(.remoteCommand(...))`; the coordinator only
/// says which are enabled.
///
/// Invariant: handlers are never removed, also not on pause (PLAN 7); `configure` changes
/// what is enabled and the rates shown.
public protocol RemoteCommandConfiguring: Sendable {
    func configure(_ configuration: RemoteCommandConfiguration) async
}

public struct BackgroundTaskID: Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
}

/// `UIApplication.beginBackgroundTask` (PLAN 7: one background task after a pause, for the
/// grace window).
///
/// Invariants: `begin` returns nil when the system grants none. The system calls the
/// expiration handler on the main thread shortly before it would end the app; the adapter
/// ends the task inside it at once, then calls `onExpiration` (the coordinator then ends
/// its pause grace). The coordinator ends every task it began (PLAN 7: "never leak a
/// background task").
public protocol BackgroundTaskRunning: Sendable {
    func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID?
    func end(_ task: BackgroundTaskID) async
}
