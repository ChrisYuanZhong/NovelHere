import AVFAudio
import Foundation
import ListeningContracts

/// The on-device voice's speed as `AVSpeechUtterance.rate` (design-2 §1.9). Apple documents
/// only the limits and the default (0, 1 and 0.5), not what a rate means as a multiplier of
/// the normal speed, so the mapping is measured: one Chinese sentence spoken by the default
/// zh-CN voice at rates 0.00 … 1.00, its speech duration at the default rate divided by its
/// speech duration at each rate (`measure`, the DEBUG launch argument `-NHMeasureLocalRates`).
/// Between measured points the rate is interpolated linearly; above the last one the voice
/// is as fast as it gets (`maxMultiplier`), below the first as slow.
public enum LocalSpeechRate {
    /// A measured point: the utterance rate that speaks `multiplier` times as fast as the
    /// default rate.
    public struct Point: Sendable, Equatable {
        public var multiplier: Double
        public var rate: Float

        public init(multiplier: Double, rate: Float) {
            self.multiplier = multiplier
            self.rate = rate
        }
    }

    /// The measured table, ascending in both columns, the default rate (0.5) at 1x.
    ///
    /// Measured 2026-11-30 in the iOS 27 simulator (iPhone 17) with
    /// `com.apple.voice.super-compact.zh-CN.Tingting`, the 34-character `measurementSentence`,
    /// speech span only (`-NHMeasureLocalRates 1`, check CO1): rates 0.00 … 1.00 in steps of
    /// 0.05, and 0.50 … 0.60 in steps of 0.01, where most listening speeds fall. The voice's
    /// speech lasted 7.684 s at 0.50. Some neighboring rates speak alike (0.15 and 0.20,
    /// 0.30 and 0.35, 0.40 and 0.45, 0.57 and 0.58, 0.90 and 0.95: the voice's own steps);
    /// each such run is one point, at its first rate. The slowest the voice gets is 0.556x
    /// (rate 0), so 0.5x speaks at 0.556x; 2x is rate 0.68. The device's voices are checked
    /// against this curve on the iPhone (design-2 §21). docs/spikes/on-device-voice.md.
    public static let table: [Point] = [
        Point(multiplier: 0.556, rate: 0.00),
        Point(multiplier: 0.589, rate: 0.05),
        Point(multiplier: 0.667, rate: 0.10),
        Point(multiplier: 0.715, rate: 0.15),
        Point(multiplier: 0.770, rate: 0.25),
        Point(multiplier: 0.834, rate: 0.30),
        Point(multiplier: 0.909, rate: 0.40),
        Point(multiplier: 1.000, rate: 0.50),
        Point(multiplier: 1.037, rate: 0.51),
        Point(multiplier: 1.078, rate: 0.52),
        Point(multiplier: 1.182, rate: 0.53),
        Point(multiplier: 1.235, rate: 0.54),
        Point(multiplier: 1.293, rate: 0.55),
        Point(multiplier: 1.356, rate: 0.56),
        Point(multiplier: 1.426, rate: 0.57),
        Point(multiplier: 1.504, rate: 0.59),
        Point(multiplier: 1.590, rate: 0.60),
        Point(multiplier: 1.827, rate: 0.65),
        Point(multiplier: 2.107, rate: 0.70),
        Point(multiplier: 2.486, rate: 0.75),
        Point(multiplier: 2.802, rate: 0.80),
        Point(multiplier: 3.117, rate: 0.85),
        Point(multiplier: 3.514, rate: 0.90),
        Point(multiplier: 4.027, rate: 1.00),
    ]

    /// The fastest speed the table reaches: the multiplier at its last point.
    public static var maxMultiplier: Double { table.last?.multiplier ?? 1 }

    /// The utterance rate for a listening speed: interpolated in `table`, clamped to its
    /// ends (below the first point the first rate, above the last the last rate). A table
    /// that is empty, or a speed that is not a number, gives the default rate.
    public static func utteranceRate(for multiplier: Double, in table: [Point] = table) -> Float {
        guard multiplier.isFinite, let first = table.first, let last = table.last else {
            return AVSpeechUtteranceDefaultSpeechRate
        }
        if multiplier <= first.multiplier { return first.rate }
        if multiplier >= last.multiplier { return last.rate }
        for (lower, upper) in zip(table, table.dropFirst()) where multiplier <= upper.multiplier {
            let span = upper.multiplier - lower.multiplier
            guard span > 0 else { return upper.rate }
            let fraction = (multiplier - lower.multiplier) / span
            return lower.rate + Float(fraction) * (upper.rate - lower.rate)
        }
        return last.rate
    }

    /// True when both columns of `table` rise from point to point.
    public static func isMonotone(_ table: [Point]) -> Bool {
        zip(table, table.dropFirst()).allSatisfy { $0.multiplier < $1.multiplier && $0.rate < $1.rate }
    }

    #if DEBUG
    /// The sentence `measure` speaks by default: about 30 Chinese characters.
    public static let measurementSentence = "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去，时候既然是深冬。"

    /// The rates `measure` tries by default: 0.00, 0.05 … 1.00.
    public static let measuredRates: [Float] = stride(from: 0, through: 100, by: 5).map { Float($0) / 100 }

    /// One rate as measured.
    public struct Measurement: Sendable, Equatable {
        public var rate: Float
        /// The whole rendered sentence, seconds.
        public var totalSeconds: Double
        /// From the first to the last sample above the silence threshold, seconds.
        public var speechSeconds: Double
        /// Speech seconds at the default rate divided by speech seconds at this rate; nil
        /// when the default rate was not measured.
        public var multiplier: Double?
    }

    /// Renders `text` with the voice `voiceID` at each of `rates` (raw utterance rates, the
    /// default rate added when missing) through the same writer playback uses, and returns
    /// what each took, ascending by rate. DEBUG only, for `-NHMeasureLocalRates`; costs no
    /// request. A rate whose render fails is left out.
    public static func measure(
        text: String = measurementSentence, voiceID: String, rates: [Float] = measuredRates, watchdogSeconds: TimeInterval = 10
    ) async throws -> [Measurement] {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else { throw LocalVoiceError.voiceNotInstalled }
        var all = Set(rates)
        all.insert(AVSpeechUtteranceDefaultSpeechRate)
        var measured: [Measurement] = []
        for rate in all.sorted() {
            try Task.checkCancellation()
            let writer = SystemSpeechWriter(text: text, voice: voice, utteranceRate: rate)
            guard let chunk = try? await SpeechRenderSession(writer: writer).run(watchdog: .seconds(watchdogSeconds)) else {
                continue
            }
            measured.append(Measurement(
                rate: rate, totalSeconds: chunk.duration, speechSeconds: speechSeconds(of: chunk.samples), multiplier: nil))
        }
        guard let normal = measured.first(where: { $0.rate == AVSpeechUtteranceDefaultSpeechRate }), normal.speechSeconds > 0
        else { return measured }
        return measured.map { point in
            var point = point
            point.multiplier = point.speechSeconds > 0 ? normal.speechSeconds / point.speechSeconds : nil
            return point
        }
    }

    /// Seconds from the first to the last sample louder than about -46 dBFS.
    static func speechSeconds(of samples: [Float]) -> Double {
        let threshold: Float = 0.005
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              let last = samples.lastIndex(where: { abs($0) > threshold }) else { return 0 }
        return Double(last - first + 1) / Double(CanonicalAudio.sampleRate)
    }
    #endif
}
