import Foundation
import ListeningContracts
import TTSPlanning

/// What is kept of a response that was cut off (PLAN 6.7 rule 5).
public struct SalvageCut: Sendable, Equatable {
    /// Index into the piece's spoken sentences of the last one that is kept: the
    /// `lastConfirmedEntry` of `PiecePlanner.salvage`.
    public var lastConfirmedEntry: Int
    /// The length the file is cut to: a frame boundary inside the silence after that
    /// sentence, or the end of the last whole frame when everything is kept.
    public var byteCount: Int
    /// Timing of the kept audio, one offset per kept sentence; `duration` is the time of
    /// the cut.
    public var timing: PieceTiming

    public init(lastConfirmedEntry: Int, byteCount: Int, timing: PieceTiming) {
        self.lastConfirmedEntry = lastConfirmedEntry
        self.byteCount = byteCount
        self.timing = timing
    }
}

/// Everything `PieceAnalyzer` found out about the bytes of one response, once they ended.
///
/// `Listening` reads it after the provider's `finished` event. For a 2xx audio answer that
/// the transport reported complete, `verdict(speed:)` goes to
/// `SynthesisCompletion.outcome(audio:)` and decides how the piece is ended:
/// - `.silentOrTooShort`: the piece is ended with `PieceSink.failAsUnusable()`;
/// - `.cut`, and every response the transport reported as cut, and a leftover of a killed
///   process: `salvage()` gives the `lastConfirmedEntry` for `PiecePlanner.salvage` and,
///   with its result, the `SalvagedAudio` for `fail(keeping:)`; nil keeps nothing
///   (`fail(keeping: nil)`);
/// - `.whole`: `wholeTiming()` goes to `PieceSink.finish`.
public struct AnalyzedAudio: Sendable {
    /// Audio shorter than this is not a spoken answer (PLAN 6.7: "under ~0.5 s").
    public static let minimumUsableSeconds: TimeInterval = 0.5
    /// The trailing silence a whole answer ends in at least, at 1x; divided by speeds above
    /// 1x (`minimumTrailingSilence(speed:)`). Azure pads every response with about 0.6 s
    /// of listening time. Measured (decision 80; docs/spikes/streaming-decode.md, "Is the
    /// response whole?"), as seconds at 1x (the silence times the speed): whole answers end
    /// in 0.584 to 0.848 s (48 answers at 96 kbit/s and 1x, 1.25x, 1.5x and 2x, through the
    /// app's transport and streaming analysis; 0.616 s and up in spike a at 48 kbit/s),
    /// cuts inside speech and comma pauses in at most 0.31 s. 0.4 s sits between the two
    /// with room on both sides. A cut late in a sentence pause or in the final padding is
    /// still taken for a whole answer (5.4% of spike a's 5,730 cuts at 1x; 3.8% at the
    /// 0.5 s used before).
    public static let minimumTrailingSilenceSeconds: TimeInterval = 0.4

    public let sentences: [AlignmentSentence]
    /// Canonical samples in the whole frames that were received.
    public let sampleCount: Int
    /// Where those frames end in the bytes. With a `decodeError` it may reach past the
    /// audio described here, up to the frame that failed.
    public let frames: MP3FrameMap
    /// Every silence of at least `SilenceDetector.minimumRunSeconds`, in order.
    public let silences: [SilenceRun]
    /// `SpeechLevelMeter.levelDBFS` over every sample.
    public let speechLevelDBFS: Double?
    /// The largest absolute sample value.
    public let peak: Float
    /// Set when the bytes stopped being decodable: what is described here is the audio in
    /// front of that point (none, if they never were audio).
    public let decodeError: MP3DecodeError?

    /// The speed the audio was made at (the SSML prosody rate): the aligner's pause
    /// thresholds are divided by it above 1× (design-2 §1.7). 1 for 1× audio.
    public let speed: Double

    private let pass: PCMAnalysisPass
    private let secondsPerCharacter: Double

    init(
        pass: PCMAnalysisPass, sentences: [AlignmentSentence], frames: MP3FrameMap = MP3FrameMap(),
        secondsPerCharacter: Double = AudioLengthModel.seed.perCharacter, decodeError: MP3DecodeError? = nil,
        speed: Double = 1
    ) {
        let flushed = pass.flushed()
        self.pass = flushed
        self.sentences = sentences
        self.frames = frames
        self.secondsPerCharacter = secondsPerCharacter > 0 ? secondsPerCharacter : AudioLengthModel.seed.perCharacter
        self.decodeError = decodeError
        self.speed = speed.isFinite && speed > 0 ? speed : 1
        sampleCount = flushed.sampleCount
        silences = flushed.allSilences
        speechLevelDBFS = flushed.speechLevelDBFS
        peak = flushed.peak
    }

    /// Seconds of audio at 1x.
    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: sampleCount) }

    /// The verdict of PLAN 6.7 for a response that ended complete: under half a second,
    /// or no sample above -50 dBFS. Such a response is a loss and is never asked of the
    /// same voice again. It does not ask whether the response did end complete;
    /// `verdict(speed:)` does both.
    public var isSilentOrTooShort: Bool {
        duration < Self.minimumUsableSeconds || !isAudible
    }

    /// Seconds of silence before the first sound (Azure: about 0.13 s). A join may skip them.
    public var leadSilence: TimeInterval {
        silences.first.flatMap { $0.startSample == 0 ? $0.duration : nil } ?? 0
    }

    /// `PieceTiming.speechStart`: where the first sound is; nil when there is none.
    var speechStart: TimeInterval? {
        isAudible ? leadSilence : nil
    }

    /// Seconds of silence after the last sound (Azure: about 0.64 s); the audio in front of
    /// them ends at `duration - trailingSilence`.
    public var trailingSilence: TimeInterval {
        silences.last.flatMap { $0.endSample >= sampleCount ? $0.duration : nil } ?? 0
    }

    /// The closing silence a whole answer synthesized at `speed` (the SSML prosody rate)
    /// ends in at least: `minimumTrailingSilenceSeconds` divided by speeds above 1x. The
    /// server's closing silence shrinks with the speed in proportion (measured 0.300 to
    /// 0.424 s at 2x, 0.584 to 0.796 s at 1x), so the margin keeps its share at every speed.
    public static func minimumTrailingSilence(speed: Double) -> TimeInterval {
        minimumTrailingSilenceSeconds / max(speed.isFinite ? speed : 1, 1)
    }

    /// The audio, synthesized at `speed` (the SSML prosody rate), ends the way every whole
    /// answer does: decodable to its end, and in a silence of at least
    /// `minimumTrailingSilence(speed:)`.
    public func endsLikeAWholeAnswer(speed: Double) -> Bool {
        decodeError == nil && trailingSilence >= Self.minimumTrailingSilence(speed: speed)
    }

    /// What the audio, synthesized at `speed`, says about a 2xx answer that the transport
    /// reported complete:
    /// - nothing above the silence threshold (or nothing decodable at all): `.silentOrTooShort`,
    ///   whatever else is true; there is nothing to keep, and asking again gets the same;
    /// - audible, but not `endsLikeAWholeAnswer(speed:)`: `.cut`;
    /// - audible and ending whole: `.silentOrTooShort` under `minimumUsableSeconds`, else `.whole`.
    public func verdict(speed: Double) -> ReceivedAudioVerdict {
        guard isAudible else { return .silentOrTooShort }
        guard endsLikeAWholeAnswer(speed: speed) else { return .cut }
        return isSilentOrTooShort ? .silentOrTooShort : .whole
    }

    /// Some sample is above -50 dBFS.
    private var isAudible: Bool {
        Double(peak) > pow(10, SpeechLevelMeter.silenceThresholdDBFS / 20)
    }

    /// The timing of a response that arrived whole: every sentence has an offset, the last
    /// one ends where the trailing silence starts. After a `decodeError` the audio
    /// described here is not the whole response, so it is aligned as a cut one: no
    /// sentence is placed in audio that was not decoded, and those after it get estimates
    /// with confidence 0. (Such a response is ended with `salvage()`; see the type.)
    public func wholeTiming() -> PieceTiming {
        let alignment = alignment(isComplete: decodeError == nil)
        return PieceTiming(
            duration: duration,
            sentenceOffsets: sentences.isEmpty ? nil : alignment.offsets,
            speechStart: speechStart,
            speechEnd: alignment.placements.last.flatMap { $0?.silence.start },
            speechLevelDBFS: speechLevelDBFS)
    }

    /// Where the sentences start as far as the audio received so far shows, for highlight
    /// and skip inside a response that is still arriving (PLAN 6.7 rule 5). Sentences
    /// whose audio has not arrived get an estimate with confidence 0.
    public func provisionalOffsets() -> [StoredPiece.SentenceOffset] {
        alignment(isComplete: false).offsets
    }

    /// What to keep of a response that did not arrive whole, or of a leftover that may or
    /// may not be whole: the sentences up to the last one whose end is sure (found with
    /// confidence, in a silence no comma makes, after a time that fits its text), and the
    /// bytes up to a frame boundary in that silence. When that silence runs to the end of
    /// the audio, whichever sentence it ends, every byte is kept (not after a
    /// `decodeError`: what follows the audio is then not a clean end, and the cut is made
    /// inside the silence as anywhere else). Nil when no sentence end was confirmed.
    public func salvage() -> SalvageCut? {
        let alignment = alignment(isComplete: false)
        for index in sentences.indices.reversed() {
            guard let placement = alignment.placements[index], placement.isConfirmed else { continue }
            let offsets = Array(alignment.offsets.prefix(index + 1))
            if placement.silence.endSample >= sampleCount, decodeError == nil {
                return SalvageCut(
                    lastConfirmedEntry: index, byteCount: frames.byteCount,
                    timing: PieceTiming(
                        duration: duration, sentenceOffsets: offsets, speechStart: speechStart,
                        speechEnd: placement.silence.start, speechLevelDBFS: speechLevelDBFS))
            }
            guard let kept = frameCount(keptBefore: placement) else { continue }
            return SalvageCut(
                lastConfirmedEntry: index, byteCount: frames.byteCount(ofFrames: kept),
                timing: PieceTiming(
                    duration: frames.seconds(ofFrames: kept), sentenceOffsets: offsets, speechStart: speechStart,
                    speechEnd: placement.silence.start, speechLevelDBFS: pass.speechLevelDBFS(before: placement.silence)))
        }
        return nil
    }

    /// The frames to keep when the audio is cut in the silence of `placement`: up to the
    /// last frame boundary at or before the point the next sentence would be entered at.
    /// Nil when that boundary lies before the silence has begun, which only a stream
    /// below 12 kHz can do: its frames are longer than half the shortest silence.
    func frameCount(keptBefore placement: SentenceAlignment.Placement) -> Int? {
        let kept = frames.frameCount(keepingSeconds: placement.entryTime)
        // One detector window into the silence: from there on the speech level in front
        // of the cut is the one that was noted when the silence began.
        return frames.seconds(ofFrames: kept) >= placement.silence.start + SilenceDetector.windowSeconds ? kept : nil
    }

    func alignment(isComplete: Bool) -> SentenceAlignment {
        SentenceAligner(
            sentences: sentences, silences: silences, sampleCount: sampleCount, isComplete: isComplete,
            secondsPerCharacter: secondsPerCharacter, speed: speed
        ).align()
    }
}
