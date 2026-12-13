import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// The open book as the coordinator holds it: its outline, the chapters it has prepared,
/// and the latest `ChapterAudio` it has seen of each chapter. Only the chapters around the
/// playhead and the queue are kept (`keep(only:)`).
struct BookSession {
    let outline: BookOutline
    var chapters: [Int: PreparedChapter] = [:] {
        didSet { contentRevision &+= 1 }
    }
    var audio: [Int: ChapterAudio] = [:] {
        didSet { contentRevision &+= 1 }
    }
    /// The chapters let go at a change of the book's pronunciations (`letGoForNewPronunciations`)
    /// and not read again yet, as they were prepared under the rules before: their text,
    /// their sentences and the places of those are the chapter's own still (a pronunciation
    /// changes only what is said), so the screens' sentence and times and the listening
    /// position are read from them (`shown(_:)`) while the audio queued plays on and the
    /// playhead moves with it. Nothing is ever said from one: assembly, and everything that
    /// asks whether a chapter is held, read `chapters` only.
    private(set) var shownOnly: [Int: PreparedChapter] = [:] {
        didSet { contentRevision &+= 1 }
    }
    /// Raised at every change of `chapters`, `shownOnly` or `audio`: what the coordinator
    /// made from them under an older one is made again.
    private(set) var contentRevision: UInt64 = 0
    /// The playhead chapter's listening times (`PlaybackCoordinator.chapterTiming`).
    var timeline: ChapterTimeline?
    /// Where the book was opened to resume (`OpenPosition.resume`), as it would be stored:
    /// until the playhead moves from there, the book has nothing new to write.
    var resumedAt: StoredListeningPosition?
    /// The book has a listening position (requests-5 decisions 38, 39): it was opened at a
    /// stored one, or at a place the listener chose (a chapter, a place in the text, the
    /// start), or a position has been written since. False for a book opened to resume
    /// that has never been listened to: its play starts where the reader is
    /// (`PlaybackCoordinator.setReadingPlace`).
    var hasListeningPosition = false

    var bookID: String { outline.bookID }

    /// Keeps `audio` unless a higher revision of its chapter has been seen (a reader that has
    /// seen a higher revision ignores a lower one), or it was made over another split of the
    /// chapter than the one held (`isOfSplit`). True when kept.
    @discardableResult
    mutating func accept(_ audio: ChapterAudio) -> Bool {
        guard audio.chapter.bookID == bookID else { return false }
        if let known = self.audio[audio.chapter.chapterIndex], known.revision > audio.revision { return false }
        if let chapter = chapters[audio.chapter.chapterIndex], !Self.isOfSplit(audio, chapter) { return false }
        self.audio[audio.chapter.chapterIndex] = audio
        return true
    }

    /// Holds a chapter just prepared, and lets go of audio of it that was made over another
    /// split (`isOfSplit`): it is read again from the scheduler when the chapter comes into
    /// use, or arrives with the scheduler's next event.
    mutating func hold(_ chapter: PreparedChapter) {
        chapters[chapter.index] = chapter
        if shownOnly[chapter.index] != nil { shownOnly[chapter.index] = nil }
        if let known = audio[chapter.index], !Self.isOfSplit(known, chapter) { audio[chapter.index] = nil }
    }

    /// Whether `audio` was made over the sentences of `chapter`: as many, each at the same
    /// place in the stored text. The scheduler and the coordinator read a book's text apart,
    /// and each hears of a change of its text replacements (decision 121) in its own time:
    /// in between, one may hold the chapter split as before the change and the other as
    /// after it, and a sentence index of the one names another sentence in the other. Audio
    /// of the other split is never played from: the coordinator waits for the scheduler's
    /// audio of its own, which follows.
    static func isOfSplit(_ audio: ChapterAudio, _ chapter: PreparedChapter) -> Bool {
        audio.sentences.count == chapter.sentences.count
            && zip(audio.sentences, chapter.sentences).allSatisfy { $0.storedRange == $1.storedRange }
    }

    /// The chapter as the screens and the listening position read it: held, or let go at
    /// a change of pronunciations and not read again yet (`shownOnly`).
    func shown(_ index: Int) -> PreparedChapter? {
        chapters[index] ?? shownOnly[index]
    }

    /// The book's pronunciations changed: the chapters prepared under the old ones are let
    /// go, so that nothing of them is ever said, and kept for what is shown of them
    /// (`shownOnly`) until each is read again.
    mutating func letGoForNewPronunciations() {
        guard !chapters.isEmpty else { return }
        shownOnly.merge(chapters) { _, held in held }
        chapters = [:]
    }

    /// The book's shown text changed, or may have: nothing prepared before says anything
    /// about it, the copies kept for the screens included.
    mutating func letGoOfEveryChapter() {
        chapters = [:]
        if !shownOnly.isEmpty { shownOnly = [:] }
    }

    mutating func keep(only kept: Set<Int>) {
        chapters = chapters.filter { kept.contains($0.key) }
        if !shownOnly.isEmpty { shownOnly = shownOnly.filter { kept.contains($0.key) } }
        audio = audio.filter { kept.contains($0.key) }
    }

    /// The position of a sentence start in the STORED text (`TTSSentence.storedRange`,
    /// decision 121), with the chapter's text hash: what is stored as the listening position
    /// (PLAN 4.1), and what every position handed out of the coordinator is. Nil when the
    /// chapter is not loaded.
    func storedPosition(of sentence: SentencePosition) -> StoredListeningPosition? {
        guard let chapter = shown(sentence.chapterIndex) else { return nil }
        let offset = chapter.storedOffset(ofSentence: sentence.sentenceIndex)
            ?? (chapter.sentences.last?.storedRange.upperBound ?? 0)
        return StoredListeningPosition(
            position: TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: offset),
            chapterTextHash: chapter.textHash)
    }

    /// The position of a sentence start in the SHOWN text (decision 121): where the seek
    /// units count from (`SeekUnits` reads the shown text). Never persisted and never handed
    /// out. Nil when the chapter is not loaded.
    func textPosition(of sentence: SentencePosition) -> TextPosition? {
        guard let chapter = chapters[sentence.chapterIndex] else { return nil }
        let offset = chapter.sentences.indices.contains(sentence.sentenceIndex)
            ? chapter.sentences[sentence.sentenceIndex].sentence.range.lowerBound
            : (chapter.sentences.last?.sentence.range.upperBound ?? 0)
        return TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: offset)
    }

    /// The last sentence of the chapter's title, when titles are spoken and it has something
    /// to say: the title pause follows it (PLAN 6.11).
    func lastTitleSentence(ofChapter index: Int, speaksTitles: Bool) -> Int? {
        guard speaksTitles, let chapter = chapters[index], !chapter.titleSentences.isEmpty else { return nil }
        let last = chapter.titleSentences.upperBound - 1
        guard chapter.sentences.indices.contains(last), !chapter.sentences[last].isSkipped else { return nil }
        return last
    }
}

extension ChapterAudio {
    /// The current voice's fingerprint: the first voice's, Current for every sentence (a
    /// lower voice is current only in the ranges handed on to it, `VoiceCoverage.serves`).
    var currentFingerprint: VoiceFingerprint? {
        voices.first?.fingerprint
    }

    /// Audio of `fingerprint` is current audio for sentence `index`: a voice with that
    /// fingerprint serves the sentence (requests-6 §3.2).
    func isCurrent(_ fingerprint: VoiceFingerprint?, forSentence index: Int) -> Bool {
        voices.contains { $0.fingerprint == fingerprint && $0.serves(index) }
    }
}
