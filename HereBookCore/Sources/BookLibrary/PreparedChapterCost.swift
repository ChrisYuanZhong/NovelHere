import CoreModel
import ListeningShared
import TTSPlanning

/// What a prepared chapter is taken to hold in memory, for `BookLibrary`'s cache budget:
/// the UTF-8 bytes of its text and title, per sentence the value itself, its TTS text and
/// its hash, and the edits of its map to the stored text. An estimate, not a measurement: a Swift string of more than 15 UTF-8 bytes
/// lives in a heap block with a header; the arrays' own headers and spare capacity are left
/// out.
enum PreparedChapterCost {
    static let heapStringHeader = 32
    /// `SentenceHash.hex`: 32 ASCII digits in a heap block.
    static let hashBytes = 32 + heapStringHeader

    static func bytes(of chapter: PreparedChapter) -> Int {
        let sentences = chapter.sentences.reduce(0) { total, sentence in
            total + MemoryLayout<TTSSentence>.stride + stringBytes(sentence.ttsText)
                + (sentence.hash == nil ? 0 : hashBytes)
        }
        return stringBytes(chapter.text) + stringBytes(chapter.title) + sentences
            + chapter.offsets.edits.count * MemoryLayout<OffsetMap.Edit>.stride
    }

    static func stringBytes(_ string: String) -> Int {
        let count = string.utf8.count
        return count > 15 ? count + heapStringHeader : 0
    }
}

/// What a shown chapter (decision 121) is taken to hold in memory, for the budget of
/// `BookLibrary.shownChapters`: its text and title, its style runs and attachments, and the
/// edits of its map. The same kind of estimate as `PreparedChapterCost`. The text is counted
/// in full although a prepared chapter of the same chapter shares its storage.
enum ShownChapterCost {
    static func bytes(of chapter: ShownChapter) -> Int {
        let content = chapter.content
        return PreparedChapterCost.stringBytes(content.text) + PreparedChapterCost.stringBytes(content.title)
            + content.styleRuns.count * MemoryLayout<ChapterContent.StyleRun>.stride
            + content.attachments.count * MemoryLayout<ChapterContent.Attachment>.stride
            + chapter.offsets.edits.count * MemoryLayout<OffsetMap.Edit>.stride
    }
}
