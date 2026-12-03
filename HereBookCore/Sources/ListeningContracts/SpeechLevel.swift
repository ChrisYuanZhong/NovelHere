import Foundation

/// How loud speech is, measured one way for both voices so that the on-device voice can be
/// gain-matched to the cloud voice at a hand-off (PLAN 6.7).
///
/// The level is the RMS, in dBFS (0 dBFS is an RMS of 1.0), over the 20 ms windows whose
/// own RMS is above -50 dBFS, the threshold of the silence detector (`SilenceDetector`).
/// Pauses and the padding Azure appends therefore do not pull the figure down.
///
/// Fed by `AudioCodec`'s analysis pass with every sample of a cloud piece (the result is
/// stored as `PieceTiming.speechLevelDBFS`) and by `Listening`'s coordinator with a
/// rendered on-device sentence. Windows are counted from the first sample added, so the
/// result does not depend on how the samples were cut into chunks.
public struct SpeechLevelMeter: Sendable, Equatable {
    /// 20 ms of canonical audio.
    public static let windowSamples = CanonicalAudio.sampleRate / 50
    public static let silenceThresholdDBFS = -50.0
    /// The largest correction `gain(from:to:)` makes, either way: 12 dB.
    public static let maximumGain: Float = 4

    private var windowSquares = 0.0
    private var windowCount = 0
    private var speechSquares = 0.0
    private var speechSamples = 0

    public init() {}

    public mutating func add(_ samples: [Float]) {
        let threshold = Self.meanSquare(ofDBFS: Self.silenceThresholdDBFS)
        for sample in samples {
            windowSquares += Double(sample) * Double(sample)
            windowCount += 1
            guard windowCount == Self.windowSamples else { continue }
            if windowSquares / Double(windowCount) > threshold {
                speechSquares += windowSquares
                speechSamples += windowCount
            }
            windowSquares = 0
            windowCount = 0
        }
    }

    /// Nil when no whole window was above the threshold: silence, or less than 20 ms.
    public var levelDBFS: Double? {
        guard speechSamples > 0 else { return nil }
        return 10 * log10(speechSquares / Double(speechSamples))
    }

    public static func level(of samples: [Float]) -> Double? {
        var meter = SpeechLevelMeter()
        meter.add(samples)
        return meter.levelDBFS
    }

    /// The linear gain (`RenderItem.gain`) that brings audio measured at `level` to
    /// `target`, held within 1/`maximumGain`...`maximumGain`. 1 when either is unknown.
    public static func gain(from level: Double?, to target: Double?) -> Float {
        guard let level, let target, level.isFinite, target.isFinite else { return 1 }
        let gain = Float(pow(10, (target - level) / 20))
        return min(max(gain, 1 / maximumGain), maximumGain)
    }

    private static func meanSquare(ofDBFS level: Double) -> Double {
        pow(10, level / 10)
    }
}
