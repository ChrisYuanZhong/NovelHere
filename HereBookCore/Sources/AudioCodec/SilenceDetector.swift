import Foundation
import ListeningContracts

/// A stretch of a piece's audio in which nothing is said.
public struct SilenceRun: Sendable, Hashable {
    /// On the piece's timeline, at the canonical rate.
    public var startSample: Int
    public var sampleCount: Int
    /// How quiet it is: the RMS level over the run in dBFS, never below -120.
    public var depthDBFS: Double

    public init(startSample: Int, sampleCount: Int, depthDBFS: Double) {
        self.startSample = startSample
        self.sampleCount = sampleCount
        self.depthDBFS = depthDBFS
    }

    public var endSample: Int { startSample + sampleCount }
    public var start: TimeInterval { CanonicalAudio.seconds(forSamples: startSample) }
    public var end: TimeInterval { CanonicalAudio.seconds(forSamples: endSample) }
    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: sampleCount) }
}

/// Finds the silences of a piece in one pass over its samples, holding none of them
/// (PLAN 6.4 step 1).
///
/// A silence is a run of 10 ms windows whose RMS is at or below -50 dBFS, the level of the
/// "silent audio" verdict, lasting at least 60 ms. Measured on Azure's zh-CN voice: the
/// pause after a sentence is 0.58-0.72 s at about -90 dBFS, a comma 0.06-0.2 s at about
/// -60 dBFS. Windows are counted from the first sample, so the runs do not depend on how
/// the samples were cut into chunks.
///
/// Fed by `PCMAnalysisPass`; usable on its own for any canonical PCM.
public struct SilenceDetector: Sendable {
    /// 10 ms.
    public static let windowSamples = CanonicalAudio.sampleRate / 100
    public static let thresholdDBFS = SpeechLevelMeter.silenceThresholdDBFS
    /// Shorter dips are not reported: they are the closures of consonants.
    public static let minimumRunSeconds: TimeInterval = 0.060
    static let windowSeconds = CanonicalAudio.seconds(forSamples: windowSamples)

    private static let thresholdMeanSquare = pow(10, thresholdDBFS / 10)
    private static let minimumRunSamples = CanonicalAudio.sampleCount(forSeconds: minimumRunSeconds)

    /// Samples added so far.
    public private(set) var sampleCount = 0
    private var windowSquares = 0.0
    private var windowFill = 0
    /// Where the quiet windows the audio currently ends in began.
    private var quietStart: Int?
    private var quietSquares = 0.0

    public init() {}

    /// The silences that ended inside `samples`, in order.
    public mutating func add(_ samples: [Float]) -> [SilenceRun] {
        var ended: [SilenceRun] = []
        for sample in samples {
            windowSquares += Double(sample) * Double(sample)
            windowFill += 1
            sampleCount += 1
            guard windowFill == Self.windowSamples else { continue }
            if windowSquares <= Self.thresholdMeanSquare * Double(windowFill) {
                quietStart = quietStart ?? sampleCount - windowFill
                quietSquares += windowSquares
            } else {
                if let run = run(endingAt: sampleCount - windowFill, squares: quietSquares) { ended.append(run) }
                quietStart = nil
                quietSquares = 0
            }
            windowSquares = 0
            windowFill = 0
        }
        return ended
    }

    /// The silence the audio so far ends in, if it does. It may still grow.
    public var openRun: SilenceRun? {
        // The window that is not full yet counts by what it has.
        let tailIsQuiet = windowFill == 0 || windowSquares <= Self.thresholdMeanSquare * Double(windowFill)
        return tailIsQuiet
            ? run(endingAt: sampleCount, squares: quietSquares + windowSquares, startIfNone: sampleCount - windowFill)
            : run(endingAt: sampleCount - windowFill, squares: quietSquares)
    }

    /// Where the quiet windows at the end of the audio so far began and how many samples
    /// they are, however short.
    var quietTail: (start: Int, count: Int)? {
        quietStart.map { ($0, sampleCount - windowFill - $0) }
    }

    private func run(endingAt end: Int, squares: Double, startIfNone: Int? = nil) -> SilenceRun? {
        guard let start = quietStart ?? startIfNone, end - start >= Self.minimumRunSamples else { return nil }
        let meanSquare = squares / Double(end - start)
        let depth = meanSquare > 0 ? max(10 * log10(meanSquare), Self.floorDBFS) : Self.floorDBFS
        return SilenceRun(startSample: start, sampleCount: end - start, depthDBFS: depth)
    }

    private static let floorDBFS = -120.0
}
