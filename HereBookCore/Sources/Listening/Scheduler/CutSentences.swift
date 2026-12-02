import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// Decision 78: the sentences whose audio a voice gave back cut although the whole answer
/// arrived (`AttemptOutcome.cutAudio`), counted per sentence, text and voice settings for
/// the process.
///
/// Such a verdict is about the content, not the link: the sentences after the last one
/// the audio confirms are a hole again, and the next piece of normal size starts with them.
/// The verdict is on one sentence, the one the audio stops confirming in
/// (`cutSentence(in:keptEnd:sentences:)`); the sentences after it are plain holes. A
/// sentence judged so a second time is not asked of that voice again in this process: it
/// is left to the next voice, as a silent 200 is (with none, the on-device voice reads it
/// at once), and the cloud voice goes on with the sentence after it. So a sentence is
/// bought at most twice. The owner's drive (2026-12-02): one 47-character sentence came
/// back five times as the same whole HTTP/2 answer, judged cut each time.
///
/// A sentence is the same one when its chapter, its index, its TTS text and the voice
/// settings (`VoiceFingerprint`, the speed included) are: a change of the text or of the
/// speed starts over. `SynthesisScheduler` keeps one and drops a book's entries when its
/// text changes or it is forgotten, as it does its 400 / 415 counts.
struct CutSentences: Sendable {
    /// Cut verdicts after which a sentence is left to the next voice.
    static let verdictsBeforeHandingOn = 2

    private struct Key: Hashable, Sendable {
        let chapter: ChapterKey
        let index: Int
        let ttsText: String
        let fingerprint: VoiceFingerprint
    }

    private var verdicts: [Key: Int] = [:]

    /// The sentence a cut verdict on a piece of `range` is about: the first spoken one after
    /// the part the audio confirms (`keptEnd`: the end of the kept sentences; nil when none
    /// was kept). Nil when every spoken sentence was kept.
    ///
    /// The salvage keeps up to the last sure sentence end, so the audio stops confirming in
    /// the sentence after it: the one it was cut in, whose own end is not sure (the closing
    /// silence a whole answer was misjudged by, or speech that stops), or the one an
    /// undecodable frame stopped. The sentences after that one may have had no audio at all
    /// (the owner's pieces are about 1,000 characters): they get no verdict and are plain
    /// holes, so a cut in the middle of a piece hands on one sentence, never the rest of the
    /// piece. And each cut answer either keeps a sentence or gives one a verdict, so the
    /// sentences of a piece are not bought without end.
    static func cutSentence(in range: Range<Int>, keptEnd: Int?, sentences: [TTSSentence]) -> Int? {
        let from = min(max(keptEnd ?? range.lowerBound, range.lowerBound), range.upperBound)
        return (from..<range.upperBound).first { sentences.indices.contains($0) && !sentences[$0].isSkipped }
    }

    /// Records one cut verdict on sentence `index` (a skipped one needs no audio and gets
    /// none). True when it has now had `verdictsBeforeHandingOn`: the sentence to exclude
    /// for the voice.
    mutating func record(
        _ index: Int, in chapter: ChapterKey, sentences: [TTSSentence], fingerprint: VoiceFingerprint
    ) -> Bool {
        guard sentences.indices.contains(index), !sentences[index].isSkipped else { return false }
        let key = Key(chapter: chapter, index: index, ttsText: sentences[index].ttsText, fingerprint: fingerprint)
        let count = (verdicts[key] ?? 0) + 1
        verdicts[key] = count
        return count >= Self.verdictsBeforeHandingOn
    }

    /// Cut verdicts recorded for sentence `index` with this text and voice.
    func verdicts(
        on index: Int, in chapter: ChapterKey, ttsText: String, fingerprint: VoiceFingerprint
    ) -> Int {
        verdicts[Key(chapter: chapter, index: index, ttsText: ttsText, fingerprint: fingerprint)] ?? 0
    }

    /// A book's text changed or it is gone (nil: every book).
    mutating func forgetBook(_ bookID: String?) {
        verdicts = verdicts.filter { bookID != nil && $0.key.chapter.bookID != bookID }
    }
}
