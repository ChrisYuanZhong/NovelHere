/// What the decoder found in the audio of a 2xx answer, which the transport cannot know:
/// `AudioCodec`'s `AnalyzedAudio.verdict(speed:)`, handed by `Listening` to
/// `SynthesisCompletion.outcome(audio:)`.
///
/// It is judged from the audio alone, whatever the transport said (PLAN 6.7 "What an
/// attempt costs"). URLSession reports a chunked HTTP/1.1 body that lost its end as a
/// success (`SynthesisCompletion.endOfBodyUnverified`), and nothing proves that HTTP/2 or
/// a proxy never does the same; every whole Azure answer ends in a long silence, so an
/// answer whose audio stops without one was cut.
public enum ReceivedAudioVerdict: Sendable, Hashable, CaseIterable {
    /// Audible, decodable to its end, and ending in the trailing silence every whole
    /// answer has: the response arrived whole.
    case whole
    /// PLAN 6.7 "200, complete, but silent or far too short": no sample above -50 dBFS, or
    /// a whole answer under ~0.5 s. A loss, and the text is never sent to this voice again.
    case silentOrTooShort
    /// Audible, but the audio stops without that trailing silence, or stops being
    /// decodable part way: the answer did not arrive whole although the transport saw no
    /// error. `startedThenDropped`: kept up to its last high-confidence sentence end
    /// (`AnalyzedAudio.salvage()`), and only the sentences after it are asked for again.
    case cut
}
