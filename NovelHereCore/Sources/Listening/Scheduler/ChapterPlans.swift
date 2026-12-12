import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// What the scheduler has read about the books it plans in, kept until something makes it
/// stale: outlines and prepared sentences (`BookTextSource`), and per chapter and voice the
/// stored coverage and the ranges the voice gave nothing usable for (`AudioStore`). Only
/// the scheduler writes audio for the chapters it plans in, so it drops what its own
/// settlements and retention change, and everything of a book a
/// `BookTextChange` names. `SynthesisScheduler` keeps one.
///
/// Sentences and coverage are kept for the `capacity` chapters used last (a pass uses the
/// playhead's chapter and the ones after it; the coordinator asks for the ones around it):
/// one long session through a long book would otherwise hold the whole book's TTS text
/// (PLAN 7: under 50 MB when suspended). A chapter dropped is read again when it is needed.
struct ChapterPlans: Sendable {
    /// Chapters (with the title setting) whose sentences and coverage are kept.
    static let capacity = 2 * SchedulerTuning.chaptersAhead

    struct TextKey: Hashable, Sendable {
        let chapter: ChapterKey
        let speaksTitle: Bool
    }

    struct AudioKey: Hashable, Sendable {
        let text: TextKey
        let fingerprint: VoiceFingerprint
    }

    /// One voice's stored audio in one chapter.
    struct VoiceAudio: Sendable {
        let coverage: CoverageMap
        /// What the store remembers this voice gave nothing usable for
        /// (`StoredVoiceAudio.excluded`): the range goes to the next voice.
        let excluded: RangeSet<Int>
        /// What this voice is not asked for again in this process, and the on-device voice
        /// reads instead (`ChapterPlans.onDeviceOnly`).
        var onDeviceOnly = RangeSet<Int>()
    }

    private(set) var outlines: [String: BookOutline] = [:]
    private(set) var sentences: [TextKey: [TTSSentence]] = [:]
    private(set) var audio: [AudioKey: VoiceAudio] = [:]
    /// Ranges the provider refused as having nothing to say (`LocalRequestFailure.nothingToSay`),
    /// per chapter; kept for the process, for every voice.
    private(set) var nothingToSay: [ChapterKey: RangeSet<Int>] = [:]
    /// Ranges a voice is not asked for again in this process, not in the store: a piece
    /// that got a piece error twice (`PieceErrorPolicy`: an undocumented status, or a 200
    /// whose body is not audio; the provider's trouble, which may pass, decision 81).
    /// While that voice is the one asked, the on-device voice reads them: they never go to
    /// the next server voice (owner, 2026-12-08). A later launch asks the voice again. (When
    /// that voice gets piece errors on three pieces in a row it is a `configError`, and the next
    /// server voice is asked for everything, these ranges included.)
    private var onDeviceOnly: [AudioKeyOfAnyTitle: RangeSet<Int>] = [:]

    /// The chapters whose sentences or coverage were used last: every entry of `sentences`
    /// and `audio` has its text key here, and no more than `capacity` are.
    private var recent = RecentlyUsed<TextKey>(capacity: Self.capacity)

    private struct AudioKeyOfAnyTitle: Hashable, Sendable {
        let chapter: ChapterKey
        let fingerprint: VoiceFingerprint
    }

    mutating func store(_ outline: BookOutline) {
        outlines[outline.bookID] = outline
    }

    /// The sentences of a chapter, if kept; counts as a use.
    mutating func sentences(for key: TextKey) -> [TTSSentence]? {
        guard let value = sentences[key] else { return nil }
        use(key)
        return value
    }

    /// A voice's coverage of a chapter, if kept; counts as a use.
    mutating func audio(for key: AudioKey) -> VoiceAudio? {
        guard let value = audio[key] else { return nil }
        use(key.text)
        return value
    }

    mutating func store(_ value: [TTSSentence], for key: TextKey) {
        sentences[key] = value
        use(key)
    }

    mutating func store(_ value: VoiceAudio, for key: AudioKey) {
        audio[key] = value
        use(key.text)
    }

    /// Marks a chapter used and drops the one used longest ago beyond `capacity`.
    private mutating func use(_ key: TextKey) {
        guard let dropped = recent.use(key) else { return }
        sentences[dropped] = nil
        audio = audio.filter { $0.key.text != dropped }
    }

    mutating func addNothingToSay(_ range: Range<Int>, in chapter: ChapterKey) {
        nothingToSay[chapter, default: RangeSet()].insert(contentsOf: range)
    }

    mutating func addOnDeviceOnly(_ range: Range<Int>, in chapter: ChapterKey, fingerprint: VoiceFingerprint) {
        onDeviceOnly[AudioKeyOfAnyTitle(chapter: chapter, fingerprint: fingerprint), default: RangeSet()]
            .insert(contentsOf: range)
        forgetAudio(of: chapter)
    }

    func onDeviceOnly(_ chapter: ChapterKey, _ fingerprint: VoiceFingerprint) -> RangeSet<Int> {
        onDeviceOnly[AudioKeyOfAnyTitle(chapter: chapter, fingerprint: fingerprint)] ?? RangeSet()
    }

    /// Stored audio of a chapter changed (a piece settled or was evicted).
    mutating func forgetAudio(of chapter: ChapterKey) {
        audio = audio.filter { $0.key.text.chapter != chapter }
    }

    /// Stored audio of a book, or of every book, may have changed outside the scheduler.
    mutating func forgetAudio(ofBook bookID: String?) {
        audio = audio.filter { bookID != nil && $0.key.text.chapter.bookID != bookID }
    }

    /// A book's text changed or it is gone: everything read about it is dropped.
    mutating func forgetBook(_ bookID: String?) {
        guard let bookID else {
            self = ChapterPlans()
            return
        }
        outlines[bookID] = nil
        recent.forget { $0.chapter.bookID == bookID }
        sentences = sentences.filter { $0.key.chapter.bookID != bookID }
        audio = audio.filter { $0.key.text.chapter.bookID != bookID }
        nothingToSay = nothingToSay.filter { $0.key.bookID != bookID }
        onDeviceOnly = onDeviceOnly.filter { $0.key.chapter.bookID != bookID }
    }
}
