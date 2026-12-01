import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// `SeekTextSource` over the chapters the coordinator has prepared (PLAN 6.11 seek units).
/// `SeekUnits` asks for chapters synchronously; this answers from what is loaded and notes
/// the first chapter it was asked for and does not have, so the coordinator loads that one
/// and asks again (`missingChapter`). Front matter reads as a chapter without text while it
/// is skipped (PLAN 6.11), so seeks pass over it as continuous playback does; the chapter
/// the playhead is in always reads as itself.
///
/// Made per seek on the main actor, and again when the chapters or audio it was made from
/// changed (`contentRevision`); not shared.
final class PreparedSeekText: SeekTextSource {
    let chapterCount: Int
    /// `BookSession.contentRevision` of the chapters and audio it was made from.
    let contentRevision: UInt64
    private let chapters: [Int: PreparedChapter]
    private let passedOver: Set<Int>
    private let durations: [Int: ChapterAudio]
    /// Per loaded chapter: which sentences the listener does not hear.
    private let silent: [Int: [Bool]]
    /// The first chapter asked for that is not loaded: what the coordinator loads next.
    private(set) var missingChapter: Int?

    init(
        outline: BookOutline, chapters: [Int: PreparedChapter], audio: [Int: ChapterAudio], contentRevision: UInt64,
        currentChapter: Int, skippingFrontMatter: Bool, speaksTitles: Bool
    ) {
        chapterCount = outline.chapters.count
        self.contentRevision = contentRevision
        self.chapters = chapters
        durations = audio
        silent = chapters.mapValues { chapter in
            chapter.sentences.indices.map { chapter.isSkipped($0, speakingTitle: speaksTitles) }
        }
        passedOver = skippingFrontMatter
            ? Set(outline.chapters.filter { $0.isFrontMatter && $0.index != currentChapter }.map(\.index))
            : []
    }

    func sentences(inChapter chapterIndex: Int) -> [Sentence] {
        guard !passedOver.contains(chapterIndex) else { return [] }
        guard let chapter = chapters[chapterIndex] else {
            if missingChapter == nil { missingChapter = chapterIndex }
            return []
        }
        return chapter.sentences.map(\.sentence)
    }

    func text(ofChapter chapterIndex: Int) -> String {
        chapters[chapterIndex]?.text ?? ""
    }

    /// Stored audio says how long a sentence is; a sentence the listener does not hear (a
    /// title that is not spoken, text with nothing to say) takes no time.
    func audioDuration(ofSentence sentenceIndex: Int, inChapter chapterIndex: Int) -> TimeInterval? {
        if let silent = silent[chapterIndex], silent.indices.contains(sentenceIndex), silent[sentenceIndex] { return 0 }
        guard let audio = durations[chapterIndex] else { return nil }
        for voice in audio.voices {
            if let duration = voice.coverage.duration(ofSentence: sentenceIndex) { return duration }
        }
        return nil
    }
}
