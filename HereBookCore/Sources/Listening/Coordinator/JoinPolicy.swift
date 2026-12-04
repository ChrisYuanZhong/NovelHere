import Foundation

/// The numbers the coordinator assembles render items with (PLAN 6.4, 6.11). Chosen from
/// the spike measurements (Azure puts ~0.13 s of silence before and ~0.64 s after every
/// response, docs/spikes/azure-measurements.md), not measured against listeners: M2's "≤ 1
/// audible seam per 50 joins" is the acceptance figure, and these change if it fails.
///
/// A join of two cloud pieces inside one paragraph (`CloudItemPlanner`):
/// - after sentence-final punctuation the earlier piece plays its trailing padding whole:
///   that padding is about as long as the voice's own pause after a sentence (0.58-0.85 s,
///   median 0.67-0.72 s over the 80- to 1,000-character spike answers, against 0.62-0.65 s
///   of padding), and the later piece is entered `keptLeadSilenceSeconds` before its
///   speech, so the join pauses about as long as the voice does inside a piece;
/// - after a sentence cut by length or ending in a comma, colon or dash, where the voice
///   pauses briefly or not at all, the earlier piece also stops
///   `keptTrailingSilenceSeconds` after its speech.
/// Between paragraphs neither side is trimmed.
public enum JoinPolicy {
    /// At a join inside a paragraph after a sentence without sentence-final punctuation,
    /// the earlier piece stops this long after its `speechEnd`, so the trailing padding does
    /// not turn a short pause into a sentence pause.
    public static let keptTrailingSilenceSeconds: TimeInterval = 0.35
    /// At a join inside a paragraph the later piece is entered this long before its
    /// `speechStart`: the pause is the earlier piece's.
    public static let keptLeadSilenceSeconds: TimeInterval = 0.05
    /// Silence added after an on-device sentence that ends with sentence-final punctuation,
    /// after whatever the voice ends it with (PLAN 6.9 "Joins", decision 86: each sentence is
    /// rendered on its own, and a voice ends one with less silence than it pauses between two
    /// it speaks together). A product constant, never measured against the audio: Tingting
    /// (compact, zh-CN) ends a sentence rendered alone with 0.19 s and pauses 0.38 s between
    /// two in one utterance, so this keeps its pause; another voice pauses its own ending
    /// plus this.
    public static let localSentenceGapSeconds: TimeInterval = 0.19
    /// Fade-in when audio is entered in the middle of a piece (PLAN 6.4 rule 3;
    /// `RenderItem.fadeInSamples`): at a detected silence, or in a stored piece at the
    /// aligner's estimate where no unit would otherwise last more than two sentences
    /// (`PieceLayout.boundedUnits`, decision 81), which may fall inside a word.
    public static let entryFadeInSeconds: TimeInterval = 0.02
    /// Client-side silence after a spoken chapter title (PLAN 6.11: "~0.8 s, no counted
    /// markup").
    public static let titlePauseSeconds: TimeInterval = 0.8
    /// The fade-out of the sleep timer's minutes (PLAN 6.9:
    /// `AudioRenderer.setOutputGain(0, rampSeconds:)`). A chapter end or the end of the book
    /// is reached once the last item has played out, with nothing left to fade.
    public static let fadeOutSeconds: TimeInterval = 3
    /// Render items queued ahead of the one playing. The renderer decodes 30 s ahead of
    /// the playhead by itself; more items only cost work when a seek throws them away.
    public static let itemsQueuedAhead = 2
}
