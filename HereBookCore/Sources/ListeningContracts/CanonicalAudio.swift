import Foundation

/// The one PCM format every audio source is converted to before it reaches the renderer
/// (PLAN 6.9): **24,000 Hz, mono, 32-bit float, native byte order**.
///
/// Why this one:
/// - Azure's default output is MP3 at 24 kHz mono (MPEG-2 Layer III: 576 samples in every
///   144-byte, 24 ms frame). Decoding to the same rate needs no resampler, so byte offset,
///   frame, sample and time convert into each other in whole numbers (6,000 bytes =
///   24,000 samples = 1 s). Sentence offsets stay exact and the streamed decode can be
///   compared with a whole-file decode sample for sample (M0 spike h).
/// - Deinterleaved float is the format the engine's nodes process (player -> time-pitch ->
///   mixer), so a buffer is scheduled without a converter; the mixer does the one
///   conversion to the hardware rate.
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
/// it (SSML prosody rate, which Azure documents from 0.5x to 2x) and the renderer plays at 1x.
public enum PlaybackRate {
    public static let range = 0.5...2.0
    public static let normal = 1.0

    /// `rate` inside `range`; anything that is not a number gives `normal`.
    public static func clamped(_ rate: Double) -> Double {
        guard rate.isFinite else { return normal }
        return min(max(rate, range.lowerBound), range.upperBound)
    }
}
