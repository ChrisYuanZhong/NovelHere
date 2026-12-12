import Foundation

/// A voice installed on the device, as the system lists it (PLAN 6.8). Identifiers are
/// stored, never a hard-coded list.
public struct LocalVoice: Sendable, Hashable, Identifiable {
    /// The tiers of PLAN 6.8, ordered: a higher tier is preferred when the app picks a
    /// voice itself. The system reports three, and gives two kinds of voice the value of a
    /// compact one that are worse: `Playback` reads them from the identifier with
    /// `VoiceIdentifierShape`. A super-compact voice (".super-compact." in it) and an
    /// Eloquence voice (it starts with "com.apple.eloquence.", and the system sets no
    /// novelty trait on it) are `superCompact`, the lowest tier.
    public enum Quality: Int, Sendable, Hashable, Comparable, CaseIterable {
        case superCompact
        case compact
        case enhanced
        case premium

        public static func < (lhs: Quality, rhs: Quality) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The system's voice identifier. A voice is always chosen by this, never by language.
    /// A stored identifier can stop existing without the user removing the voice (see
    /// `LocalVoiceProvider`).
    public var id: String
    /// The name exactly as the system reports it.
    public var name: String
    /// BCP 47, e.g. "zh-CN".
    public var language: String
    public var quality: Quality
    /// Listed and selectable, never chosen automatically (PLAN 6.8): the system's novelty
    /// voices (Bells, Zarvox, ...), and, read from the identifier by `Playback`, the
    /// Eloquence voices (Eddy, Flo, Grandma, ...) and the old Mac voices (Fred, Junior,
    /// Kathy, Ralph), which carry no novelty trait.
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
    /// No installed voice has this identifier: it was removed in Settings, or the system
    /// replaced it by another one (see `LocalVoiceProvider`).
    case voiceNotInstalled
    /// The voice produced no audio within the watchdog time. Voices can stay listed but
    /// broken after an OS upgrade (PLAN 6.8): the caller moves to the next voice.
    case producedNoAudio
    /// The text has nothing a voice can say (`SpeakableText`: only whitespace, punctuation,
    /// symbols). Thrown at once, before any voice is asked: the system gives no callback
    /// for such text, and waiting for the watchdog would cost seconds and then blame the
    /// voice. Not a verdict on the voice; the caller passes over the sentence.
    case nothingToSay
}

/// The voices installed on the device (PLAN 6.8).
///
/// Implemented by `Playback` on `AVSpeechSynthesizer.write` and by a scripted fake in tests.
/// Called by `Listening` (the fallback voice) and by the settings screen (list, preview).
///
/// Invariants:
/// - `installedVoices` asks the system every time; nothing is cached across calls, so a
///   voice installed while the app was in Settings appears on the next call.
/// - A stored voice identifier can stop existing although the user removed nothing: the
///   system replaces a voice by another tier of it under a new identifier (measured:
///   com.apple.voice.super-compact.en-US.Samantha became com.apple.voice.compact.en-US.Samantha
///   after its first use, and the old identifier then gave `voiceNotInstalled`). A caller
///   that holds an identifier treats `voiceNotInstalled` as "choose again" (PLAN 6.8: the
///   same voice under its new identifier, `VoiceIdentifierShape.sameVoiceKey`, else the
///   automatic choice), not as a broken voice.
/// - `render(_:voiceID:rate:)` speaks one sentence at the listening speed `rate` (a
///   multiplier of the voice's normal speed, `PlaybackRate.range`; the speed is synthesized,
///   as for cloud audio, and the renderer plays at 1x) and returns the whole sentence as
///   canonical PCM (`CanonicalAudio`), converted from whatever format the voice delivers,
///   with `startSample` 0. Nothing is played and nothing is stored. A speed above
///   `maximumRate` is spoken at `maximumRate`. `render(_:voiceID:)` is the same at 1x.
/// - It throws `LocalVoiceError` as documented there (`nothingToSay` at once, for text
///   with nothing speakable), and `CancellationError` when the calling task is canceled,
///   in which case the synthesis is stopped.
/// - Calls may overlap; each is rendered independently, on a synthesizer of its own.
/// - The system delivers the audio on the main thread, whatever thread asked for it:
///   `render` cannot complete while the main thread is blocked, so it is never waited for
///   synchronously there. (For the implementer: the buffer callback must be a closure made
///   outside any actor isolation. One made inside an actor compiles and then traps on the
///   first buffer, because the system calls it from another executor.)
public protocol LocalVoiceProvider: Sendable {
    func installedVoices() async -> [LocalVoice]
    func render(_ text: String, voiceID: String) async throws -> PCMChunk
    /// One sentence at the listening speed `rate` (design-2 §1.9). The default renders at
    /// the voice's normal speed, for providers that cannot change it (test fakes).
    func render(_ text: String, voiceID: String, rate: Double) async throws -> PCMChunk
    /// The fastest listening speed the voices reach (the measured table's top for the
    /// system voices); the speed control and the coordinator's `SpeedSupport` stop there.
    /// The default is the top of `PlaybackRate.range`.
    var maximumRate: Double { get }
}

extension LocalVoiceProvider {
    public func render(_ text: String, voiceID: String, rate: Double) async throws -> PCMChunk {
        try await render(text, voiceID: voiceID)
    }

    public var maximumRate: Double { PlaybackRate.range.upperBound }
}
