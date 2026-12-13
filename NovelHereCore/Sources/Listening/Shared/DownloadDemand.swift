import CoreModel
import Foundation
import Synchronization
import TTSPlanning

// What the facade's download runner tells the scheduler about the running download, and
// what the scheduler tells back (design-3 §6.1, C14). The persisted words (`DownloadID`,
// `DownloadState`, `DownloadPauseReason`, `DownloadVoiceReason`) and the hold are in
// `TTSPlanning/DownloadHold.swift`, where the database rows can use them too.

/// One voice of a download, with the settings it was frozen with when it took over
/// (design-3 §3.4, §4.1 `downloadVoice`).
public struct DownloadVoice: Sendable, Hashable, Codable {
    /// The config that supplies the key, host, limiter, ledger and health. Its live voice
    /// settings are never used for the download.
    public var configID: String
    /// Shown even after the config is gone.
    public var displayName: String
    /// The frozen `CloudVoiceConfig` as the JSON `downloadVoice.synthesis` stores (no key),
    /// with `serverRate` set for the job speed. Every request of this voice uses it; the
    /// scheduler decodes it once (`SynthesisScheduler.frozenSettings(of:)`) and applies it to
    /// the config (`ConfigRoster.Usable.withFrozenVoice(_:)`).
    public var synthesis: String
    /// What every piece of this voice is stored under.
    public var fingerprint: VoiceFingerprint
    /// Where it took over: the download's start for the starting voice.
    public var from: TextPosition
    public var reason: DownloadVoiceReason

    public init(
        configID: String, displayName: String, synthesis: String, fingerprint: VoiceFingerprint, from: TextPosition,
        reason: DownloadVoiceReason
    ) {
        self.configID = configID
        self.displayName = displayName
        self.synthesis = synthesis
        self.fingerprint = fingerprint
        self.from = from
        self.reason = reason
    }
}

/// The running download, as the scheduler plans it (`SynthesisScheduling.setDownload`).
/// Pushed through the facade's in-order queue; nil when no download runs. One at a time.
public struct DownloadDemand: Sendable, Hashable {
    public var id: DownloadID
    public var bookID: String
    public var start: TextPosition
    /// Exclusive.
    public var end: TextPosition
    /// The checkpoint: the first hole the last pass knew of. The pass scans from here and
    /// skips covered text, so an old cursor costs a scan, never audio.
    public var cursor: TextPosition
    /// Frozen at Download: they decide the sentence set.
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    /// The voice making audio now: its latest `downloadVoice` row.
    public var voice: DownloadVoice
    /// The job speed: fixed when the download starts (1 for a Fixed Speed voice).
    public var speed: Double
    /// The fingerprints of every voice of the download (for holds and playback).
    public var fingerprints: Set<VoiceFingerprint>
    /// Requests may use an expensive (cellular) path. Constrained paths are always allowed
    /// for a download (user-initiated work); satellite-only paths never.
    public var allowsCellular: Bool
    /// A `BGContinuedProcessingTask` is attached: the download takes turns with the playing
    /// book's far-ahead buffer, and failed checks repeat every 5 s in the background.
    public var isTaskAttached: Bool
    /// The app is in the background (for the 5 s check cadence with a task attached).
    public var isInBackground: Bool

    public init(
        id: DownloadID, bookID: String, start: TextPosition, end: TextPosition, cursor: TextPosition,
        speaksChapterTitles: Bool, skipsFrontMatter: Bool, voice: DownloadVoice, speed: Double,
        fingerprints: Set<VoiceFingerprint>, allowsCellular: Bool, isTaskAttached: Bool = false,
        isInBackground: Bool = false
    ) {
        self.id = id
        self.bookID = bookID
        self.start = start
        self.end = end
        self.cursor = min(max(cursor, start), end)
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.voice = voice
        self.speed = speed
        self.fingerprints = fingerprints.union([voice.fingerprint])
        self.allowsCellular = allowsCellular
        self.isTaskAttached = isTaskAttached
        self.isInBackground = isInBackground
    }

    /// The audio this download holds.
    public var hold: DownloadHold {
        DownloadHold(bookID: bookID, fingerprints: fingerprints, start: start, end: end)
    }
}

/// A download as playback may hear it (FINAL v4 Play First, design-3 §7.3): its hold, its
/// voices with the names the status line shows, and when it was made. The facade sends one
/// per download, finished or not, on every change (`SynthesisScheduling.setDownloadSources`);
/// the scheduler builds `ChapterAudio.fallbacks` from them, and under Play First = Downloads
/// leaves the text they cover unbought.
public struct DownloadSource: Sendable, Hashable {
    public var id: DownloadID
    /// What it holds: its book, range and every voice's frozen fingerprint.
    public var hold: DownloadHold
    /// Every voice of the download in order, the starting voice first.
    public var voices: [DownloadVoice]
    /// `download.createdAt`: the last tie-break between downloads, newest first.
    public var madeAt: Date

    public init(id: DownloadID, hold: DownloadHold, voices: [DownloadVoice], madeAt: Date) {
        self.id = id
        self.hold = hold
        self.voices = voices
        self.madeAt = madeAt
    }
}

/// Why a running download sends nothing now (design-3 §6.6). The raw value is what
/// `download.pauseDetail` stores when a background stop came from it.
public enum DownloadWait: String, Sendable, Hashable, Codable, CaseIterable {
    /// No path, or `degraded` after a failed check: "Waiting for internet".
    case offline
    /// The path is expensive and the download may not use cellular data.
    case wifi
    /// iOS says cellular data is off for NovelHere.
    case cellularDenied
    /// `serverTrouble` spacing, loss backoff or the governor: "Trying again soon".
    case unreliable
    /// `rateLimited`: "The service is busy. Trying again at …" (the wake time).
    case rateLimited
    /// Playback needs the link outside `healthy` on the same config.
    case listeningFirst
    /// Quota states and no voice left: "The quota may be used up."
    case quota
    /// `authFailed` / `configError` and no voice left: "The key or region was rejected."
    case rejected
    /// Its config was deleted or turned off: waits for "Continue with …" or the config.
    case voiceRemoved
    /// Cloud consent withdrawn: the roster is empty.
    case consentWithdrawn
    /// The key can't be read before the first unlock.
    case locked
    /// Under 200 MB free, or a sink failed for space.
    case storage
    /// A satellite-only path (`isUltraConstrained`): nothing is sent, not even a check.
    case satellite
    /// The chapter it goes on with is still being made under its book's replacements,
    /// which have no time limit (decision 121): "Applying replacements…". It goes on by
    /// itself when the chapter is there.
    case replacements

    /// The short form for the background card's subtitle and the paused notification
    /// (design-3 §6.6): "No internet", "Service busy" and so on.
    public var shortReason: DownloadShortReason {
        switch self {
        case .offline: .noInternet
        case .wifi, .cellularDenied: .waitingForWiFi
        case .rateLimited: .serviceBusy
        case .unreliable, .listeningFirst: .connectionUnreliable
        case .quota: .quotaUsedUp
        case .rejected, .voiceRemoved, .consentWithdrawn: .voiceUnavailable
        case .locked: .waitingForUnlock
        case .storage: .notEnoughStorage
        case .satellite: .weakConnection
        case .replacements: .applyingReplacements
        }
    }
}

/// The short reasons of design-3 §6.6, for the card's subtitle and the paused notification.
/// `voiceUnavailable`, `waitingForUnlock` and `applyingReplacements` are added for the waits
/// design-3 gives no short form.
public enum DownloadShortReason: String, Sendable, Hashable, Codable, CaseIterable {
    case noInternet, waitingForWiFi, serviceBusy, connectionUnreliable, quotaUsedUp, notEnoughStorage
    case weakConnection, voiceUnavailable, waitingForUnlock, applyingReplacements
}

/// What the scheduler tells the download runner (C14: a stream of its own,
/// `SynthesisScheduling.downloadEvents()`, so `SchedulerEvent`'s exhaustive switches stay).
/// Sent after the flight is settled.
public enum DownloadEvent: Sendable, Hashable {
    /// A piece of the download was stored: the new cursor (the first hole as far as the
    /// pass knows; nil when the pass did not look, as for a download that no longer runs,
    /// and the cursor stays), its TTS characters, the counted characters its request
    /// reserved, its bytes and its listening seconds.
    case stored(DownloadID, cursor: TextPosition?, characters: Int, counted: Int, bytes: Int, seconds: TimeInterval)
    /// Every sentence of the range is covered for its fingerprints (or excluded).
    case covered(DownloadID)
    /// It sends nothing now, for `wait`, until `wakeAt` (listening-clock seconds) or an
    /// event. Sent when the reason changes.
    case waiting(DownloadID, DownloadWait, wakeAt: TimeInterval?)
    /// It plans again after a wait.
    case running(DownloadID)
    /// Its current voice can't go on (`reason` is `.quota`, `.rejected` or `.busy`): the
    /// runner picks the next voice (`DownloadFailover`), writes its row, then pushes the
    /// new demand. Until then the scheduler goes on asking the gate for the current voice,
    /// which sends only what its state allows (a probe on its schedule).
    case needsVoice(DownloadID, configID: String, reason: DownloadVoiceReason)
}

/// A download response still arriving, for the background task's progress (design-3
/// §5.4): its share counts toward the ring before it is stored, capped at 90%.
public struct DownloadInFlight: Sendable, Hashable {
    public var downloadID: DownloadID
    /// TTS characters of the request.
    public var characters: Int
    public var receivedBytes: Int
    /// What the request's audio should come to (its characters at the pace, in bytes).
    public var expectedBytes: Int
    /// Since it was sent. A server that answers only when the whole piece is made (an
    /// OpenAI-compatible one) sends no byte for a long time (decision 97).
    public var elapsedSeconds: TimeInterval
    /// The audio its characters should come to at the pace.
    public var audioSeconds: TimeInterval

    public init(
        downloadID: DownloadID, characters: Int, receivedBytes: Int, expectedBytes: Int, elapsedSeconds: TimeInterval = 0,
        audioSeconds: TimeInterval = 0
    ) {
        self.downloadID = downloadID
        self.characters = max(characters, 0)
        self.receivedBytes = max(receivedBytes, 0)
        self.expectedBytes = max(expectedBytes, 0)
        self.elapsedSeconds = elapsedSeconds.isFinite ? max(elapsedSeconds, 0) : 0
        self.audioSeconds = audioSeconds.isFinite ? max(audioSeconds, 0) : 0
    }
}

/// A lock-protected flag the scheduler reads before starting any download request, so an
/// expiry stops new requests even before the runner's actor hop (design-3 §5.3). Raised by
/// the background task's expiration handler (through `ContinuedTaskEvents.raiseStopFlag`)
/// and by every ordered stop; cleared when a download runs again. One per process, shared
/// by the runner and the scheduler.
public final class DownloadStopFlag: Sendable {
    private let raised = Mutex(false)

    public init() {}

    public var isRaised: Bool { raised.withLock { $0 } }

    public func raise() {
        raised.withLock { $0 = true }
    }

    public func clear() {
        raised.withLock { $0 = false }
    }
}
