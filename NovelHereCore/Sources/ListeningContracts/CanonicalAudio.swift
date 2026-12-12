import CoreModel
import Foundation
import TTSConfig

/// The one PCM format every audio source is converted to before it reaches the renderer
/// (PLAN 6.9): **24,000 Hz, mono, 32-bit float, native byte order**.
///
/// Why this one:
/// - Azure's default output is MP3 at 24 kHz mono (MPEG-2 Layer III: 576 samples in every
///   144-byte, 24 ms frame). Decoding to the same rate needs no resampler, so byte offset,
///   frame, sample and time convert into each other in whole numbers (6,000 bytes =
///   24,000 samples = 1 s). Sentence offsets stay exact and the streamed decode can be
///   compared with a whole-file decode sample for sample (M0 spike h).
/// - Deinterleaved float is the format the engine's nodes process (player -> mixer), so a
///   buffer is scheduled without a converter; the mixer does the one conversion to the
///   hardware rate.
/// - It costs 96 KB per second: a 30 s decode window is 2.9 MB. 16-bit integers would halve
///   that and put a conversion in front of every scheduled buffer.
///
/// Who produces it: `AudioCodec` (from MP3; a stream at another rate is resampled there)
/// and `Playback` (from an on-device voice's own format). Who consumes it: `Playback`'s
/// renderer through `PCMSource`.
public enum CanonicalAudio {
    public static let sampleRate = 24_000
    public static let channelCount = 1

    /// Samples in `seconds` of audio, to the nearest sample. Negative and non-finite
    /// values give 0.
    public static func sampleCount(forSeconds seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds * Double(sampleRate)).rounded())
    }

    /// Seconds of audio in `samples` samples, at 1x.
    public static func seconds(forSamples samples: Int) -> TimeInterval {
        Double(max(samples, 0)) / Double(sampleRate)
    }
}

/// A run of canonical PCM samples (`CanonicalAudio`) and where it lies in its item.
/// `AVAudioPCMBuffer` is not `Sendable`; this is what crosses actors instead. The renderer
/// copies it into a buffer of its own.
public struct PCMChunk: Sendable, Equatable {
    /// Index of `samples[0]`, counted from the start of the piece (or of the rendered
    /// sentence) the chunk belongs to. Sentence offsets are stored against this timeline.
    public var startSample: Int
    /// Mono samples, nominally in -1...1.
    public var samples: [Float]

    public init(startSample: Int = 0, samples: [Float]) {
        self.startSample = startSample
        self.samples = samples
    }

    /// One past the last sample.
    public var endSample: Int { startSample + samples.count }

    public var isEmpty: Bool { samples.isEmpty }

    /// Seconds of audio at 1x.
    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }

    /// The part of the chunk that lies inside `range` (indices on the item's timeline);
    /// nil when nothing does. The renderer uses it to stop an item at an end sample.
    public func clipped(to range: Range<Int>) -> PCMChunk? {
        let lower = max(range.lowerBound, startSample)
        let upper = min(range.upperBound, endSample)
        guard lower < upper else { return nil }
        return PCMChunk(startSample: lower, samples: Array(samples[(lower - startSample)..<(upper - startSample)]))
    }
}

/// Limits of the listening speed. The speed is a synthesis setting: cloud audio is made at
/// it (Azure's SSML prosody rate, documented from 0.5x to 2x; the OpenAI API's `speed`,
/// 0.25x to 4x) and the renderer plays at 1x.
///
/// Every way a speed comes in (slider, steppers, VoiceOver, Siri, the lock screen, the
/// stored value at load) goes through `normalized`, so the same speed always gives the same
/// `ssmlRate` and the same fingerprint text (design-2 §1.2). Each voice holds its speed to
/// its own range (`range(of:)`): `VoiceSpeeds`, `SpeedSupport` and
/// `CloudVoiceConfig.atSpeed` apply it.
public enum PlaybackRate {
    /// The speeds every voice that changes speed makes: Azure's prosody rate, the on-device
    /// voices' cap, the lock screen's and Siri's presets.
    public static let range = 0.5...2.0
    /// The widest range a voice makes (an OpenAI-compatible voice's 0.25–4): what `clamped`
    /// and `normalized` hold a stored or commanded speed to. A voice's own limit is
    /// `range(of:)`.
    public static let widestRange = 0.25...4.0
    public static let normal = 1.0
    /// The grid every speed is rounded to.
    public static let step = 0.05

    /// The speeds the voice of `voice` makes (`CloudVoiceConfig.speedRange(ofFamily:)`):
    /// 0.25–4 for an OpenAI-compatible voice, 0.5–2 for any other.
    public static func range(of voice: VoiceFingerprint) -> ClosedRange<Double> {
        CloudVoiceConfig.speedRange(ofFamily: voice.serviceFamily)
    }

    /// `rate` inside `widestRange`; anything that is not a number gives `normal`.
    public static func clamped(_ rate: Double) -> Double {
        guard rate.isFinite else { return normal }
        return min(max(rate, widestRange.lowerBound), widestRange.upperBound)
    }

    /// `rate` clamped to `widestRange`, then rounded to the 0.05 grid as
    /// `(x * 20).rounded() / 20`, so 1.333 gives 1.35 and the result is `==` the literal.
    /// NaN and infinities give `normal`.
    public static func normalized(_ rate: Double) -> Double {
        guard rate.isFinite else { return normal }
        return (clamped(rate) * 20).rounded() / 20
    }

    /// `normalized(rate)` held to `range`: a voice's own speed within that voice's limits.
    public static func normalized(_ rate: Double, in range: ClosedRange<Double>) -> Double {
        min(max(normalized(rate), range.lowerBound), range.upperBound)
    }

    /// The SSML prosody rate of `rate` (after `normalized`): nil at 1x, where no markup is
    /// sent (Azure bills it), else the multiplier with two decimals in the POSIX locale, so
    /// a decimal comma never reaches the request: 1.35 → "1.35", 0.75 → "0.75", 2 → "2.00",
    /// 0.25 → "0.25", 4 → "4.00".
    public static func ssmlRate(_ rate: Double) -> String? {
        let value = normalized(rate)
        guard value != normal else { return nil }
        let hundredths = Int((value * 100).rounded())
        let fraction = hundredths % 100
        return "\(hundredths / 100)." + (fraction < 10 ? "0\(fraction)" : "\(fraction)")
    }
}

extension CloudVoiceConfig {
    /// The voice as it is asked at the listening speed `rate`: the speed on the 0.05 grid
    /// within the voice's own range (`speedRange`), as `PlaybackRate.ssmlRate`, for a voice
    /// that `supportsSpeed`; none for a Fixed Speed voice or at 1×. The one conversion the
    /// roster, downloads, samples and the editors share, so they agree on the fingerprint
    /// and an Azure voice is never asked past 2×.
    public func atSpeed(_ rate: Double) -> CloudVoiceConfig {
        withServerRate(PlaybackRate.ssmlRate(PlaybackRate.normalized(rate, in: speedRange)))
    }
}
