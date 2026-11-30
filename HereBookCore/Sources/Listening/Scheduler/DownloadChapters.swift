import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// The running download's own chapters (design-3 §6.1): their sentences under the
/// download's frozen title setting, kept apart from `ChapterPlans` so that a download never
/// evicts playback's chapters, the scan position, and what the runner was last told.
/// `SynthesisScheduler` keeps one and resets it whenever another download starts running.
struct DownloadChapters: Sendable {
    /// Chapters whose sentences are kept (the scan's and the one after it).
    static let capacity = 2

    struct Key: Hashable, Sendable {
        let chapter: ChapterKey
        let speaksTitle: Bool
    }

    /// What the runner was last told about the download's activity.
    enum Reported: Sendable, Equatable {
        case running
        case waiting(DownloadWait, wakeAt: TimeInterval?)
    }

    /// The download these belong to.
    private(set) var downloadID: DownloadID?
    private var sentences: [Key: [TTSSentence]] = [:]
    private var lastUse: [Key: UInt64] = [:]
    private var uses: UInt64 = 0
    /// The coverage of a fingerprint in a chapter, for the audio revision it was read at.
    private var audio: [AudioKey: (revision: UInt64, value: ChapterPlans.VoiceAudio)] = [:]
    /// The outline of the download's book.
    var outline: BookOutline?
    /// The first chapter that may still have a hole: chapters before it were settled (every
    /// sentence of the range stored or excluded). Nil until the first scan, which starts at
    /// the demand's cursor.
    var scanChapter: Int?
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

    init(downloadID: DownloadID? = nil) {
        self.downloadID = downloadID
    }

    /// Another download runs now (or none): everything is dropped.
    mutating func reset(for id: DownloadID?) {
        self = DownloadChapters(downloadID: id)
    }

    /// The text of the download's book changed: the scan starts over from the cursor and
    /// the text is read again.
    mutating func textChanged() {
        sentences = [:]
        lastUse = [:]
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

    mutating func sentences(for key: Key) -> [TTSSentence]? {
        guard let value = sentences[key] else { return nil }
        use(key)
        return value
    }

    mutating func store(_ value: [TTSSentence], for key: Key) {
        sentences[key] = value
        use(key)
    }

    func audio(of chapter: ChapterKey, fingerprint: VoiceFingerprint, revision: UInt64) -> ChapterPlans.VoiceAudio? {
        guard let entry = audio[AudioKey(chapter: chapter, fingerprint: fingerprint)], entry.revision == revision else {
            return nil
        }
        return entry.value
    }

    mutating func store(
        _ value: ChapterPlans.VoiceAudio, of chapter: ChapterKey, fingerprint: VoiceFingerprint, revision: UInt64
    ) {
        audio = audio.filter { $0.value.revision == revision }
        audio[AudioKey(chapter: chapter, fingerprint: fingerprint)] = (revision, value)
    }

    private mutating func use(_ key: Key) {
        uses += 1
        lastUse[key] = uses
        guard lastUse.count > Self.capacity, let oldest = lastUse.min(by: { $0.value < $1.value })?.key else { return }
        lastUse[oldest] = nil
        sentences[oldest] = nil
        audio = audio.filter { $0.key.chapter != oldest.chapter }
    }

    /// The sentences of chapter `chapter` that lie in the download's range `start..<end`:
    /// those that end after `start` and begin before `end`. Empty for a chapter outside it.
    static func sentenceRange(
        _ sentences: [TTSSentence], chapter: Int, from start: TextPosition, to end: TextPosition
    ) -> Range<Int> {
        guard chapter >= start.chapterIndex, chapter <= end.chapterIndex else { return 0..<0 }
        var lower = 0
        if chapter == start.chapterIndex {
            lower = sentences.firstIndex { $0.sentence.range.upperBound > start.utf16Offset } ?? sentences.count
        }
        var upper = sentences.count
        if chapter == end.chapterIndex {
            upper = sentences.firstIndex { $0.sentence.range.lowerBound >= end.utf16Offset } ?? sentences.count
        }
        return lower..<max(lower, upper)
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
    /// that sentence, never before the download's start.
    func position(ofSentence index: Int, notBefore start: TextPosition) -> TextPosition {
        let position = TextPosition(chapterIndex: chapter.chapterIndex, utf16Offset: sentences[index].sentence.range.lowerBound)
        return max(position, start)
    }
}
