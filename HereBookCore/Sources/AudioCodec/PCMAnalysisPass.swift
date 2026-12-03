import Foundation
import ListeningContracts

/// The one pass over a piece's decoded samples that everything else is worked out from:
/// its silences, its speech level, its peak. It keeps running sums and one small record
/// per silence (PLAN 6.4 step 1: no full-piece PCM is held).
///
/// Fed by `PieceAnalyzer` with every sample of the piece in order; read through
/// `AnalyzedAudio`. The result does not depend on how the samples were cut into chunks.
struct PCMAnalysisPass: Sendable {
    /// Silences that have ended, in order.
    private(set) var silences: [SilenceRun] = []
    /// The largest absolute sample value.
    private(set) var peak: Float = 0
    private(set) var sampleCount = 0

    private var detector = SilenceDetector()
    private var meter = SpeechLevelMeter()

    mutating func add(_ samples: [Float]) {
        sampleCount += samples.count
        for sample in samples { peak = max(peak, abs(sample)) }
        meter.add(samples)
        silences.append(contentsOf: detector.add(samples))
    }

    /// Every silence, the one the audio so far ends in included.
    var allSilences: [SilenceRun] { silences + (detector.openRun.map { [$0] } ?? []) }

    /// `SpeechLevelMeter.levelDBFS` over all samples.
    var speechLevelDBFS: Double? { meter.levelDBFS }
}
