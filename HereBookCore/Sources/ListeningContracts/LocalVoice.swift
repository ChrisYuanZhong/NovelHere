import Foundation

/// A voice installed on the device, as the system lists it (PLAN 6.8). Identifiers are
/// stored, never a hard-coded list.
public struct LocalVoice: Sendable, Hashable, Identifiable {
    /// The tiers of PLAN 6.8, ordered: a higher tier is preferred when the app picks a
    /// voice itself. The system reports three; it gives a super-compact voice the same
    /// value as a compact one, so `Playback` tells the two apart by the identifier
    /// (".super-compact." in it), the one place that reads an identifier's shape.
    public enum Quality: Int, Sendable, Hashable, Comparable, CaseIterable {
        case superCompact
        case compact
        case enhanced
        case premium

        public static func < (lhs: Quality, rhs: Quality) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The system's voice identifier. A voice is always chosen by this, never by language.
    public var id: String
    /// The name exactly as the system reports it.
    public var name: String
    /// BCP 47, e.g. "zh-CN".
    public var language: String
    public var quality: Quality
    /// Novelty and Eloquence voices: listed, never chosen automatically.
    public var isNovelty: Bool

    public init(id: String, name: String, language: String, quality: Quality, isNovelty: Bool = false) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.isNovelty = isNovelty
    }
}

public enum LocalVoiceError: Error, Equatable, Sendable {
    /// No installed voice has this identifier (it was removed in Settings).
    case voiceNotInstalled
    /// The voice produced no audio within the watchdog time. Voices can stay listed but
    /// broken after an OS upgrade (PLAN 6.8): the caller moves to the next voice.
    case producedNoAudio
}

/// The voices installed on the device (PLAN 6.8).
///
/// Implemented by `Playback` on `AVSpeechSynthesizer.write` and by a scripted fake in tests.
/// Called by `Listening` (the fallback voice) and by the settings screen (list, preview).
///
/// Invariants:
/// - `installedVoices` asks the system every time; nothing is cached across calls, so a
///   voice installed while the app was in Settings appears on the next call.
/// - `render` speaks one sentence at the voice's normal rate (speed is the renderer's
///   time-pitch, as for cloud audio) and returns the whole sentence as canonical PCM
///   (`CanonicalAudio`), converted from whatever format the voice delivers, with
///   `startSample` 0. Nothing is played and nothing is stored.
/// - It throws `LocalVoiceError` as documented there, and `CancellationError` when the
///   calling task is cancelled, in which case the synthesis is stopped.
/// - Calls may overlap; each is rendered independently, on a synthesizer of its own.
/// - The system delivers the audio on the main thread, whatever thread asked for it:
///   `render` cannot complete while the main thread is blocked, so it is never waited for
///   synchronously there. (For the implementer: the buffer callback must be a closure made
///   outside any actor isolation. One made inside an actor compiles and then traps on the
///   first buffer, because the system calls it from another executor.)
public protocol LocalVoiceProvider: Sendable {
    func installedVoices() async -> [LocalVoice]
    func render(_ text: String, voiceID: String) async throws -> PCMChunk
}
