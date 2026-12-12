import Foundation
import ListeningContracts
import TTSPlanning

/// Everything `PieceAnalyzer` found out about the bytes of one response, once they ended.
///
/// `Listening` reads it after the provider's `finished` event. What happens to the piece is
/// decided by facts, never by a measurement of the sound (decision 81):
/// - the transfer ended clean (2xx, no error, not canceled by us): the answer is whole.
///   `check` goes to `SynthesisCompletion.outcome(audio:)`: `.valid` audio is stored and
///   played in full with `wholeTiming()` (`PieceSink.finish`), however short, quiet or
///   silent it is; anything else is the provider's error and nothing is kept;
/// - the transfer ended with an error (or our cancel), the store did not follow it, and a
///   leftover of a killed process: a broken transfer. Nothing of it is kept
///   (`PieceSink.fail`) and the piece is asked for again: where the audio stopped inside
///   its text is a measurement, and a sentence must never be stored short. What is
///   described here then is what arrived: it sizes the next piece and goes in the log.
///
/// The silences and the sentence aligner only place the sentences inside the audio
/// (highlight, skips, joins). Nothing they find can make audio be kept, thrown away or
/// bought again.
public struct AnalyzedAudio: Sendable {
    public let sentences: [AlignmentSentence]
    /// Canonical samples in the whole frames that were received.
    public let sampleCount: Int
    /// Where those frames end in the bytes. With a `decodeError` it may reach past the
    /// audio described here, up to the frame that failed.
    public let frames: MP3FrameMap
    /// Bytes that are not part of any frame or tag (`MP3StreamDecoder.strayByteCount`):
    /// data between frames, or a frame cut off at the end.
    public let strayByteCount: Int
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

    private let secondsPerCharacter: Double

    init(
        pass: PCMAnalysisPass, sentences: [AlignmentSentence], frames: MP3FrameMap = MP3FrameMap(),
        strayByteCount: Int = 0, secondsPerCharacter: Double = AudioLengthModel.seed.perCharacter,
        decodeError: MP3DecodeError? = nil, speed: Double = 1
    ) {
        self.sentences = sentences
        self.frames = frames
        self.strayByteCount = strayByteCount
        self.secondsPerCharacter = secondsPerCharacter > 0 ? secondsPerCharacter : AudioLengthModel.seed.perCharacter
        self.decodeError = decodeError
        self.speed = speed.isFinite && speed > 0 ? speed : 1
        sampleCount = pass.sampleCount
        silences = pass.allSilences
        speechLevelDBFS = pass.speechLevelDBFS
        peak = pass.peak
    }

    /// Seconds of audio at 1x.
    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: sampleCount) }

    /// Decision 81's format check of the bytes: whole MP3 frames from the first byte to the
    /// last and nothing else but the format's own tags (`MP3Metadata`), every frame decoded
    /// (`ReceivedAudioCheck`). A yes or no, with no threshold: one frame of silence is valid
    /// audio. Asked of an answer whose transfer ended clean; after a broken transfer a frame
    /// cut off at the end is expected.
    ///
    /// The system decoder passes over up to three frames in a row whose data it cannot
    /// decode, without an error (docs/spikes/streaming-decode.md); silence stands in their
    /// place, 24 ms each, and the answer is kept. The fourth in a row is its error:
    /// `.undecodable`.
    public var check: ReceivedAudioCheck {
        if frames.frameCount == 0 { return .noFrames }
        if decodeError != nil { return .undecodable }
        return strayByteCount > 0 ? .strayBytes : .valid
    }

    /// Seconds of silence before the first sound (Azure: about 0.13 s). A join may skip them.
    public var leadSilence: TimeInterval {
        silences.first.flatMap { $0.startSample == 0 ? $0.duration : nil } ?? 0
    }

    /// `PieceTiming.speechStart`: where the first sound is; nil when there is none.
    var speechStart: TimeInterval? {
        isAudible ? leadSilence : nil
    }

    /// Seconds of silence after the last sound (Azure: about 0.64 s, less after a breath);
    /// the audio in front of them ends at `duration - trailingSilence`. Descriptive only:
    /// it decides nothing about the answer.
    public var trailingSilence: TimeInterval {
        silences.last.flatMap { $0.endSample >= sampleCount ? $0.duration : nil } ?? 0
    }

    /// Some sample is above -50 dBFS: there is a first sound for `speechStart`.
    private var isAudible: Bool {
        Double(peak) > pow(10, SpeechLevelMeter.silenceThresholdDBFS / 20)
    }

    /// The timing of a response that arrived whole: every sentence has an offset, the last
    /// one ends where the trailing silence starts (`speechEnd`: after it there is only
    /// silence, so a join that stops there cuts nothing that sounds; with no trailing
    /// silence there is no `speechEnd`). The offsets place the highlight and the skips; a
    /// sentence the aligner cannot place gets an estimate with confidence 0, which merges
    /// it with its neighbor into one skip unit. Nothing here keeps or drops audio. (After a
    /// `decodeError` the audio is aligned as audio that is not whole; such bytes are never
    /// stored.)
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

    func alignment(isComplete: Bool) -> SentenceAlignment {
        SentenceAligner(
            sentences: sentences, silences: silences, sampleCount: sampleCount, isComplete: isComplete,
            secondsPerCharacter: secondsPerCharacter, speed: speed
        ).align()
    }
}
