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
    /// Raised at every change of `chapters` or `audio`: what the coordinator made from them
    /// under an older one is made again.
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
    /// seen a higher revision ignores a lower one). True when kept.
    @discardableResult
    mutating func accept(_ audio: ChapterAudio) -> Bool {
        guard audio.chapter.bookID == bookID else { return false }
        if let known = self.audio[audio.chapter.chapterIndex], known.revision > audio.revision { return false }
        self.audio[audio.chapter.chapterIndex] = audio
        return true
    }

    mutating func keep(only kept: Set<Int>) {
        chapters = chapters.filter { kept.contains($0.key) }
        audio = audio.filter { kept.contains($0.key) }
    }

    /// The text position of a sentence start, with the chapter's text hash: what is stored
    /// as the listening position (PLAN 4.1). Nil when the chapter is not loaded.
    func storedPosition(of sentence: SentencePosition) -> StoredListeningPosition? {
        guard let chapter = chapters[sentence.chapterIndex] else { return nil }
        let offset = chapter.sentences.indices.contains(sentence.sentenceIndex)
            ? chapter.sentences[sentence.sentenceIndex].sentence.range.lowerBound
            : (chapter.sentences.last?.sentence.range.upperBound ?? 0)
        return StoredListeningPosition(
            position: TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: offset),
            chapterTextHash: chapter.textHash)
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
