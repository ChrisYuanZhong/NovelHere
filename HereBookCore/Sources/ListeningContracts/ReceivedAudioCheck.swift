/// What the bytes of a 2xx audio answer are, as a fact of their format (decision 81):
/// `AudioCodec`'s `AnalyzedAudio.check`, handed by `Listening` to
/// `SynthesisCompletion.outcome(audio:)`.
///
/// It is a yes or no about the bytes, never a measurement of the sound: no threshold, no
/// length, no loudness, nothing tuned to a voice or a provider. Whether the answer arrived
/// whole is not asked here at all: that is the connection's fact (a transfer that ended
/// without an error is whole, one that ended with an error is not). This check counts only
/// for an answer whose transfer ended clean, where a body that is not audio is the
/// provider's error.
public enum ReceivedAudioCheck: String, Sendable, Hashable, Codable, CaseIterable {
    /// Whole frames of the requested format (MPEG audio Layer III) from the first byte to
    /// the last, every one of them decoded: audio, however short, quiet or silent. The
    /// format's own tags between them (ID3v2, APE, ID3v1, an information frame) count as
    /// part of it.
    case valid
    /// Not one frame: an empty body, or bytes that are not MP3 at all.
    case noFrames
    /// The decoder refused the frames part of the way (`MP3DecodeError`).
    case undecodable
    /// Bytes that are not part of any frame or tag: data between frames, or a frame (or a
    /// tag) cut off at the end of the body.
    case strayBytes

    public var isValid: Bool { self == .valid }
}
