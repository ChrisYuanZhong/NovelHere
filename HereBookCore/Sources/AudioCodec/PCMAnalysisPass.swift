import Foundation
import ListeningContracts

/// The one pass over a piece's decoded samples that everything else is worked out from:
/// its silences, its speech level, its peak. It keeps a fraction of a window of samples
/// and one small record per silence (PLAN 6.4 step 1: no full-piece PCM is held).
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
    /// Samples not yet passed on: both measures are fed in whole meter windows, so that
    /// the meter can be read at a known place between two of its windows.
    private var carry: [Float] = []
    /// The speech level of the audio in front of a silence, by the silence's start: the
    /// meter as it stood once the silence had begun. It is what `SpeechLevelMeter` gives
    /// for the samples up to any point inside that silence, which is where a cut response
    /// is cut.
    private var levelsBefore: [Int: SpeechLevelMeter] = [:]
    private var levelBeforeQuietTail: (start: Int, meter: SpeechLevelMeter)?

    private static let stepSamples = SpeechLevelMeter.windowSamples
    /// A silence must have lasted this long before the meter is read: by then the meter
    /// window that began in speech is complete.
    private static let settledSamples = 2 * SpeechLevelMeter.windowSamples

    mutating func add(_ samples: [Float]) {
        sampleCount += samples.count
        for sample in samples { peak = max(peak, abs(sample)) }
        var index = 0
        while index < samples.count {
            let taken = min(Self.stepSamples - carry.count, samples.count - index)
            carry.append(contentsOf: samples[index..<(index + taken)])
            index += taken
            if carry.count == Self.stepSamples {
                step(carry)
                carry.removeAll(keepingCapacity: true)
            }
        }
    }

    /// The pass with the samples it was still holding passed on: the state at the end of
    /// the audio so far.
    func flushed() -> PCMAnalysisPass {
        var copy = self
        if !copy.carry.isEmpty {
            copy.step(copy.carry)
            copy.carry = []
        }
        return copy
    }

    /// Every silence, the one the audio ends in included. Call on a flushed pass.
    var allSilences: [SilenceRun] { silences + (detector.openRun.map { [$0] } ?? []) }

    /// `SpeechLevelMeter.levelDBFS` over all samples. Call on a flushed pass.
    var speechLevelDBFS: Double? { meter.levelDBFS }

    /// `SpeechLevelMeter.levelDBFS` over the samples up to a point inside `silence`, which
    /// must be at least `SentenceTiming.minimumEntrySilenceSeconds` long and the point at
    /// least one meter window into it.
    func speechLevelDBFS(before silence: SilenceRun) -> Double? {
        if let level = levelsBefore[silence.startSample] { return level.levelDBFS }
        if let tail = levelBeforeQuietTail, tail.start == silence.startSample { return tail.meter.levelDBFS }
        return meter.levelDBFS
    }

    private mutating func step(_ samples: [Float]) {
        meter.add(samples)
        for ended in detector.add(samples) {
            silences.append(ended)
            if let tail = levelBeforeQuietTail, tail.start == ended.startSample {
                levelsBefore[ended.startSample] = tail.meter
            }
        }
        guard let quiet = detector.quietTail else {
            levelBeforeQuietTail = nil
            return
        }
        if levelBeforeQuietTail?.start != quiet.start {
            levelBeforeQuietTail = quiet.count >= Self.settledSamples ? (quiet.start, meter) : nil
        }
    }
}
