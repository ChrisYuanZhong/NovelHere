import Foundation
import ListeningContracts
import TTSPlanning

/// Decodes the bytes of one response from their start and analyzes the audio as it comes:
/// silences, speech level, sentence timing and the format check of the bytes (PLAN 6.4,
/// decision 81).
///
/// `Listening` creates one per response when its `PieceSink` is opened and starts
/// `analyze()` in a task of its own. The analysis follows the response as it arrives and
/// returns once the bytes have ended, which is when the sink is sealed: before the piece
/// is settled, and with nothing but the byte source to tell it where the end is. Bytes
/// that have ended already are analyzed the same way.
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
    ///     the sentences of a response that has not ended; a whole response is measured by
    ///     itself.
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
    /// so that its return always means the sink is sealed or ended broken; what follows the
    /// error is read and passed over. Bytes that end broken (`PieceReadError.broken`, a
    /// transfer that broke) end what it describes: what arrived, for the log line and the
    /// size of the next piece; nothing of them is kept. It throws what else the byte source
    /// throws (`PieceReadError`) and `CancellationError`.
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

    /// The next bytes of the response; nil once they have ended, sealed or broken.
    private func nextBytes() async throws -> Data? {
        try Task.checkCancellation()
        let data: Data
        do {
            data = try await bytes.read(at: readOffset, maxLength: Self.readLength)
        } catch PieceReadError.broken {
            return nil
        }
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

    private func result(decodeError: MP3DecodeError? = nil) -> AnalyzedAudio {
        AnalyzedAudio(
            pass: pass, sentences: sentences, frames: decoder.frames, strayByteCount: decoder.strayByteCount,
            secondsPerCharacter: secondsPerCharacter, decodeError: decodeError, speed: speed)
    }
}
