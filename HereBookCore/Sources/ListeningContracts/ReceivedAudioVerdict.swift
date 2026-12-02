/// What the decoder found in the audio of a 2xx answer, which the transport cannot know:
/// `AudioCodec`'s `AnalyzedAudio.verdict(speed:)`, handed by `Listening` to
/// `SynthesisCompletion.outcome(audio:)`.
///
/// It is judged from the audio alone, whatever the transport said (PLAN 6.7 "What an
/// attempt costs"): every whole Azure answer ends in a long silence, so an answer whose
/// audio stops without one ends cut. What that means depends on the transport (decision
/// 80): URLSession reports a chunked HTTP/1.1 body that lost its end as a success
/// (`SynthesisCompletion.endOfBodyUnverified`), so there the cut may be the link's; where
/// the transport saw the body end, the audio itself ends so.
public enum ReceivedAudioVerdict: Sendable, Hashable, CaseIterable {
    /// Audible, decodable to its end, and ending in the trailing silence every whole
    /// answer has: the response arrived whole.
    case whole
    /// PLAN 6.7 "200, complete, but silent or far too short": no sample above -50 dBFS, or
    /// a whole answer under ~0.5 s. A loss, and the text is never sent to this voice again.
    case silentOrTooShort
    /// Audible, but the audio stops without that trailing silence, or stops being
    /// decodable part way. Kept up to its last high-confidence sentence end
    /// (`AnalyzedAudio.salvage()`), and only the sentences after it are asked for again.
    /// Where the transport could not see the body's end (HTTP/1.x without a length) the
    /// answer may have lost it unseen: `startedThenDropped`, a loss of the link. Where it
    /// saw the end, the audio itself ends so: `cutAudio`, the content's verdict
    /// (decision 80).
    case cut
}
