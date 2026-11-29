import Foundation

/// Why MP3 bytes could not be turned into audio. Thrown by `MP3StreamDecoder`, and through
/// it by `MP3PCMSource`; `PieceAnalysis` reports such bytes as audio that is not usable.
public enum MP3DecodeError: Error, Equatable, Sendable {
    /// No MPEG Layer III frame was found where the stream should start.
    case notMP3
    /// The system has no decoder for this stream.
    case unsupportedStream
    /// The system decoder or resampler gave up (its error code).
    case decoderFailed(code: Int)
}
