import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// The running download's own chapters (design-3 §6.1): their sentences under the
/// download's frozen title setting and their stored audio, kept apart from `ChapterPlans`
/// so that a download never evicts playback's chapters; the scan position; and what the
/// runner was last told. `SynthesisScheduler` keeps one and starts a new one whenever
/// another download starts running.
struct DownloadChapters: Sendable {
    /// Chapters whose sentences and audio are kept: as many as one step of the pass reads
    /// (`downloadTarget`: the first with requests on their way and the ones after it).
    static let capacity = DownloadTuning.chaptersAhead + 1

    struct Key: Hashable, Sendable {
        let chapter: ChapterKey
        let speaksTitle: Bool
    }

    /// What the runner was last told about the download's activity.
    enum Reported: Sendable, Equatable {
        case running
        case waiting(DownloadWait, wakeAt: TimeInterval?)
    }

    private var sentences: [Key: [TTSSentence]] = [:]
    private var recent = RecentlyUsed<Key>(capacity: Self.capacity)
    /// A fingerprint's stored audio and exclusions in a chapter, until that chapter's audio
    /// changes (`forgetAudio`).
    private var audio: [AudioKey: ChapterPlans.VoiceAudio] = [:]
    /// The outline of the download's book.
    var outline: BookOutline?
    /// The first chapter that may still have a hole: chapters before it were settled (every
    /// sentence of the range stored or excluded). Nil until the first scan.
    var scanChapter: Int?
    /// Set when the download moved to another voice: the scan starts over here (the
    /// download's start), not at the runner's cursor (`scanStart`).
    private var restartChapter: Int?
    /// Nil until the runner has been told anything.
    var reported: Reported?
    /// `DownloadEvent.covered` was sent for the range as it stands.
    var coveredSent = false
    /// The `needsVoice` last sent (config, reason, and for `.busy` the wait it was about);
    /// nil once that config is out of the state again.
    var needsVoiceSent: NeedsVoice?

    struct NeedsVoice: Hashable, Sendable {
        let configID: String
        let reason: DownloadVoiceReason
        /// The end of the 429 wait a `.busy` was sent for; nil otherwise.
        let until: TimeInterval?
    }

    private struct AudioKey: Hashable, Sendable {
        let chapter: ChapterKey
        let fingerprint: VoiceFingerprint
    }

    /// The chapter a scan starts at: the scan position, or the runner's cursor when that
    /// is further on (or no scan ran yet). After a move to another voice, the scan position
    /// alone: the cursor was found under the old voice's exclusions.
    func scanStart(cursor: TextPosition) -> Int {
        if let restartChapter { return scanChapter ?? restartChapter }
        return max(scanChapter ?? cursor.chapterIndex, cursor.chapterIndex)
    }

    /// The text of the download's book changed: the scan starts over from the cursor (from
    /// the download's start after a move to another voice) and the text is read again.
    mutating func textChanged() {
        sentences = [:]
        recent = RecentlyUsed(capacity: Self.capacity)
        audio = [:]
        outline = nil
        scanChapter = nil
        coveredSent = false
    }

    /// The download's voice, range or fingerprints changed: what was reported is no longer
    /// about it.
    mutating func demandChanged() {
        coveredSent = false
        needsVoiceSent = nil
        reported = nil
    }

    /// The download moved to a voice with another fingerprint. What the old voice gave
    /// nothing usable for was settled for it, so the scan and the runner's cursor passed
    /// it; the new voice may make it. The scan starts over at the download's start.
    mutating func voiceChanged(start: TextPosition) {
        demandChanged()
        scanChapter = nil
        restartChapter = start.chapterIndex
    }

    mutating func sentences(for key: Key) -> [TTSSentence]? {
        guard let value = sentences[key] else { return nil }
        use(key)
        return value
    }

    mutating func store(_ value: [TTSSentence], for key: Key) {
        sentences[key] = value
        use(key)
    }

    func audio(of chapter: ChapterKey, fingerprint: VoiceFingerprint) -> ChapterPlans.VoiceAudio? {
        audio[AudioKey(chapter: chapter, fingerprint: fingerprint)]
    }

    mutating func store(_ value: ChapterPlans.VoiceAudio, of chapter: ChapterKey, fingerprint: VoiceFingerprint) {
        audio[AudioKey(chapter: chapter, fingerprint: fingerprint)] = value
    }

    /// Stored audio or exclusions of a chapter changed.
    mutating func forgetAudio(of chapter: ChapterKey) {
        audio = audio.filter { $0.key.chapter != chapter }
    }

    /// Stored audio of a book, or of every book, may have changed in any chapter.
    mutating func forgetAudio(ofBook bookID: String?) {
        audio = audio.filter { bookID != nil && $0.key.chapter.bookID != bookID }
    }

    private mutating func use(_ key: Key) {
        guard let dropped = recent.use(key) else { return }
        sentences[dropped] = nil
        audio = audio.filter { $0.key.chapter != dropped.chapter }
    }

    /// The sentences of chapter `chapter` that lie in the download's range `start..<end`:
    /// those that end after `start` and begin before `end`. Empty for a chapter outside it.
    ///
    /// A download's start, end and cursor are positions in the STORED text (decision 121),
    /// so the sentences are found by their stored ranges, by the one rule every stored
    /// position is turned into a sentence with (`PreparedChapter.sentenceRange(in:fromStored:
    /// toStored:)`): the range does not move when a text replacement changes the shown text.
    static func sentenceRange(
        _ sentences: [TTSSentence], chapter: Int, from start: TextPosition, to end: TextPosition
    ) -> Range<Int> {
        guard chapter >= start.chapterIndex, chapter <= end.chapterIndex else { return 0..<0 }
        return PreparedChapter.sentenceRange(
            in: sentences, fromStored: chapter == start.chapterIndex ? start.utf16Offset : nil,
            toStored: chapter == end.chapterIndex ? end.utf16Offset : nil)
    }
}

/// One chapter of the running download as its pass sees it (design-3 §6.1, §6.2). Pure.
///
/// A sentence is settled when one of the download's fingerprints has it stored, or when the
/// download's current voice must not be asked for it (its exclusions, nothing to say). It is
/// a hole when it is neither settled nor on its way: requests in flight and unsettled sinks
/// of any of the download's fingerprints count as covered for planning (same fingerprint,
/// same text, bought once), whoever sent them, playback included.
struct DownloadChapterView: Sendable {
    let chapter: ChapterKey
    let sentences: [TTSSentence]
    /// The download's sentences in this chapter.
    let range: Range<Int>
    /// The current voice's stored audio.
    let coverage: CoverageMap
    /// Never asked of the current voice: its exclusions, nothing to say, and what another of
    /// the download's fingerprints has stored.
    let settledElsewhere: [Range<Int>]
    /// On its way for one of the download's fingerprints.
    let inFlight: [Range<Int>]

    /// The first sentence of the range that is neither stored nor settled elsewhere; in
    /// flight counts as not settled. Nil when the whole range is settled.
    var firstUnsettled: Int? {
        range.first { index in
            !sentences[index].isSkipped && !coverage.isCovered(index)
                && !settledElsewhere.contains { $0.contains(index) }
        }
    }

    var isSettled: Bool { firstUnsettled == nil }

    /// Whether the range has a hole planning may buy.
    var hasHole: Bool {
        coverage.firstHole(in: range, inFlight: inFlight + settledElsewhere) != nil
    }

    /// Where the runner's cursor goes when `firstUnsettled` is the first hole: the start of
    /// that sentence in the stored text (the cursor is persisted, decision 121), never
    /// before the download's start.
    func position(ofSentence index: Int, notBefore start: TextPosition) -> TextPosition {
        let position = TextPosition(chapterIndex: chapter.chapterIndex, utf16Offset: sentences[index].storedRange.lowerBound)
        return max(position, start)
    }
}
