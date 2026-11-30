import Foundation
import ListeningContracts
import TTSPlanning

/// Decodes the bytes of one response from their start and analyzes the audio as it comes:
/// silences, speech level, sentence timing, the usable/unusable verdict, and what to keep
/// if the response is cut (PLAN 6.4, 6.7 rule 5).
///
/// `Listening` creates one per response when its `PieceSink` is opened and starts
/// `analyze()` in a task of its own. The analysis follows the response as it arrives and
/// returns once the bytes have ended, which is when the sink is sealed: before the piece
/// is settled, and with nothing but the byte source to tell it where the end is. A
/// leftover of a killed process and a stored piece are analyzed the same way; their bytes
/// have always ended.
///
/// It is a second decoder next to the one that plays the response (`MP3PCMSource`): that
/// one starts where the listener is, this one must hear every sample. A 1,000-character
/// response is decoded in about 0.1 s.
public actor PieceAnalyzer {
    /// Bytes asked of the byte source at a time: 5.4 s of Azure's default format.
    private static let readLength = 32_400

    private let bytes: any PieceByteSource
    private let sentences: [AlignmentSentence]
    private let secondsPerCharacter: Double
    private let speed: Double
    private let decoder = MP3StreamDecoder()
    private var pass = PCMAnalysisPass()
    private var readOffset = 0

    /// - Parameters:
    ///   - sentences: the spoken sentences of the piece in audio order, one per entry of
    ///     `PlannedPiece.sentences` (`AlignmentSentence.spoken(in:of:)`).
    ///   - secondsPerCharacter: audio seconds per character of this voice at the speed the
    ///     audio is made at, pauses included, as measured on its earlier pieces. It places
    ///     the sentences of a response that has not ended or was cut; a whole response is
    ///     measured by itself.
    ///   - speed: the speed the audio is made at (the SSML prosody rate); the pause
    ///     thresholds tuned on 1× audio are divided by it above 1× (design-2 §1.7).
    public init(
        bytes: any PieceByteSource, sentences: [AlignmentSentence],
        secondsPerCharacter: Double = AudioLengthModel.seed.perCharacter, speed: Double = 1
    ) {
        self.bytes = bytes
        self.sentences = sentences
        self.secondsPerCharacter = secondsPerCharacter
        self.speed = speed
    }

    /// Reads the bytes to their end and returns what the audio is. To be called once.
    ///
    /// Bytes that cannot be decoded do not throw: the result describes the audio in front
    /// of them and names the error. It is returned once the bytes have ended all the same,
    /// so that its return always means the sink is sealed; what follows the error is read
    /// and passed over. It throws what the byte source throws (`PieceReadError`) and
    /// `CancellationError`.
    public func analyze() async throws -> AnalyzedAudio {
        do {
            while let data = try await nextBytes() {
                pass.add(try decoder.decode(data))
            }
            pass.add(try decoder.finish())
            return result()
        } catch let error as MP3DecodeError {
            while try await nextBytes() != nil {}
            return result(decodeError: error)
        }
    }

    /// The next bytes of the response; nil once they have ended.
    private func nextBytes() async throws -> Data? {
        try Task.checkCancellation()
        let data = try await bytes.read(at: readOffset, maxLength: Self.readLength)
        readOffset += data.count
        return data.isEmpty ? nil : data
    }

    /// Where the sentences start, judged from the audio received so far. For highlight
    /// and skip while `analyze()` is still following the response. Each call aligns anew
    /// (some tens of milliseconds for the longest piece): ask when more audio has
    /// arrived, not for every frame drawn.
    public func provisionalOffsets() -> [StoredPiece.SentenceOffset] {
        result().provisionalOffsets()
    }

    /// One call for bytes that have ended or will: `analyze()` on a new analyzer.
    public static func analyze(
        bytes: any PieceByteSource, sentences: [AlignmentSentence],
        secondsPerCharacter: Double = AudioLengthModel.seed.perCharacter, speed: Double = 1
    ) async throws -> AnalyzedAudio {
        try await PieceAnalyzer(
            bytes: bytes, sentences: sentences, secondsPerCharacter: secondsPerCharacter, speed: speed
        ).analyze()
    }

    private func result(decodeError: MP3DecodeError? = nil) -> AnalyzedAudio {
        AnalyzedAudio(
            pass: pass, sentences: sentences, frames: decoder.frames,
            secondsPerCharacter: secondsPerCharacter, decodeError: decodeError, speed: speed)
    }
}
